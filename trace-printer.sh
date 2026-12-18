#!/usr/bin/env bash
# trace-printer.sh - Scan máy in & dãy IP đang share, chọn số máy in, truy vết máy trạm gửi job
# Tương thích: Linux Mint / Kubuntu / Ubuntu

set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

info() { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()  { echo -e "${RED}[ERR]${NC} $*"; }

if [[ "${EUID}" -ne 0 ]]; then
    err "Chạy bằng sudo: curl -fsSL <URL> -o /tmp/trace-printer.sh && sudo bash /tmp/trace-printer.sh"
    exit 1
fi

ARG_IP="${1:-}"
CAPTURE_SEC="${2:-25}"
IFACE=""
LOCAL_IP=""
SUBNET_CIDR=""
PRINTER_IP=""

detect_net() {
    IFACE=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [[ -z "${IFACE:-}" ]] && IFACE=$(ip -br a 2>/dev/null | awk '$1!="lo" && $2=="UP"{print $1; exit}')
    LOCAL_IP=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
    SUBNET_CIDR=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | head -n1)
}

get_printer_label() {
    local ip="$1"
    local label=""
    if command -v lpstat >/dev/null 2>&1; then
        label=$(lpstat -t 2>/dev/null | awk -v tip="$ip" '$0 ~ tip {print; exit}' | sed -E 's/.*device for ([^:]+):.*/\1/')
    fi
    if [[ -z "$label" ]] && command -v curl >/dev/null 2>&1; then
        label=$(curl -fsS --max-time 1 "http://${ip}/" 2>/dev/null \
            | tr '\n' ' ' \
            | sed -n 's/.*<title[^>]*>\([^<]*\)<\/title>.*/\1/Ip' \
            | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | head -c 45 || true)
    fi
    echo "${label:-Network Printer}"
}

scan_and_select_printer() {
    detect_net
    if [[ -n "$ARG_IP" ]]; then
        PRINTER_IP="$ARG_IP"
        return
    fi

    echo -e "\n${BOLD}=== SCAN MÁY IN TRONG MẠNG (${SUBNET_CIDR:-N/A} | IFACE: ${IFACE:-N/A}) ===${NC}"
    declare -a entries=()   # format: "IP|SUBNET|SOURCE|PORTS|LABEL"
    declare -A seen=()

    add_entry() {
        local ip="$1" src="$2" ports="$3"
        [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return
        [[ "$ip" == "$LOCAL_IP" ]] && return
        if [[ -z "${seen[$ip]:-}" ]]; then
            seen[$ip]=1
            local subnet_prefix label
            subnet_prefix="${ip%.*}.0/24"
            label=$(get_printer_label "$ip")
            entries+=("${ip}|${subnet_prefix}|${src}|${ports}|${label}")
        fi
    }

    # 1. Từ CUPS queues & /etc/cups/printers.conf
    if command -v lpstat >/dev/null 2>&1; then
        while IFS= read -r line; do
            local qip
            qip=$(echo "$line" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1 || true)
            [[ -n "$qip" ]] && add_entry "$qip" "CUPS" "9100/631"
        done < <(lpstat -t 2>/dev/null | grep -E "device for|socket://|ipp://|http://" || true)
    fi
    if [[ -r /etc/cups/printers.conf ]]; then
        while IFS= read -r qip; do
            add_entry "$qip" "CUPS-CONF" "9100/631"
        done < <(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' /etc/cups/printers.conf 2>/dev/null || true)
    fi

    # 2. Scan cổng in trên dải mạng (ưu tiên nmap nếu có, fallback nc nhanh qua ARP)
    if [[ -n "${SUBNET_CIDR:-}" ]] && command -v nmap >/dev/null 2>&1; then
        info "Đang scan cổng 9100,631,515 trên ${SUBNET_CIDR}..."
        while IFS= read -r line; do
            local nip nports
            nip=$(echo "$line" | awk '{print $1}')
            nports=$(echo "$line" | awk '{print $2}')
            [[ -n "$nip" ]] && add_entry "$nip" "NMAP" "$nports"
        done < <(nmap -n -p 9100,631,515 --open -T4 "$SUBNET_CIDR" 2>/dev/null \
            | awk '/Nmap scan report for/{ip=$NF; gsub(/[()]/,"",ip); p=""} /^[0-9]+\/tcp[[:space:]]+open/{split($1,a,"/"); p=(p==""?a[1]:p","a[1])} /^MAC Address:|^Nmap done/{if(p!="") print ip, p; p=""}')
    fi

    if command -v nc >/dev/null 2>&1; then
        while IFS= read -r aip; do
            local openp=""
            for p in 9100 631 515; do
                nc -z -w 1 "$aip" "$p" >/dev/null 2>&1 && openp+="${p},"
            done
            openp="${openp%,}"
            [[ -n "$openp" ]] && add_entry "$aip" "SCAN" "$openp"
        done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)
    fi

    if [[ ${#entries[@]} -eq 0 ]]; then
        warn "Không tự tìm thấy máy in mở cổng 9100/631/515. Liệt kê toàn bộ IP ARP để chọn:"
        local idx=1
        while IFS= read -r aip; do
            echo "  [$idx] $aip (dải ${aip%.*}.0/24)"
            entries+=("${aip}|${aip%.*}.0/24|ARP|-|Host")
            idx=$((idx + 1))
        done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)
    fi

    echo ""
    printf "%-4s %-15s %-13s %-8s %-10s %s\n" "STT" "IP MÁY IN" "DÃY MẠNG" "NGUỒN" "PORTS" "TÊN / QUEUE"
    local i=1
    for e in "${entries[@]}"; do
        IFS='|' read -r ip sub src ports label <<< "$e"
        printf "[%-2d] %-15s %-13s %-8s %-10s %s\n" "$i" "$ip" "$sub" "$src" "$ports" "$label"
        i=$((i + 1))
    done

    echo ""
    read -r -p "Chọn STT máy in (hoặc nhập IP thủ công): " sel
    if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#entries[@]} )); then
        PRINTER_IP="${entries[$((sel-1))]%%|*}"
    else
        PRINTER_IP="$sel"
    fi

    if [[ ! "$PRINTER_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        err "IP không hợp lệ: $PRINTER_IP"
        exit 1
    fi
}

find_suspect_ip() {
    IFACE=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    LOCAL_IP=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
    local pmac
    pmac=$(ip neigh show "$PRINTER_IP" 2>/dev/null | awk '/lladdr/{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')

    info "Bắt gói trên ${IFACE} (${CAPTURE_SEC}s) để tìm IP nghi phạm gắn với ${PRINTER_IP}..."
    local tmp_pcap
    tmp_pcap=$(mktemp /tmp/printer-trace.XXXXXX)
    trap 'rm -f "$tmp_pcap"' EXIT

    local filter="host ${PRINTER_IP}"
    [[ -n "${pmac:-}" ]] && filter="(host ${PRINTER_IP} or ether host ${pmac})"

    timeout "$CAPTURE_SEC" tcpdump -l -i "$IFACE" -nn \
        "${filter} and not (host ${LOCAL_IP:-0.0.0.0} and (port 80 or port 443))" \
        >"$tmp_pcap" 2>&1 || true

    local suspect=""
    suspect=$(grep -E "> ${PRINTER_IP}\.(9100|631|515):" "$tmp_pcap" 2>/dev/null \
        | awk '{print $3}' | sed -E 's/\.[0-9]+$//' | sort | uniq -c | sort -nr | awk 'NR==1{print $2}')

    if [[ -z "$suspect" ]]; then
        suspect=$(grep -E "ARP, Request who-has .* tell ${PRINTER_IP}" "$tmp_pcap" 2>/dev/null \
            | sed -E 's/.*who-has ([0-9.]+) tell.*/\1/' | sort | uniq -c | sort -nr | awk 'NR==1{print $2}')
    fi

    if [[ -z "$suspect" ]]; then
        warn "Chưa bắt được IP tự động từ tcpdump."
        read -r -p "Nhập IP máy trạm nghi phạm cần truy xuất (hoặc Enter để bỏ qua): " suspect
    fi
    echo "$suspect"
}

print_final_report() {
    local sip="$1"
    [[ -z "$sip" ]] && return

    echo -e "\n${BOLD}=== KẾT QUẢ TRUY VẾT MÁY TRẠM NGHI PHẠM (${sip}) ===${NC}"
    echo "$ ip neigh show ${sip}; arp -an | grep ${sip}; ping -c 2 ${sip}"
    ip neigh show "$sip" 2>/dev/null || true
    arp -an 2>/dev/null | grep -F "$sip" || true
    ping -c 2 "$sip" 2>/dev/null || true

    echo ""
    echo "$ nmblookup -A ${sip} 2>/dev/null || avahi-resolve-address ${sip} 2>/dev/null; nc -zv -w 2 ${sip} 631 9100 445 3389 2>&1"
    if command -v nmblookup >/dev/null 2>&1; then
        nmblookup -A "$sip" 2>/dev/null || true
    elif command -v avahi-resolve-address >/dev/null 2>&1; then
        avahi-resolve-address "$sip" 2>/dev/null || true
    fi
    if command -v nc >/dev/null 2>&1; then
        nc -zv -w 2 "$sip" 631 9100 445 3389 2>&1 || true
    fi
}

scan_and_select_printer
SUSPECT_IP=$(find_suspect_ip)
print_final_report "$SUSPECT_IP"

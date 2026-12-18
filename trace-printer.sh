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

info() { echo -e "${CYAN}[INFO]${NC} $*" >&2; }
ok()   { echo -e "${GREEN}[OK]${NC} $*" >&2; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
err()  { echo -e "${RED}[ERR]${NC} $*" >&2; }

if [[ "${EUID}" -ne 0 ]]; then
    err "Chạy bằng sudo: curl -fsSL <URL> -o /tmp/trace-printer.sh && sudo bash /tmp/trace-printer.sh"
    exit 1
fi

ARG_IP=""
CAPTURE_SEC=25
NON_INTERACTIVE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ip)
            ARG_IP="${2:-}"
            shift 2
            ;;
        --time)
            CAPTURE_SEC="${2:-25}"
            shift 2
            ;;
        -y|--yes)
            NON_INTERACTIVE=1
            shift
            ;;
        *)
            if [[ -z "$ARG_IP" && "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                ARG_IP="$1"
            elif [[ "$1" =~ ^[0-9]+$ ]]; then
                CAPTURE_SEC="$1"
            fi
            shift
            ;;
    esac
done

IFACE=""
LOCAL_IP=""
SUBNET_CIDR=""
PRINTER_IP=""
SUSPECT_IP=""
TMP_PCAP=""

cleanup() {
    [[ -n "${TMP_PCAP:-}" && -f "$TMP_PCAP" ]] && rm -f "$TMP_PCAP"
}
trap cleanup EXIT

read_tty() {
    local prompt="$1"
    local out_var="$2"
    local val=""

    if [[ -r /dev/tty ]]; then
        read -r -p "$prompt" val < /dev/tty || val=""
    elif [[ -t 0 ]]; then
        read -r -p "$prompt" val || val=""
    fi
    printf -v "$out_var" '%s' "$val"
}

is_ipv4() {
    local ip="$1"
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    read -r -a oct <<< "$ip"
    for o in "${oct[@]}"; do
        (( o >= 0 && o <= 255 )) || return 1
    done
    return 0
}

detect_net() {
    IFACE=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [[ -z "${IFACE:-}" ]] && IFACE=$(ip -br a 2>/dev/null | awk '$1!="lo" && $2=="UP"{print $1; exit}')
    if [[ -n "${IFACE:-}" ]]; then
        LOCAL_IP=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
        SUBNET_CIDR=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | head -n1)
    fi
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
        if ! is_ipv4 "$ARG_IP"; then
            err "IP không hợp lệ: $ARG_IP"
            exit 1
        fi
        PRINTER_IP="$ARG_IP"
        return
    fi

    echo -e "\n${BOLD}=== SCAN MÁY IN TRONG MẠNG (${SUBNET_CIDR:-N/A} | IFACE: ${IFACE:-N/A}) ===${NC}"
    declare -a entries=()
    declare -A seen=()

    add_entry() {
        local ip="$1" src="$2" ports="$3"
        is_ipv4 "$ip" || return
        [[ "$ip" == "${LOCAL_IP:-}" ]] && return
        if [[ -z "${seen[$ip]:-}" ]]; then
            seen[$ip]=1
            local subnet_prefix label
            subnet_prefix="${ip%.*}.0/24"
            label=$(get_printer_label "$ip")
            entries+=("${ip}|${subnet_prefix}|${src}|${ports}|${label}")
        fi
    }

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

    if command -v nc >/dev/null 2>&1 && [[ -n "${IFACE:-}" ]]; then
        while IFS= read -r aip; do
            local openp=""
            for p in 9100 631 515; do
                nc -z -w 1 "$aip" "$p" >/dev/null 2>&1 && openp+="${p},"
            done
            openp="${openp%,}"
            [[ -n "$openp" ]] && add_entry "$aip" "SCAN" "$openp"
        done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)
    fi

    if [[ ${#entries[@]} -eq 0 && -n "${IFACE:-}" ]]; then
        warn "Không tự tìm thấy máy in mở cổng 9100/631/515. Liệt kê toàn bộ IP ARP để chọn:"
        while IFS= read -r aip; do
            is_ipv4 "$aip" || continue
            [[ "$aip" == "${LOCAL_IP:-}" ]] && continue
            entries+=("${aip}|${aip%.*}.0/24|ARP|-|Host")
        done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)
    fi

    echo ""
    printf "%-4s %-15s %-13s %-9s %-10s %s\n" "STT" "IP MÁY IN" "DÃY MẠNG" "NGUỒN" "PORTS" "TÊN / QUEUE"
    local i=1
    for e in "${entries[@]}"; do
        IFS='|' read -r ip sub src ports label <<< "$e"
        printf "[%-2d] %-15s %-13s %-9s %-10s %s\n" "$i" "$ip" "$sub" "$src" "$ports" "$label"
        i=$((i + 1))
    done

    local sel=""
    if [[ "$NON_INTERACTIVE" -eq 1 && ${#entries[@]} -ge 1 ]]; then
        sel="1"
    else
        echo ""
        read_tty "Chọn STT máy in (Enter = chọn [1] nếu chỉ có 1 máy, hoặc nhập IP): " sel
        if [[ -z "$sel" && ${#entries[@]} -eq 1 ]]; then
            sel="1"
        fi
    fi

    if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#entries[@]} )); then
        PRINTER_IP="${entries[$((sel-1))]%%|*}"
    else
        PRINTER_IP="$sel"
    fi

    if ! is_ipv4 "$PRINTER_IP"; then
        err "IP không hợp lệ: '${PRINTER_IP}'"
        exit 1
    fi
}

find_suspect_ip_var() {
    local -n out_ref="$1"
    out_ref=""

    local route_iface route_src
    route_iface=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    route_src=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
    [[ -n "$route_iface" ]] && IFACE="$route_iface"
    [[ -n "$route_src" ]] && LOCAL_IP="$route_src"

    local pmac
    pmac=$(ip neigh show "$PRINTER_IP" 2>/dev/null | awk '/lladdr/{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')

    info "Bắt gói trên ${IFACE:-any} (${CAPTURE_SEC}s) để tìm IP nghi phạm gắn với ${PRINTER_IP}..."
    TMP_PCAP=$(mktemp /tmp/printer-trace.XXXXXX)

    local filter="host ${PRINTER_IP}"
    [[ -n "${pmac:-}" ]] && filter="(host ${PRINTER_IP} or ether host ${pmac})"

    timeout "$CAPTURE_SEC" tcpdump -l -i "${IFACE:-any}" -nn \
        "${filter} and not (host ${LOCAL_IP:-0.0.0.0} and (port 80 or port 443))" \
        >"$TMP_PCAP" 2>&1 || true

    local suspect=""
    suspect=$(grep -E "> ${PRINTER_IP}\.(9100|631|515):" "$TMP_PCAP" 2>/dev/null \
        | awk '{print $3}' | sed -E 's/\.[0-9]+$//' | sort | uniq -c | sort -nr | awk 'NR==1{print $2}')

    if [[ -z "$suspect" ]]; then
        suspect=$(grep -E "ARP, Request who-has .* tell ${PRINTER_IP}" "$TMP_PCAP" 2>/dev/null \
            | sed -E 's/.*who-has ([0-9.]+) tell.*/\1/' | sort | uniq -c | sort -nr | awk 'NR==1{print $2}')
    fi

    if [[ -z "$suspect" && "$NON_INTERACTIVE" -eq 0 ]]; then
        warn "Chưa bắt được IP tự động từ tcpdump."
        read_tty "Nhập IP máy trạm nghi phạm cần truy xuất (hoặc Enter để bỏ qua): " suspect
    fi

    if [[ -n "$suspect" ]] && is_ipv4 "$suspect"; then
        out_ref="$suspect"
    fi
}

print_final_report() {
    local sip="$1"
    if [[ -z "$sip" ]]; then
        warn "Không có IP nghi phạm để truy xuất cuối."
        return
    fi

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
find_suspect_ip_var SUSPECT_IP
print_final_report "$SUSPECT_IP"

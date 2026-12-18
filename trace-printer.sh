#!/usr/bin/env bash
# trace-printer-spam.sh - Scan máy in mạng, chọn IP cần truy xuất & khoanh vùng máy trạm gửi job lỗi/lặp
# Tương thích: Linux Mint / Kubuntu / Ubuntu

set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()   { echo -e "${RED}[ERR]${NC} $*"; }

if [[ "${EUID}" -ne 0 ]]; then
    err "Vui lòng chạy bằng quyền sudo: sudo bash $0 [IP_MAY_IN] [SO_GIAY_BAT_GOI]"
    exit 1
fi

ARG_IP="${1:-}"
CAPTURE_SEC="${2:-20}"
PRINTER_IP=""
IFACE=""
LOCAL_IP=""
SUBNET_CIDR=""
PRINTER_MAC=""
REPORT_DIR="/var/log/trace-printer"
REPORT_FILE=""

mkdir -p "$REPORT_DIR"

check_deps() {
    local missing=()
    for cmd in ip ping tcpdump awk grep sort uniq sed; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        err "Thiếu công cụ bắt buộc: ${missing[*]}"
        info "Cài nhanh: sudo apt update && sudo apt install -y tcpdump iputils-ping iproute2"
        exit 1
    fi
    command -v nc >/dev/null 2>&1 || warn "Thiếu 'nc' - bỏ qua dò cổng chi tiết."
    command -v nmblookup >/dev/null 2>&1 || warn "Thiếu 'nmblookup' (samba-common-bin) - bỏ qua tên NetBIOS Windows."
    command -v snmpget >/dev/null 2>&1 || true
    command -v curl >/dev/null 2>&1 || true
}

detect_default_net() {
    IFACE=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    if [[ -z "${IFACE:-}" ]]; then
        IFACE=$(ip -br a 2>/dev/null | awk '$1!="lo" && $2=="UP"{print $1; exit}')
    fi
    LOCAL_IP=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
    SUBNET_CIDR=$(ip -o -4 addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | head -n1)
}

probe_printer_info() {
    local ip="$1"
    local mac title snmp_desc ports_open=""

    mac=$(ip neigh show "$ip" 2>/dev/null | awk '/lladdr/{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')
    if command -v nc >/dev/null 2>&1; then
        for p in 9100 631 515 80 443; do
            nc -z -w 1 "$ip" "$p" >/dev/null 2>&1 && ports_open+="${p},"
        done
        ports_open="${ports_open%,}"
    fi

    title=""
    if command -v curl >/dev/null 2>&1 && [[ ",${ports_open}," == *",80,"* ]]; then
        title=$(curl -fsS --max-time 1 "http://${ip}/" 2>/dev/null \
            | tr '\n' ' ' \
            | sed -n 's/.*<title[^>]*>\([^<]*\)<\/title>.*/\1/Ip' \
            | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | head -c 60 || true)
    fi

    snmp_desc=""
    if command -v snmpget >/dev/null 2>&1; then
        snmp_desc=$(snmpget -v2c -c public -t 1 -r 0 "$ip" 1.3.6.1.2.1.1.1.0 2>/dev/null \
            | sed -n 's/.*STRING: //p' | head -c 60 || true)
    fi

    printf "%s|%s|%s|%s" "${mac:-N/A}" "${ports_open:-none}" "${title:-N/A}" "${snmp_desc:-N/A}"
}

scan_network_printers() {
    echo -e "\n${BOLD}=== SCAN MÁY IN TRONG MẠNG (${SUBNET_CIDR:-unknown} qua ${IFACE:-unknown}) ===${NC}"
    local candidates=()

    # 1. Từ queue CUPS
    if command -v lpstat >/dev/null 2>&1; then
        while IFS= read -r line; do
            local qip
            qip=$(echo "$line" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' || true)
            [[ -n "$qip" ]] && candidates+=("$qip|CUPS")
        done < <(lpstat -t 2>/dev/null | grep -E "device for|http|ipp|socket" || true)
    fi

    # 2. Từ /etc/cups/printers.conf
    if [[ -r /etc/cups/printers.conf ]]; then
        while IFS= read -r qip; do
            [[ -n "$qip" ]] && candidates+=("$qip|CUPS-CONF")
        done < <(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' /etc/cups/printers.conf 2>/dev/null || true)
    fi

    # 3. Quét nhanh subnet nếu có nmap, hoặc lấy từ ARP table
    if [[ -n "${SUBNET_CIDR:-}" ]] && command -v nmap >/dev/null 2>&1; then
        info "Đang scan cổng in (9100,631,515,80) trên ${SUBNET_CIDR} bằng nmap..."
        while IFS= read -r nip; do
            [[ -n "$nip" ]] && candidates+=("$nip|NMAP-PRINT")
        done < <(nmap -n -p 9100,631,515,80 --open -T4 "$SUBNET_CIDR" 2>/dev/null \
            | awk '/Nmap scan report for/{ip=$NF; gsub(/[()]/,"",ip)} /9100\/tcp|631\/tcp|515\/tcp/{print ip}' \
            | sort -u)
    else
        warn "Không có nmap - truy xuất từ bảng ARP hiện có (ip neigh)."
    fi

    while IFS= read -r aip; do
        [[ -n "$aip" ]] && candidates+=("$aip|ARP")
    done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)

    # Lọc trùng IP, giữ nguồn đầu tiên
    declare -A seen_ip=()
    local unique_list=()
    for item in "${candidates[@]}"; do
        local ip="${item%%|*}"
        local src="${item#*|}"
        if [[ -z "${seen_ip[$ip]:-}" ]]; then
            seen_ip[$ip]=1
            unique_list+=("${ip}|${src}")
        fi
    done

    # Lọc chỉ giữ các IP có mở cổng in hoặc đến từ CUPS/NMAP-PRINT
    local printer_rows=()
    for item in "${unique_list[@]}"; do
        local ip="${item%%|*}"
        local src="${item#*|}"
        local meta mac ports title snmp_desc
        meta=$(probe_printer_info "$ip")
        IFS='|' read -r mac ports title snmp_desc <<< "$meta"

        if [[ "$src" == "CUPS"* || "$src" == "NMAP-PRINT" || "$ports" == *"9100"* || "$ports" == *"631"* || "$ports" == *"515"* ]]; then
            printer_rows+=("${ip}|${src}|${mac}|${ports}|${title}|${snmp_desc}")
        fi
    done

    if [[ ${#printer_rows[@]} -eq 0 ]]; then
        warn "Không tự lọc được máy in nào qua cổng 9100/631/515. Hiển thị toàn bộ IP trong ARP:"
        local idx=1
        for item in "${unique_list[@]}"; do
            local ip="${item%%|*}"
            local src="${item#*|}"
            local meta mac ports title snmp_desc
            meta=$(probe_printer_info "$ip")
            IFS='|' read -r mac ports title snmp_desc <<< "$meta"
            printf "  [%d] %-15s | %-9s | MAC: %-17s | Ports: %s\n" "$idx" "$ip" "$src" "$mac" "$ports"
            idx=$((idx + 1))
        done
        echo ""
        read -r -p "Nhập số thứ tự hoặc IP máy in cần truy xuất: " choice
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#unique_list[@]} )); then
            PRINTER_IP="${unique_list[$((choice-1))]%%|*}"
        else
            PRINTER_IP="$choice"
        fi
        return
    fi

    echo ""
    printf "%-4s %-15s %-11s %-17s %-16s %s\n" "STT" "IP" "NGUỒN" "MAC" "PORTS" "TÊN / MODEL"
    local i=1
    for row in "${printer_rows[@]}"; do
        IFS='|' read -r ip src mac ports title snmp_desc <<< "$row"
        local label="$title"
        [[ "$label" == "N/A" && "$snmp_desc" != "N/A" ]] && label="$snmp_desc"
        printf "[%-2d] %-15s %-11s %-17s %-16s %s\n" "$i" "$ip" "$src" "$mac" "$ports" "$label"
        i=$((i + 1))
    done

    echo ""
    read -r -p "Chọn STT máy in cần scan & truy xuất (hoặc gõ thẳng IP khác): " choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#printer_rows[@]} )); then
        PRINTER_IP="${printer_rows[$((choice-1))]%%|*}"
    else
        PRINTER_IP="$choice"
    fi
}

select_printer_ip() {
    detect_default_net
    if [[ -n "$ARG_IP" ]]; then
        PRINTER_IP="$ARG_IP"
        return
    fi
    scan_network_printers
    if [[ ! "$PRINTER_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        err "IP không hợp lệ: $PRINTER_IP"
        exit 1
    fi
}

check_local_cups() {
    echo -e "\n${BOLD}=== 1. KIỂM TRA QUEUE CUPS TRỎ TỚI ${PRINTER_IP} ===${NC}"
    if command -v lpstat >/dev/null 2>&1; then
        lpstat -t 2>/dev/null | grep -E "device for|printer |${PRINTER_IP}" || true
        local active_jobs
        active_jobs=$(lpstat -o 2>/dev/null | wc -l)
        info "Job đang kẹt trên máy cục bộ: ${active_jobs}"
        [[ "$active_jobs" -gt 0 ]] && lpstat -o
    fi
}

inspect_selected_printer() {
    echo -e "\n${BOLD}=== 2. TRUY XUẤT CHI TIẾT MÁY IN ${PRINTER_IP} ===${NC}"
    IFACE=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    LOCAL_IP=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')

    if ping -c 2 -W 1 "$PRINTER_IP" >/dev/null 2>&1; then
        ok "Ping ${PRINTER_IP}: ONLINE (${IFACE})"
    else
        warn "Ping ${PRINTER_IP}: OFFLINE / chặn ICMP (có thể đang rút cáp hoặc sai VLAN)."
    fi

    PRINTER_MAC=$(ip neigh show "$PRINTER_IP" 2>/dev/null | awk '/lladdr/{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')
    info "MAC máy in: ${PRINTER_MAC:-không rõ}"

    if command -v nc >/dev/null 2>&1; then
        for p in 9100 631 515 80 443 161; do
            if nc -z -w 1 "$PRINTER_IP" "$p" >/dev/null 2>&1; then
                echo "  - Port ${p}: OPEN"
            else
                echo "  - Port ${p}: CLOSED/FILTERED"
            fi
        done
    fi

    if command -v snmpget >/dev/null 2>&1; then
        local sysname
        sysname=$(snmpget -v2c -c public -t 1 -r 0 "$PRINTER_IP" 1.3.6.1.2.1.1.5.0 2>/dev/null | sed -n 's/.*STRING: //p' || true)
        [[ -n "$sysname" ]] && info "SNMP sysName: ${sysname}"
    fi
}

capture_and_trace() {
    echo -e "\n${BOLD}=== 3. BẮT GÓI & KHOANH VÙNG MÁY TÍNH GỬI JOB (${CAPTURE_SEC}s) ===${NC}"
    info "Nên rút bớt giấy trong khay trước khi cắm cáp. Đang bắt trên ${IFACE}..."

    local tmp_log
    tmp_log=$(mktemp /tmp/trace-printer.XXXXXX)
    trap 'rm -f "$tmp_log"' EXIT

    local filter="host ${PRINTER_IP}"
    [[ -n "${PRINTER_MAC:-}" ]] && filter="(host ${PRINTER_IP} or ether host ${PRINTER_MAC})"

    timeout "${CAPTURE_SEC}" tcpdump -l -i "$IFACE" -nn \
        "${filter} and not (host ${LOCAL_IP:-0.0.0.0} and (port 80 or port 443))" \
        >"$tmp_log" 2>&1 || true

    local print_senders arp_targets
    print_senders=$(grep -E "> ${PRINTER_IP}\.(9100|631|515):" "$tmp_log" 2>/dev/null \
        | awk '{print $3}' | sed -E 's/\.[0-9]+$//' | sort | uniq -c | sort -nr || true)

    arp_targets=$(grep -E "ARP, Request who-has .* tell ${PRINTER_IP}" "$tmp_log" 2>/dev/null \
        | sed -E 's/.*who-has ([0-9.]+) tell.*/\1/' | sort | uniq -c | sort -nr || true)

    declare -A suspect_map=()
    while read -r _ ip; do [[ -n "${ip:-}" && "$ip" != "$PRINTER_IP" ]] && suspect_map["$ip"]=1; done <<< "$print_senders"
    while read -r _ ip; do [[ -n "${ip:-}" && "$ip" != "$PRINTER_IP" ]] && suspect_map["$ip"]=1; done <<< "$arp_targets"

    echo -e "\n${BOLD}=== 4. TRUY XUẤT MÁY TÍNH NGHI PHẠM ===${NC}"
    [[ -n "$print_senders" ]] && { ok "Gửi trực tiếp 9100/631/515:"; echo "$print_senders"; } || warn "Không thấy gói 9100/631/515 trực tiếp trên ${IFACE}."
    [[ -n "$arp_targets" ]] && { warn "IP máy in chủ động hỏi ARP:"; echo "$arp_targets"; }

    for sip in "${!suspect_map[@]}"; do
        echo -e "\n${CYAN}>>> Nghi phạm: ${BOLD}${sip}${NC}"
        local ping_out ttl os_guess smac hostname=""
        ping_out=$(ping -c 2 -W 1 "$sip" 2>/dev/null || true)
        if [[ -n "$ping_out" ]]; then
            ttl=$(echo "$ping_out" | grep -oE 'ttl=[0-9]+' | head -n1 | cut -d= -f2 || true)
            if [[ -n "$ttl" ]]; then
                (( ttl >= 120 )) && os_guess="Windows (TTL=${ttl})" || os_guess="Linux/macOS (TTL=${ttl})"
            else
                os_guess="Unknown"
            fi
            echo "  - Trạng thái: ONLINE | OS: ${os_guess}"
        else
            echo "  - Trạng thái: OFFLINE / chặn ICMP"
        fi

        smac=$(ip neigh show "$sip" 2>/dev/null | awk '/lladdr/{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')
        [[ -n "${smac:-}" ]] && echo "  - MAC: ${smac}"

        if command -v nmblookup >/dev/null 2>&1; then
            hostname=$(nmblookup -A "$sip" 2>/dev/null | awk '/<00>/ && $0 !~ /<GROUP>/ {print $1; exit}' || true)
        fi
        if [[ -z "$hostname" ]] && command -v getent >/dev/null 2>&1; then
            hostname=$(getent hosts "$sip" 2>/dev/null | awk '{print $2}' | head -n1 || true)
        fi
        echo "  - Hostname/NetBIOS: ${hostname:-không rõ}"

        if command -v nc >/dev/null 2>&1; then
            local open_ports=()
            for p in 445 631 9100 3389 22; do
                nc -z -w 1 "$sip" "$p" >/dev/null 2>&1 && open_ports+=("$p")
            done
            echo "  - Cổng mở: ${open_ports[*]:-không thấy}"
        fi
    done

    REPORT_FILE="${REPORT_DIR}/trace-${PRINTER_IP}-$(date +%Y%m%d-%H%M%S).log"
    {
        echo "Printer IP: ${PRINTER_IP}"
        echo "Printer MAC: ${PRINTER_MAC:-N/A}"
        echo "Interface: ${IFACE:-N/A} (Local: ${LOCAL_IP:-N/A})"
        echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "--- Print Senders ---"
        echo "${print_senders:-none}"
        echo "--- ARP Targets ---"
        echo "${arp_targets:-none}"
        echo "--- Raw tcpdump (tail 100) ---"
        tail -n 100 "$tmp_log"
    } > "$REPORT_FILE"
    ok "Đã lưu báo cáo truy xuất tại: ${REPORT_FILE}"
}

check_deps
select_printer_ip
check_local_cups
inspect_selected_printer
capture_and_trace

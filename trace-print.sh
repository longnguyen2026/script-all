#!/usr/bin/env bash
# trace-printer.sh - Scan nhieu may in, ho tro o nhap IP truc tiep, truy vet may tram gui job
# Tuong thich: Linux Mint / Kubuntu / Ubuntu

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
    err "Chay bang sudo: curl -fsSL <URL> -o /tmp/trace-printer.sh && sudo bash /tmp/trace-printer.sh"
    exit 1
fi

ARG_IP=""
CAPTURE_SEC=25
SWEEP_SEC=5
NON_INTERACTIVE=0
NO_SWEEP=0
EXTRA_IPS=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ip)        ARG_IP="${2:-}"; shift 2 ;;
        --time)      CAPTURE_SEC="${2:-25}"; shift 2 ;;
        --sweep-sec) SWEEP_SEC="${2:-5}"; shift 2 ;;
        --ips)       EXTRA_IPS="${2:-}"; shift 2 ;;
        --no-sweep)  NO_SWEEP=1; shift ;;
        -y|--yes)    NON_INTERACTIVE=1; shift ;;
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
REPORT_DIR="/var/log/trace-printer"

cleanup() {
    [[ -n "${TMP_PCAP:-}" && -f "$TMP_PCAP" ]] && rm -f "$TMP_PCAP"
}
trap cleanup EXIT

read_tty() {
    local prompt="$1" out_var="$2" val=""
    if [[ -r /dev/tty ]]; then
        read -r -p "$prompt" val < /dev/tty || val=""
    elif [[ -t 0 ]]; then
        read -r -p "$prompt" val || val=""
    fi
    val=$(echo "$val" | xargs)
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
    local ip="$1" label=""
    if command -v lpstat >/dev/null 2>&1; then
        label=$(lpstat -t 2>/dev/null | awk -v tip="$ip" '$0 ~ tip {print; exit}' | sed -E 's/.*device for ([^:]+):.*/\1/')
    fi
    if [[ -z "$label" ]] && command -v curl >/dev/null 2>&1; then
        label=$(curl -fsS --connect-timeout 0.5 --max-time 1 "http://${ip}/" 2>/dev/null \
            | tr '\n' ' ' \
            | sed -n 's/.*<title[^>]*>\([^<]*\)<\/title>.*/\1/Ip' \
            | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | head -c 45 || true)
    fi
    echo "${label:-Network Printer}"
}

probe_open_ports() {
    local ip="$1" openp=""
    command -v nc >/dev/null 2>&1 || { echo ""; return; }
    for p in 9100 631 515 80; do
        nc -z -w 1 "$ip" "$p" >/dev/null 2>&1 && openp+="${p},"
    done
    echo "${openp%,}"
}

check_target_quick() {
    local ip="$1"
    echo -e "\n${BOLD}=== KIEM TRA NHANH MAY IN ${ip} ===${NC}"
    ping -c 1 -W 1 "$ip" >/dev/null 2>&1 && ok "Ping ${ip}: ONLINE" || warn "Ping ${ip}: OFFLINE / INCOMPLETE"
    ip neigh show "$ip" 2>/dev/null || true
    if command -v nc >/dev/null 2>&1; then
        for p in 9100 631 515 80 443; do
            nc -z -w 1 "$ip" "$p" >/dev/null 2>&1 && echo "  - Port ${p}: OPEN" || echo "  - Port ${p}: CLOSED/TIMEOUT"
        done
    fi
}

fast_discover_hosts() {
    local out_file="$1"
    : > "$out_file"

    if [[ -n "${IFACE:-}" ]] && command -v arp-scan >/dev/null 2>&1; then
        info "Dang quet ARP nhanh bang arp-scan tren ${IFACE}..."
        timeout "$SWEEP_SEC" arp-scan --interface="$IFACE" --localnet --numeric --quiet 2>/dev/null \
            | awk '/^([0-9]{1,3}\.){3}[0-9]{1,3}[[:space:]]/{print $1}' >> "$out_file" || true
    elif [[ -n "${SUBNET_CIDR:-}" ]] && command -v fping >/dev/null 2>&1; then
        info "Dang quet nhanh bang fping tren ${SUBNET_CIDR}..."
        timeout "$SWEEP_SEC" fping -a -q -g "$SUBNET_CIDR" 2>/dev/null >> "$out_file" || true
    elif [[ -n "${LOCAL_IP:-}" ]]; then
        local net_prefix="${LOCAL_IP%.*}"
        info "Dang moi ping nhanh ${net_prefix}.0/24 (gioi han ${SWEEP_SEC}s)..."
        timeout "$SWEEP_SEC" bash -c '
            prefix="$1"; self="$2"
            for i in $(seq 1 254); do
                [[ "$i" -eq "$self" ]] && continue
                ping -c 1 -W 1 "${prefix}.${i}" >/dev/null 2>&1 &
            done
            wait
        ' _ "$net_prefix" "${LOCAL_IP##*.}" 2>/dev/null || true
    fi

    if [[ -n "${IFACE:-}" ]]; then
        ip neigh show dev "$IFACE" 2>/dev/null \
            | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' >> "$out_file" || true
    fi

    if [[ -n "${LOCAL_IP:-}" ]]; then
        for last in 10 13 16; do
            echo "${LOCAL_IP%.*}.${last}" >> "$out_file"
        done
    fi

    if [[ -n "$EXTRA_IPS" ]]; then
        IFS=',' read -ra eips <<< "$EXTRA_IPS"
        for eip in "${eips[@]}"; do
            eip=$(echo "$eip" | xargs)
            is_ipv4 "$eip" && echo "$eip" >> "$out_file"
        done
    fi

    sort -u -o "$out_file" "$out_file"
}

scan_and_select_printer() {
    detect_net
    if [[ -n "$ARG_IP" ]]; then
        if ! is_ipv4 "$ARG_IP"; then
            err "IP khong hop le: $ARG_IP"
            exit 1
        fi
        PRINTER_IP="$ARG_IP"
        return
    fi

    # O nhap IP truc tiep ngay dau (Enter = scan tu dong)
    if [[ "$NON_INTERACTIVE" -eq 0 ]]; then
        local direct_ip=""
        echo ""
        read_tty "O nhap IP may in truc tiep (vd: 172.21.0.10 / Enter de scan): " direct_ip
        if [[ -n "$direct_ip" ]]; then
            if is_ipv4 "$direct_ip"; then
                PRINTER_IP="$direct_ip"
                return
            else
                warn "Gia tri '${direct_ip}' khong phai IPv4 chuan, chuyen sang scan."
            fi
        fi
    fi

    echo -e "\n${BOLD}=== SCAN MAY IN TRONG MANG (${SUBNET_CIDR:-N/A} | IFACE: ${IFACE:-N/A}) ===${NC}"
    declare -a entries=()
    declare -A entry_idx=()

    upsert_entry() {
        local ip="$1" src="$2" ports="$3"
        is_ipv4 "$ip" || return
        [[ "$ip" == "${LOCAL_IP:-}" ]] && return
        local subnet_prefix="${ip%.*}.0/24"
        local label
        label=$(get_printer_label "$ip")

        if [[ -n "${entry_idx[$ip]:-}" ]]; then
            local idx="${entry_idx[$ip]}"
            IFS='|' read -r o_ip o_sub o_src o_ports o_label <<< "${entries[$idx]}"
            [[ "$o_src" != *"$src"* ]] && o_src="${o_src}+${src}"
            [[ -n "$ports" && "$o_ports" != *"$ports"* ]] && o_ports="${o_ports:-}${o_ports:+,}${ports}"
            [[ "$o_label" == "Network Printer" && "$label" != "Network Printer" ]] && o_label="$label"
            entries[$idx]="${o_ip}|${o_sub}|${o_src}|${o_ports}|${o_label}"
        else
            entry_idx[$ip]="${#entries[@]}"
            entries+=("${ip}|${subnet_prefix}|${src}|${ports}|${label}")
        fi
    }

    if command -v lpstat >/dev/null 2>&1; then
        while IFS= read -r line; do
            local qip
            qip=$(echo "$line" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1 || true)
            [[ -n "$qip" ]] && upsert_entry "$qip" "CUPS" "9100/631"
        done < <(lpstat -t 2>/dev/null | grep -E "device for|socket://|ipp://|http://" || true)
    fi
    if [[ -r /etc/cups/printers.conf ]]; then
        while IFS= read -r qip; do
            upsert_entry "$qip" "CUPS-CONF" "9100/631"
        done < <(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' /etc/cups/printers.conf 2>/dev/null || true)
    fi

    local hosts_file probe_file
    hosts_file=$(mktemp /tmp/printer-hosts.XXXXXX)
    probe_file=$(mktemp /tmp/printer-ports.XXXXXX)

    if [[ "$NO_SWEEP" -eq 0 ]]; then
        fast_discover_hosts "$hosts_file"
    else
        [[ -n "${IFACE:-}" ]] && ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' > "$hosts_file" || : > "$hosts_file"
        if [[ -n "${LOCAL_IP:-}" ]]; then
            for last in 10 13 16; do echo "${LOCAL_IP%.*}.${last}" >> "$hosts_file"; done
        fi
        if [[ -n "$EXTRA_IPS" ]]; then
            IFS=',' read -ra eips <<< "$EXTRA_IPS"
            for eip in "${eips[@]}"; do
                eip=$(echo "$eip" | xargs)
                is_ipv4 "$eip" && echo "$eip" >> "$hosts_file"
            done
        fi
        sort -u -o "$hosts_file" "$hosts_file"
    fi

    info "Dang do cong in (9100,631,515,80) song song..."
    local jobs_active=0
    while IFS= read -r tip; do
        is_ipv4 "$tip" || continue
        [[ "$tip" == "${LOCAL_IP:-}" ]] && continue
        (
            openp=$(probe_open_ports "$tip")
            [[ -n "$openp" ]] && printf "%s|%s\n" "$tip" "$openp" >> "$probe_file"
        ) &
        jobs_active=$((jobs_active + 1))
        if (( jobs_active >= 24 )); then
            wait -n 2>/dev/null || wait
            jobs_active=$((jobs_active - 1))
        fi
    done < "$hosts_file"
    wait

    while IFS='|' read -r tip openp; do
        [[ -n "$tip" ]] && upsert_entry "$tip" "PROBE" "$openp"
    done < "$probe_file"

    rm -f "$hosts_file" "$probe_file"

    if [[ ${#entries[@]} -eq 0 && -n "${IFACE:-}" ]]; then
        warn "Khong thay may in mo cong in. Liet ke ARP:"
        while IFS= read -r aip; do
            is_ipv4 "$aip" || continue
            [[ "$aip" == "${LOCAL_IP:-}" ]] && continue
            upsert_entry "$aip" "ARP" "-"
        done < <(ip neigh show dev "$IFACE" 2>/dev/null | awk '/([0-9]{1,3}\.){3}[0-9]{1,3}/{print $1}' | sort -u)
    fi

    echo ""
    printf "%-4s %-15s %-13s %-16s %-15s %s\n" "STT" "IP MAY IN" "DAY MANG" "NGUON" "PORTS" "TEN / QUEUE"
    local i=1
    for e in "${entries[@]}"; do
        IFS='|' read -r ip sub src ports label <<< "$e"
        printf "[%-2d] %-15s %-13s %-16s %-15s %s\n" "$i" "$ip" "$sub" "$src" "${ports:--}" "$label"
        i=$((i + 1))
    done

    local sel=""
    if [[ "$NON_INTERACTIVE" -eq 1 && ${#entries[@]} -ge 1 ]]; then
        sel="1"
    else
        echo ""
        read_tty "Chon STT, nhap IP truc tiep, hoac go 'm' de nhap lai IP: " sel
        if [[ "$sel" =~ ^[mM]$ ]]; then
            read_tty "Nhap IP may in: " sel
        elif [[ -z "$sel" && ${#entries[@]} -eq 1 ]]; then
            sel="1"
        fi
    fi

    if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#entries[@]} )); then
        PRINTER_IP="${entries[$((sel-1))]%%|*}"
    else
        PRINTER_IP="$sel"
    fi

    if ! is_ipv4 "$PRINTER_IP"; then
        err "IP khong hop le: '${PRINTER_IP}'"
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

    info "Bat goi tren ${IFACE:-any} (${CAPTURE_SEC}s) de tim IP nghi pham gan voi ${PRINTER_IP}..."
    TMP_PCAP=$(mktemp /tmp/printer-trace.XXXXXX)

    local filter="host ${PRINTER_IP}"
    [[ -n "${pmac:-}" ]] && filter="(host ${PRINTER_IP} or ether host ${pmac})"

    timeout "$CAPTURE_SEC" tcpdump -l -i "${IFACE:-any}" -nn \
        "${filter} and not (host ${LOCAL_IP:-0.0.0.0} and (port 80 or port 443))" \
        >"$TMP_PCAP" 2>&1 || true
# Vá đoạn này
    local suspect=""
        local alert_threshold="${ALERT_PACKETS:-20}"
        local top_srcs
        top_srcs=$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}\.[0-9]+ > '"${PRINTER_IP}"'\.(9100|631|515):' "$TMP_PCAP" 2>/dev/null \
            | awk '{print $1}' | sed -E 's/\.[0-9]+$//' \
            | grep -v -E "^(0\.0\.0\.0|${LOCAL_IP:-0\.0\.0\.0}|${PRINTER_IP})$" \
            | sort | uniq -c | sort -nr || true)
    
        if [[ -n "$top_srcs" ]]; then
            echo -e "\n${BOLD}=== THONG KE NGUON GUI TOI ${PRINTER_IP} ===${NC}" >&2
            echo "$top_srcs" >&2
            while read -r cnt sip; do
                if [[ -n "$sip" ]] && (( cnt >= alert_threshold )); then
                    warn "ALERT: ${sip} gui ${cnt} goi toi cong in cua ${PRINTER_IP} (nguong >= ${alert_threshold})"
                fi
            done <<< "$top_srcs"
            suspect=$(echo "$top_srcs" | awk 'NR==1{print $2}')
        fi
    
        if [[ -z "$suspect" ]]; then
            suspect=$(grep -E "ARP, Request who-has .* tell ${PRINTER_IP}" "$TMP_PCAP" 2>/dev/null \
                | sed -E 's/.*who-has ([0-9.]+) tell.*/\1/' \
                | grep -v -E "^(0\.0\.0\.0|${LOCAL_IP:-0\.0\.0\.0}|${PRINTER_IP})$" \
                | sort | uniq -c | sort -nr | awk 'NR==1{print $2}')
        fi
# Vá từ đây trở lên
    if [[ -z "$suspect" && "$NON_INTERACTIVE" -eq 0 ]]; then
        warn "Chua bat duoc IP tu dong tu tcpdump."
        read_tty "Nhap IP may tram nghi pham can truy xuat (hoac Enter de bo qua): " suspect
    fi

    if [[ -n "$suspect" ]] && is_ipv4 "$suspect"; then
        out_ref="$suspect"
    fi
}

print_final_report() {
    local sip="$1"
    if [[ -z "$sip" ]]; then
        warn "Khong co IP nghi pham de truy xuat cuoi."
        return
    fi

    echo -e "\n${BOLD}=== KET QUA TRUY VET MAY TRAM NGHI PHAM (${sip}) ===${NC}"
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

    mkdir -p "$REPORT_DIR" 2>/dev/null || true
    local report_file="${REPORT_DIR}/trace-${PRINTER_IP}-to-${sip}-$(date +%Y%m%d-%H%M%S).log"
    {
        echo "Printer IP: ${PRINTER_IP}"
        echo "Suspect IP: ${sip}"
        echo "Interface: ${IFACE:-N/A} (Local: ${LOCAL_IP:-N/A})"
        echo "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "--- ip neigh ---"
        ip neigh show "$sip" 2>/dev/null || true
        echo "--- arp ---"
        arp -an 2>/dev/null | grep -F "$sip" || true
        echo "--- nmblookup ---"
        command -v nmblookup >/dev/null 2>&1 && nmblookup -A "$sip" 2>/dev/null || true
        echo "--- tcpdump tail ---"
        [[ -n "${TMP_PCAP:-}" && -f "$TMP_PCAP" ]] && tail -n 80 "$TMP_PCAP"
    } > "$report_file" 2>/dev/null || true
    ok "Da luu log: ${report_file}"
}

scan_and_select_printer
check_target_quick "$PRINTER_IP"
find_suspect_ip_var SUSPECT_IP
print_final_report "$SUSPECT_IP"

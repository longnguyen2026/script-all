#!/usr/bin/env bash
# trace-printer-spam.sh - Khoanh vùng máy trạm đang đẩy job in lỗi/lặp tới máy in mạng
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

PRINTER_IP="${1:-}"
CAPTURE_SEC="${2:-20}"

check_deps() {
    local missing=()
    for cmd in ip ping tcpdump awk grep sort uniq; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        err "Thiếu công cụ bắt buộc: ${missing[*]}"
        info "Cài nhanh bằng: sudo apt update && sudo apt install -y tcpdump iputils-ping iproute2"
        exit 1
    fi
    command -v nc >/dev/null 2>&1 || warn "Không thấy 'nc' (netcat) - sẽ bỏ qua bước dò cổng TCP."
    command -v nmblookup >/dev/null 2>&1 || warn "Không thấy 'nmblookup' (samba-common-bin) - sẽ không tra được tên máy Windows qua NetBIOS."
    command -v avahi-resolve-address >/dev/null 2>&1 || true
}

select_printer_ip() {
    if [[ -n "$PRINTER_IP" ]]; then
        return
    fi

    echo -e "\n${BOLD}=== 1. DANH SÁCH MÁY IN / QUEUE TRÊN MÁY NÀY (CUPS) ===${NC}"
    if command -v lpstat >/dev/null 2>&1; then
        lpstat -t 2>/dev/null | grep -E "device for|printer " || true
    else
        warn "Không có lpstat (CUPS)."
    fi

    echo ""
    read -r -p "Nhập IP máy in cần kiểm tra (vd: 172.21.0.13): " PRINTER_IP
    if [[ ! "$PRINTER_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        err "IP không hợp lệ: $PRINTER_IP"
        exit 1
    fi
}

check_local_cups() {
    echo -e "\n${BOLD}=== 2. KIỂM TRA SPOOL & QUEUE CUPS CỤC BỘ ===${NC}"
    if command -v lpstat >/dev/null 2>&1; then
        local active_jobs
        active_jobs=$(lpstat -o 2>/dev/null | wc -l)
        if [[ "$active_jobs" -gt 0 ]]; then
            warn "Phát hiện ${active_jobs} job đang xếp hàng trên máy này:"
            lpstat -o
        else
            ok "Không có job nào đang kẹt trong hàng đợi CUPS cục bộ."
        fi

        if [[ -d /var/spool/cups ]]; then
            local data_files
            data_files=$(find /var/spool/cups -maxdepth 1 -name 'd*' 2>/dev/null | wc -l)
            info "Số file dữ liệu in (d*) lưu trong /var/spool/cups: ${data_files}"
        fi
    fi
}

check_printer_reachability() {
    echo -e "\n${BOLD}=== 3. KIỂM TRA KẾT NỐI & CỔNG MÁY IN (${PRINTER_IP}) ===${NC}"
    IFACE=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    LOCAL_IP=$(ip -o route get "$PRINTER_IP" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')

    if [[ -z "${IFACE:-}" ]]; then
        err "Không tìm thấy route/card mạng đi tới ${PRINTER_IP}."
        exit 1
    fi
    ok "Card mạng: ${IFACE} | IP máy này: ${LOCAL_IP:-unknown}"

    if ping -c 2 -W 1 "$PRINTER_IP" >/dev/null 2>&1; then
        ok "Ping tới ${PRINTER_IP} thành công."
    else
        warn "Ping tới ${PRINTER_IP} thất bại (có thể máy đang rút cáp, tắt nguồn hoặc chặn ICMP/sai VLAN)."
    fi

    PRINTER_MAC=$(ip neigh show "$PRINTER_IP" dev "$IFACE" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')
    if [[ -n "${PRINTER_MAC:-}" ]]; then
        ok "MAC máy in: ${PRINTER_MAC}"
    else
        warn "Chưa lấy được MAC của ${PRINTER_IP} trong bảng ARP."
    fi

    if command -v nc >/dev/null 2>&1; then
        info "Dò cổng trên ${PRINTER_IP} (9100=RAW, 631=IPP, 515=LPD, 80=HTTP, 443=HTTPS):"
        for port in 9100 631 515 80 443; do
            if nc -z -w 1 "$PRINTER_IP" "$port" >/dev/null 2>&1; then
                echo -e "  - Port ${port}: ${GREEN}OPEN${NC}"
            else
                echo -e "  - Port ${port}: CLOSED/FILTERED"
            fi
        done
    fi
}

capture_and_analyze() {
    echo -e "\n${BOLD}=== 4. BẮT GÓI TIN TRÊN ${IFACE} (${CAPTURE_SEC}s) ===${NC}"
    info "Gợi ý: Rút bớt giấy ra nếu sợ tốn giấy, sau đó cắm cáp mạng máy in (nếu đang rút)."
    info "Đang lắng nghe mọi gói tin tới/từ ${PRINTER_IP} (bỏ qua HTTP port 80/443 của chính máy này)..."

    local tmp_log
    tmp_log=$(mktemp /tmp/trace-printer.XXXXXX)
    trap 'rm -f "$tmp_log"' EXIT

    local filter="host ${PRINTER_IP}"
    if [[ -n "${PRINTER_MAC:-}" ]]; then
        filter="(host ${PRINTER_IP} or ether host ${PRINTER_MAC})"
    fi

    # Bỏ qua traffic quản trị web port 80/443 giữa máy kiểm tra và máy in để log sạch
    timeout "${CAPTURE_SEC}" tcpdump -l -i "$IFACE" -nn \
        "${filter} and not (host ${LOCAL_IP:-0.0.0.0} and (port 80 or port 443))" \
        >"$tmp_log" 2>&1 || true

    echo -e "\n${BOLD}--- Log thô (tối đa 30 dòng đầu) ---${NC}"
    head -n 30 "$tmp_log"
    echo -e "${BOLD}------------------------------------${NC}"

    # 1. Tìm IP gửi trực tiếp vào cổng in 9100 / 631 / 515
    local print_senders
    print_senders=$(grep -E "> ${PRINTER_IP}\.(9100|631|515):" "$tmp_log" 2>/dev/null \
        | awk '{print $3}' \
        | sed -E 's/\.[0-9]+$//' \
        | sort | uniq -c | sort -nr || true)

    # 2. Tìm IP mà máy in đang hỏi ARP (như case 172.21.0.15)
    local arp_targets
    arp_targets=$(grep -E "ARP, Request who-has .* tell ${PRINTER_IP}" "$tmp_log" 2>/dev/null \
        | sed -E 's/.*who-has ([0-9.]+) tell.*/\1/' \
        | sort | uniq -c | sort -nr || true)

    # Gom danh sách IP nghi phạm
    local suspects=()
    while read -r _ ip; do
        [[ -n "${ip:-}" && "$ip" != "$PRINTER_IP" ]] && suspects+=("$ip")
    done <<< "$print_senders"

    while read -r _ ip; do
        [[ -n "${ip:-}" && "$ip" != "$PRINTER_IP" ]] && suspects+=("$ip")
    done <<< "$arp_targets"

    # Lọc trùng
    local uniq_suspects=()
    if [[ ${#suspects[@]} -gt 0 ]]; then
        mapfile -t uniq_suspects < <(printf "%s\n" "${suspects[@]}" | sort -u)
    fi

    echo -e "\n${BOLD}=== 5. KẾT QUẢ KHOANH VÙNG ===${NC}"
    if [[ -n "$print_senders" ]]; then
        ok "Phát hiện IP gửi TRỰC TIẾP vào cổng in (9100/631/515):"
        echo "$print_senders" | awk '{printf "  -> %s (%s gói)\n", $2, $1}'
    else
        warn "Không bắt được gói trực tiếp vào cổng 9100/631/515 trên ${IFACE}."
    fi

    if [[ -n "$arp_targets" ]]; then
        warn "Phát hiện IP mà máy in chủ động dò ARP (nghi phạm liên lạc ẩn/cùng switch):"
        echo "$arp_targets" | awk '{printf "  -> %s (%s lần hỏi)\n", $2, $1}'
    fi

    if [[ ${#uniq_suspects[@]} -eq 0 ]]; then
        warn "Chưa bắt được IP nghi phạm nào trong ${CAPTURE_SEC}s."
        info "Gợi ý tiếp theo: Tra MAC ${PRINTER_MAC:-<MAC_MAY_IN>} trên switch để tắt/cô lập port, hoặc bật Port Mirror."
        return
    fi

    echo -e "\n${BOLD}=== 6. ĐỊNH DANH MÁY TÍNH NGHI PHẠM ===${NC}"
    for sip in "${uniq_suspects[@]}"; do
        echo -e "\n${CYAN}>>> Kiểm tra máy: ${BOLD}${sip}${NC}"
        local ping_out ttl os_guess smac hostname
        ping_out=$(ping -c 2 -W 1 "$sip" 2>/dev/null || true)
        if [[ -n "$ping_out" ]]; then
            ttl=$(echo "$ping_out" | grep -oE 'ttl=[0-9]+' | head -n1 | cut -d= -f2 || true)
            if [[ -n "$ttl" ]]; then
                if [[ "$ttl" -ge 120 ]]; then
                    os_guess="Windows (TTL=${ttl})"
                elif [[ "$ttl" -ge 60 ]]; then
                    os_guess="Linux/macOS (TTL=${ttl})"
                else
                    os_guess="Khác (TTL=${ttl})"
                fi
            else
                os_guess="Không xác định"
            fi
            echo "  - Ping: ONLINE | Dự đoán OS: ${os_guess}"
        else
            echo "  - Ping: OFFLINE hoặc chặn ICMP"
        fi

        smac=$(ip neigh show "$sip" dev "$IFACE" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="lladdr"){print $(i+1); exit}}')
        [[ -n "${smac:-}" ]] && echo "  - MAC: ${smac}"

        hostname=""
        if command -v nmblookup >/dev/null 2>&1; then
            hostname=$(nmblookup -A "$sip" 2>/dev/null | awk '/<00>/ && $0 !~ /<GROUP>/ {print $1; exit}' || true)
        fi
        if [[ -z "$hostname" ]] && command -v avahi-resolve-address >/dev/null 2>&1; then
            hostname=$(avahi-resolve-address "$sip" 2>/dev/null | awk '{print $2}' || true)
        fi
        [[ -n "$hostname" ]] && echo -e "  - Tên máy: ${GREEN}${hostname}${NC}" || echo "  - Tên máy: (không phân giải được)"

        if command -v nc >/dev/null 2>&1; then
            local open_ports=()
            for p in 445 631 9100 3389 22; do
                nc -z -w 1 "$sip" "$p" >/dev/null 2>&1 && open_ports+=("$p")
            done
            if [[ ${#open_ports[@]} -gt 0 ]]; then
                echo "  - Cổng mở: ${open_ports[*]}"
            else
                echo "  - Cổng mở: (không thấy 445/631/9100/3389/22)"
            fi
        fi
    done

    echo -e "\n${BOLD}=== HƯỚNG XỬ LÝ NHANH ===${NC}"
    echo "  * Nếu là máy Windows: vào máy đó kiểm tra Hàng đợi in, hoặc chạy CMD Admin:"
    echo "    net stop spooler && del /Q /F %systemroot%\\System32\\spool\\PRINTERS\\* && net start spooler"
    echo "  * Nếu là máy Linux: kiểm tra 'lpstat -o' và xóa queue lỗi bằng 'sudo cancel -a'."
    echo "  * Nếu vẫn tái diễn: tra MAC máy in (${PRINTER_MAC:-N/A}) trên switch để shutdown/cô lập port."
}

check_deps
select_printer_ip
check_local_cups
check_printer_reachability
capture_and_analyze

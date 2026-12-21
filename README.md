## Lệnh hiển thị menu cài tổng hợp
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/menu.sh)
````
### Truy vết máy in lỗi spam qua mạng
````bash
curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/trace-printer.sh | sudo bash
````

### Sửa lỗi máy in thông báo lỗi trước rồi mới in 
````bash
curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/fix-flag-in.sh | sudo bash
### Truy vết máy in lỗi spam qua mạng
````

## Lệnh cài Font-VNI
````bash
curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/install-vni.sh | sudo bash
````

## Lệnh cài tăng ram ảo và chống tràn ram
````bash
curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/swap-ram.sh | sudo bash
````

## Tạo icon desktop như Windows
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/icon-desktop-kubuntu.sh)
````#!/usr/bin/env bash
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


## Lệnh khôi phục mở cửa sổ thư mục tải file trên Top
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/open-windows-chrome.sh.sh)
````

## Lệnh tăng tốc xoá file trên Kubuntu
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/fix-kubuntu-trash.sh)
````

## Lệnh dọn dẹp rác hệ thống Kubuntu
````bah
curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/clear.sh | sudo bash
````

## Cài đặt hoặc gỡ bỏ Zalo trên máy tính
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/zola.sh)
````

## Share và Unshare máy in đang kết nối cổng USB
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/share-printer.sh)
````
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/unshare-printer.sh)
````

## Chỉnh độ phân giải màn hình
````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/vga.sh)
````

````bash
bash <(curl -fsSL https://raw.githubusercontent.com/longnguyen2026/script-all/main/vga.sh) --remove
````

#!/usr/bin/env bash
# LONG PRO HARDWARE DIAGNOSTIC v1.0
# Read-only diagnostics for Kubuntu, Ubuntu and Linux Mint.
set -Eeuo pipefail
IFS=$'\n\t'

VERSION="1.0"
APP="LONG PRO HARDWARE DIAGNOSTIC"
REPORT_ROOT="${HOME}/LONG-PRO-DIAGNOSTIC"
STAMP="$(date '+%Y-%m-%d_%H%M%S')"
REPORT_DIR="${REPORT_ROOT}/${STAMP}"
mkdir -p "$REPORT_DIR"
LOG="${REPORT_DIR}/diagnostic.log"
SUMMARY="${REPORT_DIR}/FINAL-REPORT.txt"
exec > >(tee -a "$LOG") 2>&1

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; RESET='\033[0m'

info(){ echo -e "${BLUE}[INFO]${RESET} $*"; }
ok(){ echo -e "${GREEN}[OK]${RESET} $*"; }
warn(){ echo -e "${YELLOW}[WARN]${RESET} $*"; }
bad(){ echo -e "${RED}[ERROR]${RESET} $*"; }
have(){ command -v "$1" >/dev/null 2>&1; }

need_sudo() {
    if [[ "${EUID}" -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi
}

install_tools() {
    local missing=()
    for c in smartctl sensors lshw inxi; do have "$c" || missing+=("$c"); done
    if ((${#missing[@]} == 0)); then
        ok "Các công cụ chẩn đoán cơ bản đã có."
        return
    fi
    echo "Thiếu công cụ: ${missing[*]}"
    read -r -p "Cài bổ sung bằng apt? [y/N]: " ans
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { warn "Bỏ qua cài đặt công cụ."; return; }
    need_sudo
    $SUDO apt-get update
    $SUDO apt-get install -y smartmontools lm-sensors lshw inxi
}

section(){ echo; echo "============================================================"; echo "$*"; echo "============================================================"; }

system_info() {
    section "THÔNG TIN HỆ THỐNG"
    {
        echo "Ngày kiểm tra: $(date -Is)"
        echo "Hostname: $(hostname)"
        echo "Kernel: $(uname -a)"
        echo
        if [[ -r /etc/os-release ]]; then cat /etc/os-release; fi
        echo
        echo "--- CPU ---"; lscpu 2>&1 || true
        echo
        echo "--- RAM ---"; free -h 2>&1 || true
        echo
        echo "--- PCI / GPU ---"; lspci 2>&1 | grep -Ei 'VGA|3D|Display|Audio|Ethernet|Network' || true
        echo
        echo "--- Block devices ---"; lsblk -o NAME,TYPE,SIZE,MODEL,ROTA,TRAN,FSTYPE,MOUNTPOINTS 2>&1 || true
    } | tee "${REPORT_DIR}/system-info.txt"
}

disk_check() {
    section "KIỂM TRA HDD / SSD / NVME"
    local out="${REPORT_DIR}/disk-health.txt"
    {
        echo "=== Thiết bị lưu trữ ==="
        lsblk -d -o NAME,PATH,SIZE,MODEL,ROTA,TRAN 2>&1 || true
        echo
        if have smartctl; then
            while read -r dev; do
                [[ -b "$dev" ]] || continue
                echo "---------------- $dev ----------------"
                sudo smartctl -H -A "$dev" 2>&1 || true
            done < <(lsblk -dpno NAME,TYPE | awk '$2=="disk"{print $1}')
        else
            echo "Chưa có smartctl. Cài gói smartmontools để đọc SMART."
        fi
        echo
        echo "=== Kernel storage errors (boot hiện tại) ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'I/O error|medium error|uncorrect|ata[0-9].*error|nvme.*(error|reset)|buffer I/O|EXT4-fs error|BTRFS.*error' | tail -n 150 || true
    } | tee "$out"
}

memory_check() {
    section "KIỂM TRA RAM / BỘ NHỚ"
    {
        echo "=== Memory usage ==="; free -h
        echo
        echo "=== Swap ==="; swapon --show 2>&1 || true
        echo
        echo "=== OOM / memory errors (boot hiện tại) ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'out of memory|oom-killer|killed process|memory failure|EDAC|MCE|hardware error' | tail -n 150 || true
        echo
        echo "=== RAM hardware inventory ==="
        if have dmidecode; then sudo dmidecode --type memory 2>&1 | grep -Ei 'Locator:|Size:|Type:|Speed:|Configured Memory Speed:|Manufacturer:|Part Number:' || true
        else echo "Chưa có dmidecode."; fi
    } | tee "${REPORT_DIR}/memory.txt"
    warn "Script không chạy MemTest86/Memtest86+ và không thể kết luận RAM tốt chỉ từ báo cáo hệ điều hành."
}

cpu_temperature_check() {
    section "CPU / NHIỆT ĐỘ"
    {
        echo "=== CPU load ==="; uptime
        echo
        echo "=== Sensors ==="
        if have sensors; then sensors 2>&1 || true; else echo "Chưa có lm-sensors."; fi
        echo
        echo "=== CPU / machine-check / thermal events ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'thermal|temperature|critical temperature|throttl|machine check|mce:|hardware error|watchdog|soft lockup|hard lockup' | tail -n 150 || true
    } | tee "${REPORT_DIR}/cpu-temperature.txt"
}

gpu_check() {
    section "KIỂM TRA GPU / DRIVER"
    {
        echo "=== GPU devices ==="; lspci -nnk 2>&1 | grep -A4 -Ei 'VGA|3D|Display' || true
        echo
        echo "=== GPU-related kernel errors ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'amdgpu|i915|xe .*gpu|NVRM|nvidia|nouveau|GPU HANG|ring .*timeout|GPU reset|drm.*(error|fail|timeout)' | tail -n 200 || true
        echo
        echo "=== NVIDIA status ==="
        if have nvidia-smi; then nvidia-smi 2>&1 || true; else echo "Không phát hiện nvidia-smi (có thể không dùng NVIDIA)."; fi
    } | tee "${REPORT_DIR}/gpu.txt"
}

crash_analysis() {
    section "PHÂN TÍCH TREO MÁY / LẦN KHỞI ĐỘNG TRƯỚC"
    local out="${REPORT_DIR}/crash-analysis.txt"
    {
        echo "=== Boot history ==="; journalctl --list-boots --no-pager 2>&1 || true
        echo
        echo "=== Previous boot: priority warning and above ==="
        journalctl -b -1 -p warning..alert --no-pager -o short-iso 2>&1 | tail -n 500 || true
        echo
        echo "=== Previous boot: likely freeze / hardware signatures ==="
        journalctl -b -1 --no-pager -o short-iso 2>/dev/null | grep -Ei 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|thermal|oom-killer|killed process|EXT4-fs error|BTRFS.*error|Call Trace' | tail -n 300 || true
        echo
        echo "=== Current boot: likely signatures ==="
        journalctl -b --no-pager -o short-iso 2>/dev/null | grep -Ei 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|thermal|oom-killer|killed process|EXT4-fs error|BTRFS.*error' | tail -n 300 || true
        echo
        echo "=== Previous boot journal availability ==="
        journalctl -b -1 -n 3 --no-pager 2>&1 || true
        echo "Ghi chú: nếu journalctl không có boot -1, hệ thống có thể chưa bật lưu journal dạng persistent."
    } | tee "$out"
}

make_summary() {
    section "TỔNG HỢP NHẬN ĐỊNH SƠ BỘ"
    {
        echo "$APP v${VERSION}"
        echo "Thời gian: $(date -Is)"
        echo "Máy: $(hostname)"
        echo "Hệ điều hành: $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Unknown}")"
        echo
        echo "BÁO CÁO TỰ ĐỘNG THEO TỪ KHÓA"
        local hits=0
        for f in disk-health.txt memory.txt cpu-temperature.txt gpu.txt crash-analysis.txt; do
            [[ -f "${REPORT_DIR}/$f" ]] || continue
            if grep -Eiq 'I/O error|medium error|uncorrect|nvme.*(reset|timeout|error)|ata[0-9].*error|GPU HANG|GPU reset|ring .*timeout|soft lockup|hard lockup|kernel panic|MCE|machine check|EXT4-fs error|BTRFS.*error|oom-killer|Out of memory|critical temperature' "${REPORT_DIR}/$f"; then
                echo "[CAN XEM XET] Có từ khóa bất thường trong $f"
                grep -Ein 'I/O error|medium error|uncorrect|nvme.*(reset|timeout|error)|ata[0-9].*error|GPU HANG|GPU reset|ring .*timeout|soft lockup|hard lockup|kernel panic|MCE|machine check|EXT4-fs error|BTRFS.*error|oom-killer|Out of memory|critical temperature' "${REPORT_DIR}/$f" | head -n 12 || true
                hits=$((hits+1))
            fi
        done
        echo
        if ((hits == 0)); then
            echo "Chưa phát hiện các mẫu lỗi phổ biến trong những log đã đọc."
            echo "Điều này KHÔNG chứng minh phần cứng hoàn toàn tốt."
        else
            echo "Có dấu hiệu cần kiểm tra thêm ở ${hits} nhóm báo cáo."
            echo "Từ khóa chỉ là dấu hiệu; cần đối chiếu thời điểm treo và kiểm tra trực tiếp."
        fi
        echo
        echo "GIỚI HẠN"
        echo "- Nếu máy bị giữ nút nguồn do treo cứng, log cuối có thể không được ghi."
        echo "- Boot -1 chỉ có dữ liệu nếu journal được lưu và lần khởi động trước còn tồn tại."
        echo "- SMART không thay thế kiểm tra bề mặt và không bảo đảm dự đoán mọi lỗi ổ."
        echo "- Muốn kiểm tra RAM sâu cần khởi động MemTest86/Memtest86+."
        echo
        echo "Thư mục báo cáo: ${REPORT_DIR}"
    } | tee "$SUMMARY"
}

run_all() {
    system_info
    disk_check
    memory_check
    cpu_temperature_check
    gpu_check
    crash_analysis
    make_summary
}

menu() {
    while true; do
        echo
        echo -e "${CYAN}============================================================${RESET}"
        echo -e "${CYAN} ${APP} v${VERSION}${RESET}"
        echo -e "${CYAN}============================================================${RESET}"
        echo "1. Kiểm tra toàn bộ máy"
        echo "2. Kiểm tra HDD / SSD / NVMe"
        echo "3. Kiểm tra RAM"
        echo "4. Kiểm tra CPU / nhiệt độ"
        echo "5. Kiểm tra GPU / driver"
        echo "6. Phân tích treo máy / log khởi động trước"
        echo "7. Mở thư mục báo cáo"
        echo "0. Thoát"
        read -r -p "Chọn chức năng: " choice
        case "$choice" in
            1) run_all ;;
            2) disk_check ;;
            3) memory_check ;;
            4) cpu_temperature_check ;;
            5) gpu_check ;;
            6) crash_analysis ;;
            7) xdg-open "$REPORT_ROOT" >/dev/null 2>&1 || echo "$REPORT_ROOT" ;;
            0) break ;;
            *) warn "Lựa chọn không hợp lệ." ;;
        esac
        echo
        read -r -p "Nhấn Enter để tiếp tục..." _
    done
}

echo "$APP v${VERSION}"
echo "Báo cáo phiên này: ${REPORT_DIR}"
echo "Chế độ đọc/thu thập thông tin; không tự sửa ổ đĩa hoặc thay đổi cấu hình."
install_tools
menu

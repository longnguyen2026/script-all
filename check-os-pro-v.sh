#!/usr/bin/env bash
# LONG PRO HARDWARE DIAGNOSTIC v1.1 - Vietnamese diagnosis and remediation guide
# Read-only diagnostics. Does not repair disks, alter partitions, or run stress tests.
set -Eeuo pipefail
IFS=$'\n\t'

VERSION="1.1"
APP="LONG PRO HARDWARE DIAGNOSTIC"
REPORT_ROOT="${HOME}/LONG-PRO-DIAGNOSTIC"
STAMP="$(date '+%Y-%m-%d_%H%M%S')"
REPORT_DIR="${REPORT_ROOT}/${STAMP}"
mkdir -p "$REPORT_DIR"
LOG="${REPORT_DIR}/nhat-ky-chay.txt"
SUMMARY="${REPORT_DIR}/BAO-CAO-TONG-HOP.txt"
exec > >(tee -a "$LOG") 2>&1

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; RESET='\033[0m'
SUDO=""
[[ "${EUID}" -eq 0 ]] || SUDO="sudo"

info(){ echo -e "${BLUE}[THÔNG TIN]${RESET} $*"; }
ok(){ echo -e "${GREEN}[TỐT]${RESET} $*"; }
warn(){ echo -e "${YELLOW}[CẢNH BÁO]${RESET} $*"; }
bad(){ echo -e "${RED}[NGUY HIỂM]${RESET} $*"; }
section(){ echo; echo "============================================================"; echo "$*"; echo "============================================================"; }
have(){ command -v "$1" >/dev/null 2>&1; }
run_priv(){ if [[ -n "$SUDO" ]]; then "$SUDO" "$@"; else "$@"; fi; }

install_tools() {
    local missing=()
    for c in smartctl sensors lshw inxi dmidecode; do have "$c" || missing+=("$c"); done
    ((${#missing[@]} == 0)) && { ok "Đã có các công cụ chẩn đoán phổ biến."; return; }
    echo "Công cụ còn thiếu: ${missing[*]}"
    read -r -p "Bạn có muốn cài bổ sung bằng APT không? [y/N]: " ans
    [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]] || { warn "Bỏ qua cài đặt. Một số mục kiểm tra có thể thiếu dữ liệu."; return; }
    have apt-get || { warn "Không tìm thấy apt-get; bỏ qua cài đặt tự động."; return; }
    run_priv apt-get update
    run_priv apt-get install -y smartmontools lm-sensors lshw inxi dmidecode
}

system_info() {
    section "1. THÔNG TIN MÁY TÍNH"
    {
        echo "Thời gian kiểm tra: $(date -Is)"
        echo "Tên máy: $(hostname)"
        echo "Kernel: $(uname -r)"
        . /etc/os-release 2>/dev/null || true
        echo "Hệ điều hành: ${PRETTY_NAME:-Không xác định}"
        echo
        echo "--- CPU ---"; lscpu 2>&1 || true
        echo
        echo "--- RAM ---"; free -h 2>&1 || true
        echo
        echo "--- GPU và thiết bị PCI ---"; lspci -nnk 2>&1 | grep -A4 -Ei 'VGA|3D|Display' || true
        echo
        echo "--- Ổ đĩa và phân vùng ---"; lsblk -o NAME,TYPE,SIZE,MODEL,ROTA,TRAN,FSTYPE,MOUNTPOINTS 2>&1 || true
        echo
        echo "--- Dung lượng phân vùng ---"; df -hT 2>&1 || true
    } | tee "${REPORT_DIR}/01-thong-tin-may.txt"
}

disk_check() {
    section "2. KIỂM TRA Ổ CỨNG HDD / SSD / NVMe"
    local out="${REPORT_DIR}/02-suc-khoe-o-dia.txt"
    {
        echo "=== Danh sách ổ đĩa ==="
        lsblk -d -o NAME,PATH,SIZE,MODEL,ROTA,TRAN 2>&1 || true
        echo
        if have smartctl; then
            while read -r dev; do
                [[ -b "$dev" ]] || continue
                echo "---------------- SMART: $dev ----------------"
                run_priv smartctl -H -A "$dev" 2>&1 || true
            done < <(lsblk -dpno NAME,TYPE | awk '$2=="disk"{print $1}')
        else
            echo "Thiếu smartctl. Cài gói smartmontools để đọc dữ liệu SMART."
        fi
        echo
        echo "=== Lỗi ổ đĩa trong nhật ký Kernel hiện tại ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'I/O error|medium error|uncorrect|ata[0-9].*error|nvme.*(error|reset|timeout)|buffer I/O|EXT4-fs error|BTRFS.*error' | tail -n 160 || true
    } | tee "$out"

    if grep -Eiq 'SMART overall-health.*FAILED|Critical Warning:.*0x[1-9a-f]|Media and Data Integrity Errors:[[:space:]]*[1-9]|Current_Pending_Sector.*[1-9]|Offline_Uncorrectable.*[1-9]|Reallocated_Sector_Ct.*[1-9]|I/O error|medium error|uncorrectable' "$out"; then
        bad "Có chỉ dấu cần kiểm tra kỹ ở ổ đĩa. Chưa thể kết luận chỉ từ một chỉ số."
        cat <<'GUIDE'
HƯỚNG XỬ LÝ ĐỀ XUẤT:
1. Sao lưu dữ liệu quan trọng sang thiết bị khác càng sớm càng tốt nếu có lỗi đọc/ghi hoặc lỗi SMART.
2. Ghi lại model và tên thiết bị trong báo cáo; kiểm tra lại cáp SATA/nguồn đối với HDD/SSD SATA.
3. Với NVMe, kiểm tra nhiệt độ, khe cắm và firmware theo hướng dẫn của nhà sản xuất.
4. Không chạy badblocks chế độ ghi hoặc công cụ sửa filesystem khi chưa sao lưu.
5. Nếu chỉ số lỗi tăng, ổ thường xuyên mất kết nối hoặc SMART báo FAILED, cân nhắc thay ổ.
GUIDE
    else
        ok "Chưa thấy mẫu lỗi ổ đĩa phổ biến trong dữ liệu đã thu thập."
        echo "Lưu ý: SMART tốt không bảo đảm ổ đĩa không thể hỏng."
    fi
}

memory_check() {
    section "3. KIỂM TRA RAM VÀ BỘ NHỚ"
    local out="${REPORT_DIR}/03-ram-va-bo-nho.txt"
    {
        echo "=== Tình trạng RAM ==="; free -h
        echo
        echo "=== Swap ==="; swapon --show 2>&1 || true
        echo
        echo "=== Dấu hiệu OOM / lỗi RAM phần cứng ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'out of memory|oom-killer|killed process|memory failure|EDAC|MCE|hardware error' | tail -n 160 || true
        echo
        echo "=== Thông tin khe RAM (nếu BIOS cung cấp) ==="
        if have dmidecode; then run_priv dmidecode --type memory 2>&1 | grep -Ei 'Locator:|Size:|Type:|Speed:|Configured Memory Speed:|Manufacturer:|Part Number:' || true
        else echo "Không có dmidecode."; fi
    } | tee "$out"

    if grep -Eiq 'out of memory|oom-killer|killed process' "$out"; then
        warn "Có dấu hiệu hệ thống thiếu RAM hoặc ứng dụng dùng quá nhiều bộ nhớ."
        cat <<'GUIDE'
HƯỚNG XỬ LÝ ĐỀ XUẤT:
1. Xem ứng dụng dùng RAM bằng lệnh: free -h
2. Mở System Monitor để xác định tiến trình chiếm nhiều RAM; lưu công việc trước khi đóng ứng dụng.
3. Kiểm tra Swap bằng: swapon --show
4. Cập nhật hoặc điều tra ứng dụng bị rò rỉ bộ nhớ nếu tiến trình tăng RAM liên tục.
5. Chỉ cân nhắc nâng RAM khi nhu cầu thực tế thường xuyên vượt dung lượng hiện có.
GUIDE
    elif grep -Eiq 'EDAC|memory failure|MCE|hardware error' "$out"; then
        warn "Có log liên quan lỗi bộ nhớ/phần cứng; cần kiểm tra RAM chuyên sâu."
        echo "Hướng xử lý: sao lưu dữ liệu; chạy MemTest86/Memtest86+ từ USB hoặc menu boot trong nhiều lượt; kiểm tra từng thanh RAM và khe cắm."
    else
        ok "Chưa thấy dấu hiệu OOM hoặc lỗi RAM phần cứng trong log hiện có."
    fi
    warn "Không thể xác nhận RAM hoàn toàn tốt chỉ bằng kiểm tra trong hệ điều hành; cần MemTest86/Memtest86+ để kiểm tra sâu."
}

cpu_temperature_check() {
    section "4. KIỂM TRA CPU VÀ NHIỆT ĐỘ"
    local out="${REPORT_DIR}/04-cpu-nhiet-do.txt"
    {
        echo "=== Tải hệ thống ==="; uptime
        echo
        echo "=== Cảm biến nhiệt độ ==="
        if have sensors; then sensors 2>&1 || true; else echo "Thiếu lm-sensors."; fi
        echo
        echo "=== Log nhiệt độ / CPU lockup / Machine Check ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'thermal|temperature|critical temperature|throttl|machine check|mce:|hardware error|watchdog|soft lockup|hard lockup' | tail -n 180 || true
    } | tee "$out"
    if grep -Eiq 'critical temperature|thermal shutdown|hard lockup|soft lockup|machine check|mce:' "$out"; then
        warn "Có dấu hiệu bất thường liên quan nhiệt độ, CPU hoặc kernel lockup."
        cat <<'GUIDE'
HƯỚNG XỬ LÝ ĐỀ XUẤT:
1. Đảm bảo khe hút/xả gió không bị che; vệ sinh bụi khi đã tắt máy và ngắt nguồn.
2. Kiểm tra quạt CPU và quạt thùng máy có quay bình thường không.
3. Theo dõi nhiệt độ khi máy tải cao; không tiếp tục ép tải nếu nhiệt độ chạm ngưỡng cảnh báo của nhà sản xuất.
4. Kiểm tra tản nhiệt và keo tản nhiệt nếu nhiệt độ cao bất thường.
5. Với Machine Check Exception lặp lại, kiểm tra RAM, CPU, bo mạch chủ, nguồn và firmware; log đơn lẻ chưa xác định được linh kiện hỏng.
GUIDE
    else
        ok "Chưa thấy mẫu lỗi nhiệt độ/CPU lockup phổ biến trong log hiện tại."
    fi
}

gpu_check() {
    section "5. KIỂM TRA GPU VÀ DRIVER ĐỒ HỌA"
    local out="${REPORT_DIR}/05-gpu-va-driver.txt"
    {
        echo "=== GPU và driver đang sử dụng ==="; lspci -nnk 2>&1 | grep -A5 -Ei 'VGA|3D|Display' || true
        echo
        echo "=== Log GPU ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'amdgpu|i915|xe .*gpu|NVRM|nvidia|nouveau|GPU HANG|ring .*timeout|GPU reset|drm.*(error|fail|timeout)' | tail -n 220 || true
        echo
        echo "=== NVIDIA (nếu có) ==="
        if have nvidia-smi; then nvidia-smi 2>&1 || true; else echo "Không có nvidia-smi hoặc máy không dùng NVIDIA."; fi
    } | tee "$out"
    if grep -Eiq 'GPU HANG|GPU reset|ring .*timeout|NVRM:.*Xid|amdgpu.*(timeout|reset|failed)|i915.*(hang|reset|error)' "$out"; then
        warn "Có dấu hiệu GPU hoặc driver đồ họa bị treo/reset."
        cat <<'GUIDE'
HƯỚNG XỬ LÝ ĐỀ XUẤT:
1. Ghi nhận tên GPU, driver và phiên bản Kernel trong báo cáo.
2. Cài cập nhật hệ thống từ nguồn chính thức của Ubuntu/Linux Mint; khởi động lại và theo dõi.
3. Với NVIDIA, kiểm tra Additional Drivers và chọn driver được hệ điều hành khuyến nghị; tránh cài driver từ script không rõ nguồn.
4. Nếu lỗi bắt đầu sau khi cập nhật Kernel/driver, thử khởi động bằng Kernel trước đó từ GRUB để đối chiếu.
5. Nếu vẫn lỗi ở nhiều phiên bản driver, kiểm tra nhiệt độ, nguồn cấp và phần cứng GPU.
GUIDE
    else
        ok "Chưa thấy mẫu lỗi GPU phổ biến trong log hiện tại."
    fi
}

crash_analysis() {
    section "6. PHÂN TÍCH TREO MÁY VÀ LẦN KHỞI ĐỘNG TRƯỚC"
    local out="${REPORT_DIR}/06-phan-tich-treo-may.txt"
    {
        echo "=== Danh sách các lần khởi động được lưu ==="
        journalctl --list-boots --no-pager 2>&1 || true
        echo
        echo "=== Cảnh báo và lỗi của lần khởi động trước ==="
        journalctl -b -1 -p warning..alert --no-pager -o short-iso 2>&1 | tail -n 500 || true
        echo
        echo "=== Dấu hiệu treo máy của lần khởi động trước ==="
        journalctl -b -1 --no-pager -o short-iso 2>/dev/null | grep -Ei 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|thermal|oom-killer|killed process|EXT4-fs error|BTRFS.*error|Call Trace' | tail -n 320 || true
        echo
        echo "=== Dấu hiệu treo máy của lần khởi động hiện tại ==="
        journalctl -b --no-pager -o short-iso 2>/dev/null | grep -Ei 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|thermal|oom-killer|killed process|EXT4-fs error|BTRFS.*error' | tail -n 320 || true
    } | tee "$out"

    if ! journalctl -b -1 -n 1 --no-pager >/dev/null 2>&1 || ! journalctl --list-boots --no-pager 2>/dev/null | grep -qE '^-1[[:space:]]'; then
        warn "Không thấy dữ liệu boot trước hoặc journal chưa lưu lịch sử phù hợp."
        cat <<'GUIDE'
CÁCH BẬT LƯU NHẬT KÝ BỀN VỮNG CHO LẦN SAU (tùy chọn):
Lệnh sau tạo thư mục journal persistent. Cần quyền quản trị:
  sudo mkdir -p /var/log/journal
  sudo systemd-tmpfiles --create --prefix /var/log/journal
  sudo journalctl --flush
Sau đó khởi động lại máy. Đây là thay đổi cấu hình lưu log; script không tự thực hiện.
GUIDE
    fi
    cat <<'GUIDE'

CÁCH ĐỌC KẾT QUẢ TREO MÁY:
- "GPU HANG / GPU reset": nghi driver hoặc GPU; xem báo cáo GPU.
- "I/O error / NVMe timeout / ATA error": nghi đường truyền hoặc ổ lưu trữ; sao lưu trước.
- "oom-killer / Killed process": hệ thống thiếu RAM hoặc tiến trình dùng quá nhiều bộ nhớ.
- "thermal / critical temperature": kiểm tra tản nhiệt, quạt và bụi.
- "soft lockup / hard lockup / Kernel panic": kernel/driver/phần cứng có thể làm hệ thống ngừng phản hồi; cần đối chiếu log xung quanh thời điểm lỗi.
Không thấy log không đồng nghĩa không có lỗi: khi giữ nút nguồn để tắt máy, dữ liệu cuối có thể chưa kịp ghi xuống ổ.
GUIDE
}

make_summary() {
    section "7. KẾT LUẬN SƠ BỘ VÀ HƯỚNG XỬ LÝ"
    local findings=0
    {
        echo "$APP - Phiên bản $VERSION"
        echo "Thời gian: $(date -Is)"
        echo "Máy: $(hostname)"
        . /etc/os-release 2>/dev/null || true
        echo "Hệ điều hành: ${PRETTY_NAME:-Không xác định}"
        echo
        echo "CÁC DẤU HIỆU TỰ ĐỘNG TÌM THẤY:"
        for f in "$REPORT_DIR"/0*.txt; do
            [[ -f "$f" ]] || continue
            if grep -Eiq 'I/O error|medium error|uncorrect|nvme.*(reset|timeout|error)|ata[0-9].*error|GPU HANG|GPU reset|ring .*timeout|soft lockup|hard lockup|kernel panic|MCE|machine check|EXT4-fs error|BTRFS.*error|oom-killer|out of memory|critical temperature|thermal shutdown|NVRM:.*Xid' "$f"; then
                echo "- Có dấu hiệu cần xem trong: $(basename "$f")"
                grep -Ein 'I/O error|medium error|uncorrect|nvme.*(reset|timeout|error)|ata[0-9].*error|GPU HANG|GPU reset|ring .*timeout|soft lockup|hard lockup|kernel panic|MCE|machine check|EXT4-fs error|BTRFS.*error|oom-killer|out of memory|critical temperature|thermal shutdown|NVRM:.*Xid' "$f" | head -n 8 || true
                findings=$((findings+1))
            fi
        done
        echo
        if ((findings == 0)); then
            echo "Chưa tìm thấy mẫu lỗi phổ biến trong các log đã thu thập."
            echo "Đây không phải chứng nhận phần cứng hoàn toàn tốt."
        else
            echo "Có dấu hiệu bất thường trong $findings nhóm báo cáo. Xem các tệp chi tiết và hướng xử lý trong từng mục."
        fi
        echo
        echo "THỨ TỰ ƯU TIÊN KHUYẾN NGHỊ:"
        echo "1. Nếu có lỗi ổ đĩa/I/O: sao lưu dữ liệu trước."
        echo "2. Nếu có lỗi nhiệt: kiểm tra quạt, bụi và tản nhiệt."
        echo "3. Nếu có OOM: tìm ứng dụng chiếm RAM và kiểm tra Swap."
        echo "4. Nếu có GPU reset: kiểm tra driver và Kernel."
        echo "5. Nếu có MCE/lockup lặp lại: kiểm tra RAM, nguồn, CPU, bo mạch chủ và firmware."
        echo
        echo "LƯU Ý AN TOÀN:"
        echo "- Đây là chẩn đoán dựa trên dấu hiệu, không kết luận chắc chắn linh kiện hỏng."
        echo "- Sao lưu trước khi sửa filesystem, cập nhật firmware hoặc thay đổi phân vùng."
        echo "- Script không tự sửa chữa, không chạy bài test ghi phá hủy và không thay đổi cấu hình."
        echo
        echo "Thư mục báo cáo: $REPORT_DIR"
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
    echo
    ok "Đã hoàn tất. Báo cáo tổng hợp: $SUMMARY"
}

menu() {
    while true; do
        echo
        echo -e "${CYAN}============================================================${RESET}"
        echo -e "${CYAN} ${APP} v${VERSION}${RESET}"
        echo -e "${CYAN}============================================================${RESET}"
        echo "1. Kiểm tra toàn bộ máy và đưa hướng xử lý"
        echo "2. Kiểm tra ổ cứng HDD / SSD / NVMe"
        echo "3. Kiểm tra RAM và bộ nhớ"
        echo "4. Kiểm tra CPU và nhiệt độ"
        echo "5. Kiểm tra GPU và driver"
        echo "6. Phân tích máy treo / log lần khởi động trước"
        echo "7. Mở thư mục báo cáo"
        echo "0. Thoát"
        read -r -p "Nhập lựa chọn: " choice
        case "$choice" in
            1) run_all ;;
            2) disk_check ;;
            3) memory_check ;;
            4) cpu_temperature_check ;;
            5) gpu_check ;;
            6) crash_analysis ;;
            7) if have xdg-open; then xdg-open "$REPORT_ROOT" >/dev/null 2>&1 || true; else echo "$REPORT_ROOT"; fi ;;
            0) break ;;
            *) warn "Lựa chọn không hợp lệ." ;;
        esac
        echo
        read -r -p "Nhấn Enter để quay lại menu..." _
    done
}

echo "$APP v$VERSION"
echo "Báo cáo phiên này: $REPORT_DIR"
echo "Chế độ kiểm tra chỉ đọc; không tự sửa lỗi hoặc xóa dữ liệu."
install_tools
menu

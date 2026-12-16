#!/usr/bin/env bash
# LONG PRO HARDWARE DIAGNOSTIC v1.1 - Vietnamese diagnosis and remediation guide
# Read-only diagnostics. Does not repair disks, alter partitions, or run stress tests.
set -Eeuo pipefail
IFS=$'\n\t'
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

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
        echo "=== DANH SÁCH Ổ ĐĨA ==="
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
        echo "=== LỖI Ổ ĐĨA GHI NHẬN TRONG NHẬT KÝ KERNEL HIỆN TẠI ==="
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
        echo "=== TÌNH TRẠNG BỘ NHỚ RAM ==="; free -h
        echo
        echo "=== BỘ NHỚ HOÁN ĐỔI SWAP ==="; swapon --show 2>&1 || true
        echo
        echo "=== DẤU HIỆU THIẾU RAM / LỖI BỘ NHỚ PHẦN CỨNG ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'out of memory|oom-killer|killed process|memory failure|EDAC|MCE|hardware error' | tail -n 160 || true
        echo
        echo "=== THÔNG TIN KHE RAM DO BIOS CUNG CẤP ==="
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
        echo "=== MỨC TẢI HỆ THỐNG ==="; uptime
        echo
        echo "=== SỐ ĐO CẢM BIẾN NHIỆT ĐỘ ==="
        if have sensors; then sensors 2>&1 || true; else echo "Thiếu lm-sensors."; fi
        echo
        echo "=== NHẬT KÝ NHIỆT ĐỘ / CPU BỊ KẸT / KIỂM TRA LỖI PHẦN CỨNG ==="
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
        echo "=== CARD ĐỒ HỌA VÀ TRÌNH ĐIỀU KHIỂN ĐANG SỬ DỤNG ==="; lspci -nnk 2>&1 | grep -A5 -Ei 'VGA|3D|Display' || true
        echo
        echo "=== NHẬT KÝ LỖI CARD ĐỒ HỌA ==="
        journalctl -k -b --no-pager 2>/dev/null | grep -Ei 'amdgpu|i915|xe .*gpu|NVRM|nvidia|nouveau|GPU HANG|ring .*timeout|GPU reset|drm.*(error|fail|timeout)' | tail -n 220 || true
        echo
        echo "=== THÔNG TIN NVIDIA (NẾU CÓ) ==="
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
        echo "=== DANH SÁCH CÁC LẦN KHỞI ĐỘNG ĐÃ LƯU ==="
        journalctl --list-boots --no-pager 2>&1 || true
        echo
        echo "=== CẢNH BÁO VÀ LỖI TRONG LẦN KHỞI ĐỘNG TRƯỚC ==="
        journalctl -b -1 -p warning..alert --no-pager -o short-iso 2>&1 | tail -n 500 || true
        echo
        echo "=== DẤU HIỆU CÓ THỂ LIÊN QUAN ĐẾN TREO MÁY Ở LẦN KHỞI ĐỘNG TRƯỚC ==="
        journalctl -b -1 --no-pager -o short-iso 2>/dev/null | grep -Ei 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|thermal|oom-killer|killed process|EXT4-fs error|BTRFS.*error|Call Trace' | tail -n 320 || true
        echo
        echo "=== DẤU HIỆU CÓ THỂ LIÊN QUAN ĐẾN TREO MÁY Ở LẦN KHỞI ĐỘNG HIỆN TẠI ==="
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


vietnamese_report() {
    section "8. TẠO BÁO CÁO PHÂN TÍCH TIẾNG VIỆT"
    local out="${REPORT_DIR}/BAO-CAO-PHAN-TICH-TIENG-VIET.txt"
    local disk="${REPORT_DIR}/02-suc-khoe-o-dia.txt"
    local mem="${REPORT_DIR}/03-ram-va-bo-nho.txt"
    local cpu="${REPORT_DIR}/04-cpu-nhiet-do.txt"
    local gpu="${REPORT_DIR}/05-gpu-va-driver.txt"
    local crash="${REPORT_DIR}/06-phan-tich-treo-may.txt"

    {
        echo "============================================================"
        echo "       BÁO CÁO CHẨN ĐOÁN MÁY TÍNH - LONG PRO"
        echo "============================================================"
        echo "Thời gian kiểm tra : $(date '+%d/%m/%Y %H:%M:%S')"
        echo "Tên máy            : $(hostname)"
        . /etc/os-release 2>/dev/null || true
        echo "Hệ điều hành       : ${PRETTY_NAME:-Không xác định}"
        echo "Phiên bản Kernel   : $(uname -r)"
        echo
        echo "MỤC ĐÍCH"
        echo "Báo cáo này diễn giải các dấu hiệu kỹ thuật sang tiếng Việt,"
        echo "nêu ảnh hưởng có thể có và hướng xử lý đề xuất."
        echo "Đây là nhận định dựa trên log, không phải kết luận chắc chắn."
        echo
        echo "------------------------------------------------------------"
        echo "1. Ổ CỨNG HDD / SSD / NVMe"
        echo "------------------------------------------------------------"
        if [[ -f "$disk" ]] && grep -Eiq 'SMART overall-health.*FAILED|Critical Warning:.*0x[1-9a-f]|Media and Data Integrity Errors:[[:space:]]*[1-9]|Current_Pending_Sector.*[1-9]|Offline_Uncorrectable.*[1-9]|Reallocated_Sector_Ct.*[1-9]|I/O error|medium error|uncorrectable|nvme.*(reset|timeout)' "$disk"; then
            echo "KẾT QUẢ: CÓ DẤU HIỆU BẤT THƯỜNG - ƯU TIÊN KIỂM TRA."
            echo "Giải thích: Hệ thống ghi nhận dấu hiệu lỗi đọc/ghi, lỗi dữ liệu,"
            echo "cảnh báo SMART hoặc thiết bị lưu trữ bị mất phản hồi."
            echo "Ảnh hưởng có thể có: máy chậm, ứng dụng đứng, treo khi mở tệp,"
            echo "lỗi khởi động hoặc nguy cơ mất dữ liệu."
            echo "HƯỚNG XỬ LÝ:"
            echo "  1) Sao lưu dữ liệu quan trọng ngay sang ổ khác."
            echo "  2) Kiểm tra lại SMART và ghi nhận chỉ số nào đang tăng."
            echo "  3) Với ổ SATA: kiểm tra cáp dữ liệu và dây nguồn khi đã tắt máy."
            echo "  4) Với NVMe: kiểm tra nhiệt độ, khe cắm và firmware từ nhà sản xuất."
            echo "  5) Nếu lỗi tiếp tục tăng hoặc SMART báo FAILED, cân nhắc thay ổ."
        else
            echo "KẾT QUẢ: CHƯA THẤY DẤU HIỆU LỖI Ổ ĐĨA PHỔ BIẾN TRONG LOG."
            echo "Lưu ý: không có cảnh báo không đồng nghĩa ổ đĩa chắc chắn tốt."
        fi
        echo
        echo "------------------------------------------------------------"
        echo "2. RAM VÀ BỘ NHỚ"
        echo "------------------------------------------------------------"
        if [[ -f "$mem" ]] && grep -Eiq 'out of memory|oom-killer|killed process' "$mem"; then
            echo "KẾT QUẢ: PHÁT HIỆN DẤU HIỆU THIẾU BỘ NHỚ."
            echo "Giải thích: Linux đã phải kết thúc một tiến trình vì hệ thống"
            echo "không còn đủ bộ nhớ khả dụng tại thời điểm đó."
            echo "Ảnh hưởng có thể có: ứng dụng tự đóng, máy phản hồi chậm,"
            echo "có thể đứng khi nhiều ứng dụng cùng dùng RAM."
            echo "HƯỚNG XỬ LÝ:"
            echo "  1) Chạy 'free -h' để xem RAM và Swap."
            echo "  2) Mở System Monitor, xác định ứng dụng dùng RAM bất thường."
            echo "  3) Lưu công việc rồi đóng ứng dụng không cần thiết."
            echo "  4) Kiểm tra ứng dụng có rò rỉ bộ nhớ và cân nhắc nâng RAM."
        elif [[ -f "$mem" ]] && grep -Eiq 'EDAC|memory failure|MCE|hardware error' "$mem"; then
            echo "KẾT QUẢ: CÓ LOG LIÊN QUAN LỖI BỘ NHỚ / PHẦN CỨNG."
            echo "HƯỚNG XỬ LÝ:"
            echo "  1) Sao lưu dữ liệu quan trọng."
            echo "  2) Chạy MemTest86/Memtest86+ từ USB hoặc menu khởi động."
            echo "  3) Nếu có lỗi, thử từng thanh RAM và từng khe cắm."
            echo "  4) Kiểm tra tương thích RAM và thiết lập BIOS/UEFI."
        else
            echo "KẾT QUẢ: CHƯA THẤY DẤU HIỆU OOM HOẶC LỖI RAM TRONG LOG."
            echo "Muốn kiểm tra RAM chuyên sâu, cần chạy MemTest86/Memtest86+."
        fi
        echo
        echo "------------------------------------------------------------"
        echo "3. CPU VÀ NHIỆT ĐỘ"
        echo "------------------------------------------------------------"
        if [[ -f "$cpu" ]] && grep -Eiq 'critical temperature|thermal shutdown|hard lockup|soft lockup|machine check|mce:' "$cpu"; then
            echo "KẾT QUẢ: CÓ DẤU HIỆU LIÊN QUAN NHIỆT ĐỘ, CPU HOẶC KERNEL BỊ KHÓA."
            echo "Giải thích: CPU quá nhiệt, lỗi phần cứng hoặc kernel không xử lý"
            echo "được tác vụ trong thời gian dài có thể làm máy ngừng phản hồi."
            echo "HƯỚNG XỬ LÝ:"
            echo "  1) Kiểm tra quạt CPU và luồng gió trong thùng máy."
            echo "  2) Vệ sinh bụi khi đã tắt máy và ngắt nguồn."
            echo "  3) Theo dõi nhiệt độ bằng 'sensors'."
            echo "  4) Nếu nhiệt độ cao bất thường, kiểm tra tản nhiệt và keo tản nhiệt."
            echo "  5) Nếu Machine Check lặp lại, kiểm tra RAM, CPU, nguồn và bo mạch."
        else
            echo "KẾT QUẢ: CHƯA THẤY MẪU LỖI CPU/NHIỆT ĐỘ PHỔ BIẾN TRONG LOG."
        fi
        echo
        echo "------------------------------------------------------------"
        echo "4. GPU VÀ DRIVER ĐỒ HỌA"
        echo "------------------------------------------------------------"
        if [[ -f "$gpu" ]] && grep -Eiq 'GPU HANG|GPU reset|ring .*timeout|NVRM:.*Xid|amdgpu.*(timeout|reset|failed)|i915.*(hang|reset|error)' "$gpu"; then
            echo "KẾT QUẢ: CÓ DẤU HIỆU GPU HOẶC DRIVER ĐỒ HỌA BỊ TREO/ĐẶT LẠI."
            echo "Ảnh hưởng có thể có: màn hình đen, giao diện đứng, ứng dụng đồ họa"
            echo "bị treo hoặc toàn bộ máy mất phản hồi."
            echo "HƯỚNG XỬ LÝ:"
            echo "  1) Ghi nhận model GPU, driver và phiên bản Kernel."
            echo "  2) Cập nhật driver từ công cụ chính thức của Ubuntu/Linux Mint."
            echo "  3) Nếu lỗi xuất hiện sau cập nhật, thử Kernel trước đó trong GRUB."
            echo "  4) Kiểm tra nhiệt độ GPU và nguồn cấp nếu lỗi vẫn tái diễn."
        else
            echo "KẾT QUẢ: CHƯA THẤY MẪU LỖI GPU PHỔ BIẾN TRONG LOG."
        fi
        echo
        echo "------------------------------------------------------------"
        echo "5. NGUYÊN NHÂN MÁY TREO / LỊCH SỬ KHỞI ĐỘNG"
        echo "------------------------------------------------------------"
        if [[ -f "$crash" ]] && grep -Eiq 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme.*(reset|timeout|error)|ata[0-9].*error|MCE|machine check|oom-killer|killed process|EXT4-fs error|BTRFS.*error' "$crash"; then
            echo "KẾT QUẢ: TÌM THẤY DẤU HIỆU CẦN ĐỐI CHIẾU VỚI THỜI ĐIỂM TREO."
            echo "Diễn giải từ khóa:"
            grep -Eio 'kernel panic|Oops:|BUG:|soft lockup|hard lockup|watchdog|GPU HANG|GPU reset|ring .*timeout|I/O error|nvme[^[:cntrl:]]*(reset|timeout|error)|ata[0-9][^[:cntrl:]]*error|MCE|machine check|oom-killer|killed process|EXT4-fs error|BTRFS[^[:cntrl:]]*error' "$crash" | sort -fu | while IFS= read -r term; do
                case "${term,,}" in
                    *"gpu hang"*|*"gpu reset"*|*"ring "*timeout*) echo "  - $term: GPU/driver có thể đã ngừng phản hồi hoặc bị reset." ;;
                    *"i/o error"*|*"nvme"*|*"ata"*) echo "  - $term: có thể có lỗi truy cập ổ đĩa hoặc kết nối lưu trữ." ;;
                    *"oom-killer"*|*"killed process"*) echo "  - $term: hệ thống có thể đã thiếu RAM và phải kết thúc tiến trình." ;;
                    *"soft lockup"*|*"hard lockup"*|*"kernel panic"*|*"oops:"*|*"bug:"*|*"watchdog"*) echo "  - $term: kernel/driver/CPU có thể bị kẹt; cần xem log xung quanh thời điểm lỗi." ;;
                    *"mce"*|*"machine check"*) echo "  - $term: CPU báo lỗi kiểm tra phần cứng; cần kiểm tra nhiều linh kiện liên quan." ;;
                    *"ext4-fs error"*|*"btrfs"*) echo "  - $term: hệ thống tệp có thể gặp lỗi; sao lưu trước khi sửa chữa." ;;
                    *) echo "  - $term: dấu hiệu kỹ thuật cần kỹ thuật viên kiểm tra thêm." ;;
                esac
            done
            echo "HƯỚNG XỬ LÝ CHUNG: xem ngày giờ trong log, đối chiếu lúc máy bị treo,"
            echo "sau đó ưu tiên kiểm tra nhóm ổ đĩa, GPU, nhiệt độ hoặc RAM tương ứng."
        else
            echo "KẾT QUẢ: KHÔNG TÌM THẤY TỪ KHÓA LỖI TREO MÁY PHỔ BIẾN."
            echo "Điều này không loại trừ treo cứng, lỗi nguồn, lỗi phần cứng chập chờn"
            echo "hoặc trường hợp máy bị tắt cưỡng bức trước khi log được ghi."
        fi
        echo
        echo "------------------------------------------------------------"
        echo "6. GIẢI THÍCH CÁC MỨC ĐỘ"
        echo "------------------------------------------------------------"
        echo "NGUY HIỂM : sao lưu dữ liệu và ngừng các thao tác có nguy cơ làm nặng lỗi."
        echo "CẢNH BÁO  : cần kiểm tra thêm, theo dõi và xử lý theo hướng dẫn."
        echo "BÌNH THƯỜNG: chưa thấy dấu hiệu trong dữ liệu hiện có; không phải bảo đảm tuyệt đối."
        echo
        echo "------------------------------------------------------------"
        echo "7. GIỚI HẠN CỦA BÁO CÁO"
        echo "------------------------------------------------------------"
        echo "- Log lần khởi động trước có thể không tồn tại nếu journal không lưu bền vững."
        echo "- Treo cứng rồi giữ nút nguồn có thể làm mất những dòng log cuối."
        echo "- SMART và log hệ điều hành không thay thế kiểm tra phần cứng trực tiếp."
        echo "- Không chạy sửa filesystem, firmware hoặc phân vùng khi chưa sao lưu."
        echo
        echo "Thư mục chứa dữ liệu kỹ thuật gốc: $REPORT_DIR"
        echo "============================================================"
        echo "KẾT THÚC BÁO CÁO TIẾNG VIỆT"
        echo "============================================================"
    } | tee "$out"
    echo
    ok "Đã tạo báo cáo diễn giải tiếng Việt: $out"
}


add_vietnamese_explanations_to_txt() {
    local f name explanation tmp
    for f in "${REPORT_DIR}"/*.txt; do
        [[ -f "$f" ]] || continue
        [[ "$f" == "$LOG" ]] && continue
        name="$(basename "$f")"
        case "$name" in
            01-thong-tin-may.txt)
                explanation="TÀI LIỆU NÀY GHI NHẬN CẤU HÌNH MÁY. Dùng để xác định hệ điều hành, phiên bản nhân Linux, CPU, RAM, GPU, ổ đĩa và dung lượng còn trống. Các dòng thông số do hệ điều hành cung cấp được giữ nguyên để tránh dịch sai tên linh kiện và giá trị kỹ thuật." ;;
            02-suc-khoe-o-dia.txt)
                explanation="TÀI LIỆU KIỂM TRA Ổ ĐĨA. SMART PASSED nghĩa là phép tự đánh giá tổng thể chưa báo hỏng; không bảo đảm ổ đĩa chắc chắn tốt. Reallocated Sector là sector đã được thay thế; Current Pending Sector là sector đang chờ xử lý; Media and Data Integrity Errors là lỗi dữ liệu/phương tiện NVMe; I/O Error là lỗi đọc/ghi. Nếu xuất hiện lỗi đọc/ghi hoặc SMART FAILED, hãy sao lưu dữ liệu trước." ;;
            03-ram-va-bo-nho.txt)
                explanation="TÀI LIỆU KIỂM TRA RAM. OOM/Killed process nghĩa là Linux đã kết thúc tiến trình do thiếu bộ nhớ. EDAC/MCE/Memory failure có thể liên quan lỗi bộ nhớ hoặc phần cứng và cần kiểm tra thêm. Muốn kiểm tra RAM chuyên sâu, hãy chạy MemTest86/Memtest86+ từ USB." ;;
            04-cpu-nhiet-do.txt)
                explanation="TÀI LIỆU KIỂM TRA CPU VÀ NHIỆT ĐỘ. Critical temperature/Thermal shutdown là dấu hiệu quá nhiệt nghiêm trọng; Soft lockup/Hard lockup là nhân Linux hoặc CPU không xử lý tác vụ đúng hạn; Machine Check/MCE là báo cáo lỗi phần cứng từ CPU. Kiểm tra quạt, bụi, tản nhiệt và đối chiếu log trước khi kết luận." ;;
            05-gpu-va-driver.txt)
                explanation="TÀI LIỆU KIỂM TRA CARD ĐỒ HỌA. GPU HANG/GPU reset/ring timeout cho thấy GPU hoặc trình điều khiển có thể đã ngừng phản hồi và bị đặt lại. NVRM Xid là mã lỗi từ trình điều khiển NVIDIA. Đối chiếu thời điểm lỗi, phiên bản Kernel và driver; không tự ý cài driver từ nguồn không rõ." ;;
            06-phan-tich-treo-may.txt)
                explanation="TÀI LIỆU PHÂN TÍCH TREO MÁY. Boot -1 là lần khởi động trước; Kernel panic/Oops là lỗi nghiêm trọng của nhân Linux; I/O error là lỗi truy cập dữ liệu; GPU reset là GPU/driver bị đặt lại; OOM là thiếu bộ nhớ. Nếu máy bị tắt cưỡng bức, những dòng log cuối có thể chưa kịp lưu. Các dòng log nguyên bản được giữ lại để kỹ thuật viên tra cứu chính xác." ;;
            BAO-CAO-TONG-HOP.txt)
                explanation="BÁO CÁO TỔNG HỢP BẰNG TIẾNG VIỆT. Các dấu hiệu được tìm theo từ khóa trong nhật ký; đây là cảnh báo cần kiểm tra, không phải kết luận chắc chắn linh kiện hỏng. Hãy đọc báo cáo phân tích tiếng Việt và tệp kỹ thuật tương ứng." ;;
            BAO-CAO-PHAN-TICH-TIENG-VIET.txt)
                explanation="ĐÂY LÀ BÁO CÁO DIỄN GIẢI BẰNG TIẾNG VIỆT, GỒM DẤU HIỆU, ẢNH HƯỞNG CÓ THỂ CÓ VÀ HƯỚNG XỬ LÝ. Các tên lỗi chuẩn như SMART, NVMe, OOM, GPU HANG và Kernel panic được giữ nguyên để tra cứu tài liệu kỹ thuật." ;;
            nhat-ky-chay.txt)
                explanation="NHẬT KÝ CHẠY CHƯƠNG TRÌNH. Chứa thời gian, tiến trình kiểm tra và thông báo từ các công cụ hệ thống. Một số kết quả nguyên bản bằng tiếng Anh được giữ lại để không làm thay đổi dữ liệu kỹ thuật." ;;
            *) explanation="TỆP DỮ LIỆU CHẨN ĐOÁN. Nội dung có thể bao gồm thông số và thông báo gốc từ Kernel hoặc công cụ hệ thống; các thuật ngữ chuẩn được giữ nguyên nhằm bảo đảm khả năng đối chiếu." ;;
        esac
        tmp="${f}.tmp"
        {
            echo "============================================================"
            echo "GIẢI THÍCH NỘI DUNG BẰNG TIẾNG VIỆT"
            echo "============================================================"
            echo "$explanation"
            echo
            echo "PHẦN DỮ LIỆU KỸ THUẬT GỐC BẮT ĐẦU BÊN DƯỚI"
            echo "------------------------------------------------------------"
            cat "$f"
        } > "$tmp"
        mv "$tmp" "$f"
    done
}


generate_xml_html_reports() {
    section "9. XUẤT BÁO CÁO XML VÀ HTML"
    if ! command -v python3 >/dev/null 2>&1; then
        warn "Không tìm thấy Python 3; bỏ qua xuất XML/HTML. Cài python3 rồi chạy lại."
        return
    fi
    if [[ ! -f "${SCRIPT_DIR}/report-generator.py" ]]; then
        warn "Thiếu report-generator.py. Hãy tải đủ các tệp trong repository."
        return
    fi
    python3 "${SCRIPT_DIR}/report-generator.py" "$REPORT_DIR"
    ok "Đã tạo FULL-REPORT.xml và FULL-REPORT.html."
}

run_all() {
    system_info
    disk_check
    memory_check
    cpu_temperature_check
    gpu_check
    crash_analysis
    make_summary
    vietnamese_report
    add_vietnamese_explanations_to_txt
    generate_xml_html_reports
    echo
    ok "Đã hoàn tất. Báo cáo tổng hợp: $SUMMARY"
}

menu() {
    while true; do
        echo
        echo -e "${CYAN}============================================================${RESET}"
        echo -e "${CYAN} ${APP} v${VERSION}${RESET}"
        echo -e "${CYAN}============================================================${RESET}"
        echo "1. Kiểm tra toàn bộ máy + báo cáo phân tích tiếng Việt"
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

cat << 'EOF' > ~/check-hang.sh
#!/bin/bash

# Màu sắc hiển thị
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

if [ "$EUID" -ne 0 ]; then
  echo -e "${YELLOW}[!] Đang chạy lại với quyền sudo để đọc S.M.A.R.T và log hệ thống...${NC}"
  exec sudo bash "$0" "$@"
fi

ISSUES=()
ADVICE=()

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}   CÔNG CỤ CHẨN ĐOÁN Ổ CỨNG & NGUYÊN NHÂN TREO MÁY (LINUX MINT)   ${NC}"
echo -e "${CYAN}================================================================${NC}"
echo -e "Máy: $(hostname) | Thời gian: $(date '+%d/%m/%Y %H:%M:%S')"
echo -e "Kernel: $(uname -r) | CPU: $(lscpu | awk -F: '/Model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}')"
echo ""

# 1. KIỂM TRA Ổ CỨNG & S.M.A.R.T
echo -e "${CYAN}[1/4] KIỂM TRA SỨC KHỎE Ổ CỨNG (S.M.A.R.T)${NC}"
if ! command -v smartctl &> /dev/null; then
    echo -e "${YELLOW} -> Chưa có smartmontools, đang tự động cài đặt...${NC}"
    apt-get update -qq && apt-get install -y -qq smartmontools
fi

DISKS=$(lsblk -d -n -o NAME,TYPE | awk '$2=="disk" && $1 !~ /^zram/ {print $1}')
for d in $DISKS; do
    DEV="/dev/$d"
    MODEL=$(lsblk -d -n -o MODEL "$DEV" | xargs)
    SIZE=$(lsblk -d -n -o SIZE "$DEV" | xargs)
    HEALTH=$(smartctl -H "$DEV" 2>/dev/null | grep -iE "overall-health|SMART Health Status" | awk -F: '{print $2}' | xargs)
    [ -z "$HEALTH" ] && HEALTH="Không đọc được SMART"

    echo -e " • Ổ ${YELLOW}$DEV${NC} ($MODEL - $SIZE): Trạng thái = ${GREEN}$HEALTH${NC}"

    if [[ "$HEALTH" != *"PASSED"* && "$HEALTH" != *"OK"* && "$HEALTH" != "Không đọc được SMART" ]]; then
        ISSUES+=("Ổ cứng $DEV ($MODEL) báo trạng thái SMART: $HEALTH.")
        ADVICE+=("Sao lưu dữ liệu trên $DEV ngay lập tức và thay ổ cứng mới.")
    fi

    if [[ "$d" == nvme* ]]; then
        ERR_CNT=$(smartctl -A "$DEV" 2>/dev/null | awk -F: '/Media and Data Integrity Errors/ {gsub(/ /,"",$2); print $2}')
        SPARE=$(smartctl -A "$DEV" 2>/dev/null | awk -F: '/Available Spare:/ {gsub(/[ %]/,"",$2); print $2}')
        USED=$(smartctl -A "$DEV" 2>/dev/null | awk -F: '/Percentage Used:/ {gsub(/[ %]/,"",$2); print $2}')
        echo "   -> Lỗi bad block (Media Errors): ${ERR_CNT:-0} | Dự phòng: ${SPARE:-N/A}% | Đã hao mòn: ${USED:-0}%"
        if [ "${ERR_CNT:-0}" -gt 0 ]; then
            ISSUES+=("Ổ NVMe $DEV phát sinh $ERR_CNT lỗi Media and Data Integrity Errors (bad block).")
            ADVICE+=("Theo dõi chỉ số Media Errors trên $DEV; nếu tiếp tục tăng cần thay ổ NVMe.")
        fi
    else
        REALLOC=$(smartctl -A "$DEV" 2>/dev/null | awk '/Reallocated_Sector_Ct/ {print $10}')
        PENDING=$(smartctl -A "$DEV" 2>/dev/null | awk '/Current_Pending_Sector/ {print $10}')
        UNCORR=$(smartctl -A "$DEV" 2>/dev/null | awk '/Offline_Uncorrectable/ {print $10}')
        echo "   -> Reallocated: ${REALLOC:-0} | Pending: ${PENDING:-0} | Uncorrectable: ${UNCORR:-0}"
        TOTAL_BAD=$(( ${REALLOC:-0} + ${PENDING:-0} + ${UNCORR:-0} ))
        if [ "$TOTAL_BAD" -gt 0 ]; then
            ISSUES+=("Ổ $DEV có $TOTAL_BAD bad sector vật lý (Reallocated=${REALLOC:-0}, Pending=${PENDING:-0}, Uncorrectable=${UNCORR:-0}).")
            ADVICE+=("Ổ $DEV đang có bad sector. Cần sao lưu dữ liệu và thay ổ cứng mới để tránh treo máy khi đọc trúng vùng lỗi.")
        fi
    fi
done
echo ""

# 2. KIỂM TRA RAM & SWAP
echo -e "${CYAN}[2/4] KIỂM TRA BỘ NHỚ RAM & SWAP${NC}"
RAM_TOTAL=$(free -m | awk '/^Mem:/ {print $2}')
RAM_AVAIL=$(free -m | awk '/^Mem:/ {print $7}')
SWAP_TOTAL=$(free -m | awk '/^Swap:/ {print $2}')
SWAP_USED=$(free -m | awk '/^Swap:/ {print $3}')
echo " • RAM: Tổng ${RAM_TOTAL} MB | Khả dụng: ${RAM_AVAIL} MB"
echo " • Swap: Tổng ${SWAP_TOTAL} MB | Đang dùng: ${SWAP_USED} MB"

if [ "$SWAP_TOTAL" -lt 4096 ]; then
    ISSUES+=("Dung lượng Swap hiện tại quá thấp (${SWAP_TOTAL} MB), dễ gây đứng cứng máy khi mở nhiều tab/ứng dụng.")
    ADVICE+=("Tăng /swapfile lên 4GB - 8GB và cài đặt 'earlyoom' để tự giải phóng RAM trước khi treo máy.")
fi
if ! systemctl is-active --quiet earlyoom; then
    ADVICE+=("Nên cài 'sudo apt install earlyoom -y' để ngăn chặn tình trạng tràn RAM làm treo cứng chuột/bàn phím.")
fi
echo ""

# 3. KIỂM TRA NHIỆT ĐỘ
echo -e "${CYAN}[3/4] KIỂM TRA NHIỆT ĐỘ HỆ THỐNG${NC}"
MAX_TEMP=0
for z in /sys/class/thermal/thermal_zone*/temp; do
    if [ -r "$z" ]; then
        T=$(( $(cat "$z") / 1000 ))
        [ "$T" -gt "$MAX_TEMP" ] && MAX_TEMP=$T
    fi
done
if [ "$MAX_TEMP" -gt 0 ]; then
    echo " • Nhiệt độ cao nhất đo được: ${MAX_TEMP}°C"
    if [ "$MAX_TEMP" -ge 85 ]; then
        ISSUES+=("Nhiệt độ hệ thống đang rất cao (${MAX_TEMP}°C), dễ gây sập nguồn hoặc treo CPU.")
        ADVICE+=("Vệ sinh tản nhiệt, kiểm tra quạt CPU và tra lại keo tản nhiệt.")
    fi
else
    echo " • Không đọc được cảm biến nhiệt độ qua thermal_zone."
fi
echo ""

# 4. PHÂN TÍCH LOG LẦN KHỞI ĐỘNG TRƯỚC (-b -1)
echo -e "${CYAN}[4/4] PHÂN TÍCH NHẬT KÝ LẦN TREO / KHỞI ĐỘNG TRƯỚC ĐÓ${NC}"
PREV_LOG=$(journalctl -b -1 --no-pager 2>/dev/null)

if [ -z "$PREV_LOG" ]; then
    echo -e "${YELLOW} • Không có log của lần khởi động trước (do tắt nguồn nóng chưa kịp ghi hoặc mới bật lưu log).${NC}"
    ISSUES+=("Lần tắt máy trước diễn ra đột ngột (tắt nóng/mất điện) nên hệ thống không kịp ghi nhật ký cuối.")
else
    # Kiểm tra tắt máy sạch hay tắt nóng
    if ! echo "$PREV_LOG" | grep -qE "Reached target Shutdown|Reached target Reboot|systemd-shutdown"; then
        ISSUES+=("Lần hoạt động trước kết thúc bất thường (tắt nóng bằng nút nguồn hoặc sập nguồn đột ngột do treo cứng).")
    fi

    # Kiểm tra tràn RAM (OOM)
    if echo "$PREV_LOG" | grep -qiE "Out of memory|oom-kill|invoked oom-killer"; then
        KILLED=$(echo "$PREV_LOG" | grep -i "Killed process" | tail -n 1 | sed 's/.*Killed process/Killed process/')
        ISSUES+=("Hệ thống bị tràn RAM (OOM Killer kích hoạt: ${KILLED:-không rõ tiến trình}).")
        ADVICE+=("Tăng Swap lên 8GB, cài earlyoom và giới hạn số tab trình duyệt mở cùng lúc.")
    fi

    # Kiểm tra lỗi Ổ cứng / Filesystem / NVMe
    if echo "$PREV_LOG" | grep -qiE "EXT4-fs error|Buffer I/O error|nvme.*timeout|I/O error, dev"; then
        ISSUES+=("Phát hiện lỗi đọc/ghi ổ cứng hoặc lỗi hệ thống tệp (EXT4/NVMe I/O timeout) trước khi treo.")
        if lsblk -d -n -o NAME | grep -q "^nvme"; then
            ADVICE+=("Thêm tham số 'nvme_core.default_ps_max_latency_us=0' vào GRUB để tắt chế độ ngủ sâu gây treo SSD NVMe.")
        fi
        ADVICE+=("Chạy 'sudo touch /forcefsck && sudo reboot' để quét và sửa lỗi phân vùng.")
    fi

    # Kiểm tra treo GPU / Đồ họa
    if echo "$PREV_LOG" | grep -qiE "GPU HANG|amdgpu.*ring.*timeout|i915.*GPU HANG|nouveau.*failed"; then
        ISSUES+=("Driver card đồ họa (GPU) bị treo cứng khi xử lý hình ảnh.")
        ADVICE+=("Tắt tăng tốc phần cứng (Hardware Acceleration) trên Chrome/Zalo và thử nâng cấp hoặc hạ phiên bản Kernel ổn định.")
    fi

    # Kiểm tra lỗi phần cứng CPU / MCE
    if echo "$PREV_LOG" | grep -qiE "Machine Check Exception|mce: \[Hardware Error\]"; then
        ISSUES+=("Phát hiện lỗi phần cứng CPU/RAM nghiêm trọng (Machine Check Exception).")
        ADVICE+=("Vệ sinh chân RAM, kiểm tra nguồn máy tính (PSU) và chạy MemTest86 kiểm tra thanh RAM.")
    fi

    # Kiểm tra tiến trình crash (như wpscloudsvr, cinnamon...)
    CRASHES=$(echo "$PREV_LOG" | grep -oE "Process [0-9]+ \([^)]+\) dumped core" | awk -F'[()]' '{print $2}' | sort | uniq -c | sort -nr)
    if [ -n "$CRASHES" ]; then
        while read -r count proc; do
            ISSUES+=("Tiến trình '$proc' bị crash (dumped core) $count lần ở phiên trước.")
            if [ "$proc" == "wpscloudsvr" ]; then
                ADVICE+=("Chặn tiến trình rác của WPS Office: 'sudo chmod 000 /opt/kingsoft/wps-office/office6/wpscloudsvr'.")
            fi
        done <<< "$CRASHES"
    fi
fi

# TỔNG HỢP KẾT LUẬN & Ý KIẾN ĐỀ XUẤT
echo ""
echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}                 KẾT LUẬN & ĐỀ XUẤT XỬ LÝ                       ${NC}"
echo -e "${CYAN}================================================================${NC}"

if [ ${#ISSUES[@]} -eq 0 ]; then
    echo -e "${GREEN}✔ Không phát hiện lỗi phần cứng hay lỗi nghiêm trọng trong nhật ký gần nhất.${NC}"
    echo " • Nếu máy vẫn thỉnh thoảng đứng hình, hãy kiểm tra lại thanh RAM (vệ sinh chân RAM) hoặc cáp nguồn/SATA."
else
    echo -e "${RED}✘ Các nguyên nhân phát hiện được:${NC}"
    for i in "${!ISSUES[@]}"; do
        echo -e "  $((i+1)). ${ISSUES[$i]}"
    done

    echo ""
    echo -e "${YELLOW}★ Ý kiến & Hướng xử lý đề xuất:${NC}"
    # Loại bỏ trùng lặp đề xuất
    mapfile -t UNIQUE_ADVICE < <(printf "%s\n" "${ADVICE[@]}" | awk '!seen[$0]++')
    for i in "${!UNIQUE_ADVICE[@]}"; do
        echo -e "  -> ${UNIQUE_ADVICE[$i]}"
    done
fi
echo -e "${CYAN}================================================================${NC}"
EOF
chmod +x ~/check-hang.sh
~/check-hang.sh

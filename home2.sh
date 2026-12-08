#!/usr/bin/env bash
# ==============================================================================
# Script: Tự động gắn phân vùng ổ phụ thành thư mục Home2
# Tác giả: Long Nguyen (longnguyen2026)
# Tương thích: Linux Mint, Ubuntu, Kubuntu
# ==============================================================================

set -u

# Màu sắc giao diện ANSI Cyberpunk
CYAN='\033[1;36m'
MAGENTA='\033[1;35m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
WHITE='\033[1;37m'
GRAY='\033[0;90m'
NC='\033[0m'

# Xác định user thực tế (không lấy root khi chạy sudo)
REAL_USER="${SUDO_USER:-$(logname 2>/dev/null || whoami)}"
if [[ "$REAL_USER" == "root" || -z "$REAL_USER" ]]; then
    REAL_USER=$(awk -F: '$3 >= 1000 && $1 != "nobody" {print $1; exit}' /etc/passwd)
fi

REAL_HOME=$(eval echo "~$REAL_USER")
TARGET_DIR="$REAL_HOME/Home2"
USER_UID=$(id -u "$REAL_USER")
USER_GID=$(id -g "$REAL_USER")

# Yêu cầu quyền sudo
if [[ $EUID -ne 0 ]]; then
    echo -e "${YELLOW}[!] Đang yêu cầu quyền quản trị (sudo) để cấu hình ổ đĩa...${NC}"
    exec sudo -E bash "$0" "$@"
fi

print_banner() {
    clear
    echo -e "${CYAN}╔══════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${CYAN}║${MAGENTA}        CÔNG CỤ TỰ ĐỘNG GẮN Ổ DỮ LIỆU MỞ RỘNG (HOME 2)            ${CYAN}║${NC}"
    echo -e "${CYAN}╠══════════════════════════════════════════════════════════════════╣${NC}"
    echo -e "${CYAN}║${NC} User mục tiêu : ${GREEN}$REAL_USER${NC} (UID: $USER_UID)"
    echo -e "${CYAN}║${NC} Thư mục đích  : ${YELLOW}$TARGET_DIR${NC}"
    echo -e "${CYAN}╚══════════════════════════════════════════════════════════════════╝${NC}"
    echo ""
}

# Hàm quét và hiển thị danh sách phân vùng khả dụng
scan_partitions() {
    PARTS=()
    UUIDS=()
    FSTYPES=()
    SIZES=()
    LABELS=()
    MOUNTS=()

    while IFS= read -r line; do
        eval "$line"
        # Bỏ qua ổ đĩa gốc, loop, zram, swap, phân vùng không có UUID hoặc phân vùng hệ thống
        [[ "${TYPE:-}" != "part" ]] && continue
        [[ -z "${UUID:-}" ]] && continue
        [[ "${FSTYPE:-}" == "swap" || "${FSTYPE:-}" == "vfat" || "${FSTYPE:-}" == "crypto_LUKS" ]] && continue
        [[ "${MOUNTPOINT:-}" == "/" || "${MOUNTPOINT:-}" == "/boot" || "${MOUNTPOINT:-}" == "/boot/efi" || "${MOUNTPOINT:-}" == "/home" ]] && continue

        PARTS+=("/dev/${NAME}")
        UUIDS+=("${UUID}")
        FSTYPES+=("${FSTYPE:-unknown}")
        SIZES+=("${SIZE:-?}")
        LABELS+=("${LABEL:-Không nhãn}")
        MOUNTS+=("${MOUNTPOINT:-Chưa gắn}")
    done < <(lsblk -P -o NAME,TYPE,SIZE,FSTYPE,UUID,LABEL,MOUNTPOINT)
}

install_home2() {
    scan_partitions

    if [[ ${#PARTS[@]} -eq 0 ]]; then
        echo -e "${RED}[✘] Không tìm thấy phân vùng phụ nào khả dụng trên máy!${NC}"
        echo -e "${GRAY}    (Hệ thống đã tự động ẩn các phân vùng hệ thống như /, /boot, EFI, Swap)${NC}"
        exit 1
    fi

    echo -e "${WHITE}Danh sách các phân vùng ổ phụ khả dụng:${NC}"
    echo -e "${GRAY}--------------------------------------------------------------------------------${NC}"
    printf "${CYAN}%-4s %-14s %-10s %-10s %-18s %-20s${NC}\n" "STT" "Thiết bị" "Dung lượng" "Định dạng" "Nhãn ổ" "Trạng thái hiện tại"
    echo -e "${GRAY}--------------------------------------------------------------------------------${NC}"

    for i in "${!PARTS[@]}"; do
        idx=$((i + 1))
        printf "${YELLOW}[%d]${NC}  %-14s %-10s %-10s %-18s %-20s\n" \
            "$idx" "${PARTS[$i]}" "${SIZES[$i]}" "${FSTYPES[$i]}" "${LABELS[$i]:0:16}" "${MOUNTS[$i]}"
    done
    echo -e "${GRAY}--------------------------------------------------------------------------------${NC}"
    echo -e "${YELLOW}[0]${NC}  Thoát"
    echo ""

    read -rp "👉 Nhập STT phân vùng bạn muốn gán làm Home2: " choice </dev/tty

    if [[ "$choice" == "0" || -z "$choice" ]]; then
        echo -e "${GRAY}Đã hủy thao tác.${NC}"
        exit 0
    fi

    if ! [[ "$choice" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#PARTS[@]} )); then
        echo -e "${RED}[✘] Lựa chọn không hợp lệ!${NC}"
        exit 1
    fi

    SEL_IDX=$((choice - 1))
    SEL_DEV="${PARTS[$SEL_IDX]}"
    SEL_UUID="${UUIDS[$SEL_IDX]}"
    SEL_FS="${FSTYPES[$SEL_IDX]}"
    SEL_SIZE="${SIZES[$SEL_IDX]}"
    SEL_MOUNT="${MOUNTS[$SEL_IDX]}"

    echo ""
    echo -e "${CYAN}▶ Thông tin phân vùng đã chọn:${NC}"
    echo -e "  • Thiết bị  : ${WHITE}$SEL_DEV${NC} ($SEL_SIZE - $SEL_FS)"
    echo -e "  • UUID      : ${WHITE}$SEL_UUID${NC}"
    echo -e "  • Gắn vào   : ${GREEN}$TARGET_DIR${NC}"
    echo ""
    read -rp "❓ Xác nhận thiết lập phân vùng này làm Home2? (y/N): " confirm </dev/tty
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo -e "${GRAY}Đã hủy thao tác.${NC}"
        exit 0
    fi

    echo ""
    echo -e "${CYAN}[1/4] Sao lưu cấu hình /etc/fstab...${NC}"
    cp /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d_%H%M%S)"

    echo -e "${CYAN}[2/4] Tạo thư mục đích và tháo mount cũ (nếu có)...${NC}"
    mkdir -p "$TARGET_DIR"
    if mountpoint -q "$TARGET_DIR"; then
        umount "$TARGET_DIR" 2>/dev/null || umount -l "$TARGET_DIR"
    fi
    if [[ "$SEL_MOUNT" != "Chưa gắn" ]] && mountpoint -q "$SEL_MOUNT"; then
        umount "$SEL_MOUNT" 2>/dev/null || umount -l "$SEL_MOUNT"
    fi

    echo -e "${CYAN}[3/4] Cập nhật cấu hình tự động vào /etc/fstab...${NC}"
    # Xóa dòng cũ trùng UUID hoặc trùng đường dẫn TARGET_DIR để tránh xung đột
    sed -i "\|$SEL_UUID|d" /etc/fstab
    sed -i "\|[[:space:]]$TARGET_DIR[[:space:]]|d" /etc/fstab

    case "$SEL_FS" in
        ext4|ext3|xfs|btrfs)
            FSTAB_LINE="UUID=$SEL_UUID   $TARGET_DIR   $SEL_FS   defaults,noatime,nofail   0   2"
            ;;
        ntfs|ntfs-3g)
            FSTAB_LINE="UUID=$SEL_UUID   $TARGET_DIR   ntfs-3g   defaults,windows_names,uid=$USER_UID,gid=$USER_GID,nofail   0   0"
            ;;
        exfat)
            FSTAB_LINE="UUID=$SEL_UUID   $TARGET_DIR   exfat   defaults,uid=$USER_UID,gid=$USER_GID,nofail   0   0"
            ;;
        *)
            FSTAB_LINE="UUID=$SEL_UUID   $TARGET_DIR   auto   defaults,nofail   0   0"
            ;;
    esac

    echo "$FSTAB_LINE" >> /etc/fstab

    echo -e "${CYAN}[4/4] Kích hoạt phân vùng và cấp quyền sở hữu...${NC}"
    systemctl daemon-reload
    if mount -a; then
        if [[ "$SEL_FS" =~ ^(ext4|ext3|xfs|btrfs)$ ]]; then
            chown -R "$REAL_USER:$REAL_USER" "$TARGET_DIR"
        fi
        echo ""
        echo -e "${GREEN}╔══════════════════════════════════════════════════════════════════╗${NC}"
        echo -e "${GREEN}║  [✔] HOÀN TẤT! Đã gắn $SEL_DEV ($SEL_SIZE) vào $TARGET_DIR${NC}"
        echo -e "${GREEN}╚══════════════════════════════════════════════════════════════════╝${NC}"
        df -h "$TARGET_DIR"
    else
        echo -e "${RED}[✘] Lỗi khi mount! Đang khôi phục lại /etc/fstab gốc...${NC}"
        LATEST_BAK=$(ls -t /etc/fstab.bak.* | head -n1)
        cp "$LATEST_BAK" /etc/fstab
        systemctl daemon-reload
        exit 1
    fi
}

uninstall_home2() {
    echo -e "${YELLOW}[!] Đang tiến hành gỡ cấu hình tự động gắn $TARGET_DIR...${NC}"
    cp /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d_%H%M%S)"
    if mountpoint -q "$TARGET_DIR"; then
        umount "$TARGET_DIR" 2>/dev/null || umount -l "$TARGET_DIR"
    fi
    sed -i "\|[[:space:]]$TARGET_DIR[[:space:]]|d" /etc/fstab
    systemctl daemon-reload
    echo -e "${GREEN}[✔] Đã gỡ cấu hình mount Home2 khỏi /etc/fstab (Dữ liệu trên ổ đĩa vẫn giữ nguyên).${NC}"
}

# Menu chính
print_banner
if mountpoint -q "$TARGET_DIR"; then
    CURRENT_DEV=$(findmnt -n -o SOURCE "$TARGET_DIR")
    echo -e "${GREEN}[i] Hiện tại $TARGET_DIR đang được gắn với thiết bị: $CURRENT_DEV${NC}"
    echo ""
    echo -e "  ${YELLOW}[1]${NC} Đổi sang phân vùng khác làm Home2"
    echo -e "  ${RED}[2]${NC} Gỡ cấu hình tự động gắn Home2"
    echo -e "  ${GRAY}[0]${NC} Thoát"
    echo ""
    read -rp "👉 Chọn thao tác: " menu_opt </dev/tty
    case "$menu_opt" in
        1) install_home2 ;;
        2) uninstall_home2 ;;
        *) exit 0 ;;
    esac
else
    install_home2
fi

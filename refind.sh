#!/usr/bin/env bash
set -euo pipefail

# Kiểm tra quyền root
if [[ "$EUID" -ne 0 ]]; then
    echo "[!] Vui lòng chạy script với quyền sudo: sudo bash $0"
    exit 1
fi

echo "=== 1. KIỂM TRA CHẾ ĐỘ BOOT (UEFI vs LEGACY) ==="
if [[ ! -d /sys/firmware/efi ]]; then
    echo "[X] Máy đang boot ở chế độ Legacy/CSM (không có /sys/firmware/efi)."
    echo "    -> Không thể ghi NVRAM (efibootmgr) hoặc cài rEFInd tự động."
    echo "    -> Cách xử lý: Reboot vào BIOS -> Tắt Launch CSM / bật UEFI -> Lưu & boot lại."
    exit 1
fi

if [[ ! -d /sys/firmware/efi/efivars ]]; then
    echo "[*] Đang thử mount efivarfs..."
    modprobe efivarfs 2>/dev/null || true
    mount -t efivarfs efivarfs /sys/firmware/efi/efivars 2>/dev/null || true
fi

if ! efibootmgr >/dev/null 2>&1; then
    echo "[X] Không đọc/ghi được EFI variables (efibootmgr lỗi)."
    echo "    -> Kiểm tra lại thiết lập UEFI/Secure Boot trong BIOS."
    exit 1
fi
echo "[OK] Hệ thống đang chạy ở chế độ UEFI."

echo
echo "=== 2. CÀI ĐẶT GÓI CẦN THIẾT ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y refind efibootmgr gdisk gawk

echo
echo "=== 3. TỰ ĐỘNG TÌM PHÂN VÙNG EFI (ESP) ==="
echo "[*] Danh sách phân vùng EFI (vfat - GPT ESP) phát hiện được:"
mapfile -t ESP_LIST < <(lsblk -rn -o PATH,FSTYPE,PARTTYPE,SIZE,MOUNTPOINT | awk '$2=="vfat" && tolower($3)=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b" {print $1" | "$4" | "$5}')

if [[ "${#ESP_LIST[@]}" -eq 0 ]]; then
    echo "[X] Không tìm thấy phân vùng EFI (ESP) nào!"
    exit 1
fi

for i in "${!ESP_LIST[@]}"; do
    echo "  [$i] ${ESP_LIST[$i]}"
done

# Ưu tiên phân vùng đang mount sẵn ở /boot/efi hoặc /boot/EFI
ESP_MOUNT="$(findmnt -rn -o TARGET /boot/efi 2>/dev/null || findmnt -rn -o TARGET /boot/EFI 2>/dev/null || true)"
if [[ -n "$ESP_MOUNT" ]]; then
    echo "[OK] Phát hiện ESP đang mount tại: $ESP_MOUNT"
else
    echo "[*] Chưa mount /boot/efi hay /boot/EFI, sẽ để refind-install tự chọn ESP đầu tiên."
fi

echo
echo "=== 4. CÀI ĐẶT rEFInd VÀO ESP ==="
refind-install --yes

# Tìm file refind.conf thực tế sau khi cài
REFIND_CONF=""
for p in /boot/efi/EFI/refind/refind.conf /boot/EFI/refind/refind.conf; do
    if [[ -f "$p" ]]; then
        REFIND_CONF="$p"
        break
    fi
done

echo
echo "=== 5. TỐI ƯU CẤU HÌNH refind.conf ==="
if [[ -n "$REFIND_CONF" ]]; then
    BACKUP_CONF="${REFIND_CONF}.bak.$(date +%Y%m%d_%H%M%S)"
    cp -a "$REFIND_CONF" "$BACKUP_CONF"
    echo "[OK] Đã sao lưu cấu hình cũ: $BACKUP_CONF"

    # Chỉnh timeout thành 5 giây
    if grep -qE '^\s*#?\s*timeout\s+' "$REFIND_CONF"; then
        sed -i -E 's/^\s*#?\s*timeout\s+.*/timeout 5/' "$REFIND_CONF"
    else
        echo "timeout 5" >> "$REFIND_CONF"
    fi

    # Đảm bảo scanfor quét cả ổ trong, ổ ngoài và Windows/Linux
    if grep -qE '^\s*#?\s*scanfor\s+' "$REFIND_CONF"; then
        sed -i -E 's/^\s*#?\s*scanfor\s+.*/scanfor internal,external,optical,manual/' "$REFIND_CONF"
    else
        echo "scanfor internal,external,optical,manual" >> "$REFIND_CONF"
    fi

    echo "[OK] Đã cập nhật $REFIND_CONF (timeout 5s, scanfor internal,external,optical,manual)."
else
    echo "[!] Không tìm thấy refind.conf tại /boot/efi hoặc /boot/EFI."
fi

echo
echo "=== 6. ĐƯA rEFInd LÊN ĐẦU BOOT ORDER ==="
if command -v refind-mkdefault >/dev/null 2>&1; then
    refind-mkdefault || true
fi

echo
echo "=== 7. KIỂM TRA KẾT QUẢ ==="
echo "[*] Trạng thái efibootmgr:"
efibootmgr -v | head -n 15

echo
echo "[OK] Hoàn tất! Bạn có thể khởi động lại để kiểm tra menu rEFInd."

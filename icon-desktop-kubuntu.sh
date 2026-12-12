#!/usr/bin/env bash
set -e

# Màu sắc hiển thị Terminal
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# 1. KIỂM TRA HỆ ĐIỀU HÀNH (CHỈ CHO PHÉP KUBUNTU)
is_kubuntu=false
if [ -f /etc/os-release ]; then
    . /etc/os-release
    if [[ "${ID,,}" == "kubuntu" ]] || [[ "${NAME,,}" == *"kubuntu"* ]] || [[ "${PRETTY_NAME,,}" == *"kubuntu"* ]]; then
        is_kubuntu=true
    fi
fi

# Kiểm tra bổ sung trường hợp cài Ubuntu gốc sau đó cài thêm kubuntu-desktop / KDE Plasma
if [ "$is_kubuntu" = false ] && [ -f /etc/os-release ]; then
    . /etc/os-release
    if [[ "${ID,,}" == "ubuntu" ]] && dpkg -l 2>/dev/null | grep -qE "^ii\s+(kubuntu-desktop|plasma-desktop)\b"; then
        is_kubuntu=true
    fi
fi

if [ "$is_kubuntu" = false ]; then
    echo -e "${RED}[LỖI] Script này chỉ hỗ trợ cài đặt trên hệ điều hành Kubuntu!${NC}"
    echo -e "${YELLOW}Hệ thống hiện tại của bạn không phải Kubuntu. Đã hủy cài đặt.${NC}"
    exit 1
fi

echo -e "${GREEN}[OK] Xác nhận hệ điều hành Kubuntu.${NC}"

# 2. KIỂM TRA CÔNG CỤ CẦN THIẾT (curl, unzip)
for pkg in curl unzip; do
    if ! command -v "$pkg" >/dev/null 2>&1; then
        echo -e "${YELLOW}[INFO] Đang cài đặt gói phụ thuộc: $pkg...${NC}"
        sudo apt-get update -qq && sudo apt-get install -y -qq "$pkg"
    fi
done

# 3. TẢI FILE TỪ GOOGLE DRIVE
FILE_ID="1t9Dfz5CC4dr1_LXQ5iITQQl9yifZyJUl"
TMP_DIR=$(mktemp -d /tmp/kubuntu-icons-XXXXXX)
ZIP_FILE="$TMP_DIR/Kubuntu-Desktop-Icons-Pack.zip"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo -e "${CYAN}[1/3] Đang tải Kubuntu-Desktop-Icons-Pack.zip từ Google Drive...${NC}"
curl -fsSL -L "https://drive.usercontent.google.com/download?id=${FILE_ID}&export=download&confirm=t" -o "$ZIP_FILE"

# Xác minh file tải về đúng định dạng ZIP (tránh lỗi trang cảnh báo HTML của Google Drive)
if ! file "$ZIP_FILE" | grep -qi "Zip archive"; then
    # Dự phòng link tải trực tiếp kiểu cũ nếu drive.usercontent thay đổi
    curl -fsSL -L "https://docs.google.com/uc?export=download&id=${FILE_ID}" -o "$ZIP_FILE"
    if ! unzip -tq "$ZIP_FILE" >/dev/null 2>&1; then
        echo -e "${RED}[LỖI] Không thể tải file ZIP hợp lệ từ Google Drive. Kiểm tra lại quyền chia sẻ 'Bất kỳ ai có đường liên kết'.${NC}"
        exit 1
    fi
fi

# 4. GIẢI NÉN VÀ CÀI ĐẶT
echo -e "${CYAN}[2/3] Đang giải nén gói biểu tượng...${NC}"
unzip -oq "$ZIP_FILE" -d "$TMP_DIR"

EXTRACT_DIR="$TMP_DIR/Kubuntu-Desktop-Icons-Pack"
if [ ! -d "$EXTRACT_DIR" ]; then
    EXTRACT_DIR="$TMP_DIR"
fi

echo -e "${CYAN}[3/3] Đang cài đặt biểu tượng lên màn hình Desktop...${NC}"
DESKTOP_DIR=$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")
mkdir -p "$DESKTOP_DIR"

if [ -f "$EXTRACT_DIR/install.sh" ]; then
    chmod +x "$EXTRACT_DIR/install.sh"
    (cd "$EXTRACT_DIR" && bash ./install.sh)
else
    cp -f "$EXTRACT_DIR"/*.desktop "$DESKTOP_DIR/"
fi

# Cấp quyền thực thi và đánh dấu tin cậy (Trusted) cho KDE Plasma
chmod +x "$DESKTOP_DIR"/*.desktop 2>/dev/null || true
if command -v gio >/dev/null 2>&1; then
    for f in "$DESKTOP_DIR"/*.desktop; do
        [ -f "$f" ] && gio set "$f" metadata::trusted true 2>/dev/null || true
    done
fi

echo -e "${GREEN}[HOÀN TẤT] Đã cài đặt thành công bộ Desktop Icons cho Kubuntu!${NC}"

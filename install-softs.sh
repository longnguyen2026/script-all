#!/usr/bin/env bash
# KUBUNTU SOFTWARE INSTALLER v1.1
# Author: longnguyen2026

set -u

APP_NAME="Kubuntu Software Installer"
TMP_DIR="$(mktemp -d)"
LOG_FILE="$HOME/kubuntu-installer.log"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# ==========================================
# 1. CẤU HÌNH LINK TẢI PHẦN MỀM
# ==========================================

# Google Drive - tải trực tiếp file DEB
CHROME_URL="https://drive.google.com/uc?export=download&id=1PhTEq1GxcD759s2GE28Py12sfBiJ9EkG"
COCCOC_URL="https://drive.google.com/uc?export=download&id=1kKah5IMxD64OWGbhWu5DV9N57Y6lZ8Hf"
EDGE_URL="https://drive.google.com/uc?export=download&id=1X-nD5GuIYvb1yBsuuDJ_-RqaQNGLgVCK"
ARTCRAFT_URL="https://drive.google.com/uc?export=download&id=1L2JyuyhiIRXQiJYlLXvwwy38g4is918E"

# GitHub - link RAW của script cài đặt
VDKEY_URL="https://raw.githubusercontent.com/longnguyen2026/gotiengviet/main/vd.sh"
FVIEWER_URL="https://raw.githubusercontent.com/longnguyen2026/fviewer/main/fviewer.sh"
FZALO_URL="https://raw.githubusercontent.com/longnguyen2026/script-all/main/zola.sh"

# ==========================================
# 2. KIỂM TRA HỆ THỐNG
# ==========================================

if [[ ! -f /etc/os-release ]]; then
    echo "Không xác định được hệ điều hành."
    exit 1
fi

source /etc/os-release

if [[ "${ID:-}" != "ubuntu" && "${ID_LIKE:-}" != *ubuntu* ]]; then
    yad --error --title="$APP_NAME" \
        --text="Chương trình chỉ hỗ trợ Ubuntu/Kubuntu và các bản phân phối nền Ubuntu."
    exit 1
fi

# Cài YAD nếu chưa có
if ! command -v yad >/dev/null 2>&1; then
    echo "Đang cài đặt YAD..."
    sudo apt-get update || exit 1
    sudo apt-get install -y yad || exit 1
fi

# Kiểm tra công cụ cần thiết
for cmd in curl dpkg-deb; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        yad --error --title="$APP_NAME" --text="Thiếu công cụ: $cmd"
        exit 1
    fi
done

# Xác thực sudo trước khi mở giao diện cài đặt
sudo -v || exit 1

: > "$LOG_FILE"

# ==========================================
# 3. DANH SÁCH PHẦN MỀM
# ==========================================

C_CHROME=FALSE
C_COCCOC=FALSE
C_EDGE=FALSE
C_VDKEY=FALSE
C_FVIEWER=FALSE
C_FZALO=FALSE
C_ARTCRAFT=FALSE

while true; do
    SELECTION=$(yad --list \
        --title="Kubuntu Software Center" \
        --window-icon="system-software-install" \
        --width=900 --height=620 \
        --center \
        --borders=16 \
        --separator="|" \
        --print-column=2 \
        --search-column=3 \
        --column="Chọn":CHK \
        --column="":IMG \
        --column="ID" \
        --column="Phần mềm" \
        --column="Nguồn cài đặt" \
        --text="<span size='large' weight='bold'>TRUNG TÂM CÀI ĐẶT PHẦN MỀM</span>\n<span foreground='#64748b'>Chọn những ứng dụng bạn muốn cài đặt. Có thể chọn nhiều ứng dụng cùng lúc.</span>" \
        --list \
        "$C_CHROME" "web-browser" chrome "<b>Google Chrome</b>" "Google Drive  •  DEB" \
        "$C_COCCOC" "web-browser" coccoc "<b>Cốc Cốc</b>" "Google Drive  •  DEB" \
        "$C_EDGE" "web-browser" edge "<b>Microsoft Edge</b>" "Google Drive  •  DEB" \
        "$C_VDKEY" "input-keyboard" vdkey "<b>VDKey</b>" "GitHub  •  Script" \
        "$C_FVIEWER" "applications-internet" fviewer "<b>Fviewer (UltraViewer)</b>" "GitHub  •  Script" \
        "$C_FZALO" "internet-chat" fzalo "<b>Fzalo</b>" "GitHub  •  Script" \
        "$C_ARTCRAFT" "applications-graphics" artcraft "<b>Artcraft (các loại)</b>" "Google Drive  •  DEB" \
        --button="󰒲  Chọn tất cả:10" \
        --button="Bỏ chọn:11" \
        --button="Cài đặt đã chọn:0" \
        --button="Thoát:1")

    RESULT=$?

    case "$RESULT" in
        10)
            C_CHROME=TRUE
            C_COCCOC=TRUE
            C_EDGE=TRUE
            C_VDKEY=TRUE
            C_FVIEWER=TRUE
            C_FZALO=TRUE
            C_ARTCRAFT=TRUE
            continue
            ;;
        11)
            C_CHROME=FALSE
            C_COCCOC=FALSE
            C_EDGE=FALSE
            C_VDKEY=FALSE
            C_FVIEWER=FALSE
            C_FZALO=FALSE
            C_ARTCRAFT=FALSE
            continue
            ;;
        0)
            break
            ;;
        *)
            exit 0
            ;;
    esac
done

# ==========================================
# 4. XỬ LÝ DANH SÁCH ĐƯỢC CHỌN
# ==========================================

SELECTED=()
while IFS= read -r APP_ID; do
    [[ -n "$APP_ID" ]] && SELECTED+=("$APP_ID")
done <<< "$SELECTION"

TOTAL=${#SELECTED[@]}

if [[ $TOTAL -eq 0 ]]; then
    yad --warning --title="$APP_NAME" \
        --text="Bạn chưa chọn phần mềm nào!"
    exit 0
fi

# ==========================================
# 5. HÀM CÀI ĐẶT DEB
# ==========================================

install_deb() {
    local name="$1"
    local url="$2"
    local file="$TMP_DIR/package.deb"

    if [[ -z "$url" ]]; then
        echo "Chưa cấu hình link tải: $name" >> "$LOG_FILE"
        return 1
    fi

    if ! curl -fL --retry 2 --connect-timeout 20 \
        "$url" -o "$file" >> "$LOG_FILE" 2>&1; then
        echo "Lỗi tải $name" >> "$LOG_FILE"
        return 1
    fi

    if [[ ! -s "$file" ]] || ! dpkg-deb --info "$file" >/dev/null 2>&1; then
        echo "File DEB không hợp lệ hoặc Google Drive trả về trang xác nhận: $name" >> "$LOG_FILE"
        return 1
    fi

    sudo apt-get install -y "$file" >> "$LOG_FILE" 2>&1
}

# ==========================================
# 6. HÀM CÀI ĐẶT SCRIPT GITHUB
# ==========================================

install_script() {
    local name="$1"
    local url="$2"
    local file="$TMP_DIR/installer.sh"

    if [[ -z "$url" ]]; then
        echo "Chưa cấu hình link GitHub: $name" >> "$LOG_FILE"
        return 1
    fi

    if ! curl -fL --retry 2 --connect-timeout 20 \
        "$url" -o "$file" >> "$LOG_FILE" 2>&1; then
        echo "Không tải được script $name" >> "$LOG_FILE"
        return 1
    fi

    if [[ ! -s "$file" ]]; then
        echo "Script rỗng: $name" >> "$LOG_FILE"
        return 1
    fi

    bash "$file" >> "$LOG_FILE" 2>&1
}

# ==========================================
# 7. BẢNG ĐIỀU KHIỂN CÀI ĐẶT
# ==========================================

FIFO="$TMP_DIR/progress"
mkfifo "$FIFO"

yad --progress \
    --title="Đang cài đặt phần mềm" \
    --text="Chuẩn bị cài đặt..." \
    --width=500 \
    --center \
    --percentage=0 \
    --auto-close \
    --no-cancel < "$FIFO" &
YAD_PID=$!

exec 3>"$FIFO"
rm -f "$FIFO"

SUCCESS=()
FAILED=()

for ((i=0; i<TOTAL; i++)); do
    APP="${SELECTED[$i]}"
    PERCENT=$((i * 100 / TOTAL))

    case "$APP" in
        chrome)
            NAME="Google Chrome"
            URL="$CHROME_URL"
            TYPE="deb"
            ;;
        coccoc)
            NAME="Cốc Cốc"
            URL="$COCCOC_URL"
            TYPE="deb"
            ;;
        edge)
            NAME="Microsoft Edge"
            URL="$EDGE_URL"
            TYPE="deb"
            ;;
        vdkey)
            NAME="VDKey"
            URL="$VDKEY_URL"
            TYPE="script"
            ;;
        fviewer)
            NAME="Fviewer (UltraViewer)"
            URL="$FVIEWER_URL"
            TYPE="script"
            ;;
        fzalo)
            NAME="Fzalo"
            URL="$FZALO_URL"
            TYPE="script"
            ;;
        artcraft)
            NAME="Artcraft (các loại)"
            URL="$ARTCRAFT_URL"
            TYPE="deb"
            ;;
        *)
            continue
            ;;
    esac

    echo "$PERCENT" >&3
    echo "# Đang cài đặt: $NAME" >&3
    echo "===== $NAME =====" >> "$LOG_FILE"

    if [[ "$TYPE" == "deb" ]]; then
        install_deb "$NAME" "$URL"
        STATUS=$?
    else
        install_script "$NAME" "$URL"
        STATUS=$?
    fi

    if [[ $STATUS -eq 0 ]]; then
        SUCCESS+=("$NAME")
        echo "THÀNH CÔNG: $NAME" >> "$LOG_FILE"
    else
        FAILED+=("$NAME")
        echo "THẤT BẠI: $NAME" >> "$LOG_FILE"
    fi

    echo "$(( (i+1) * 100 / TOTAL ))" >&3
done

echo "# Hoàn tất cài đặt!" >&3
exec 3>&-

wait "$YAD_PID" 2>/dev/null || true

# ==========================================
# 8. TỔNG KẾT
# ==========================================

SUMMARY="ĐÃ HOÀN TẤT CÀI ĐẶT

Thành công: ${#SUCCESS[@]}/$TOTAL
Thất bại: ${#FAILED[@]}/$TOTAL

"

for item in "${SUCCESS[@]}"; do
    SUMMARY+="✔ $item
"
done

for item in "${FAILED[@]}"; do
    SUMMARY+="✘ $item
"
done

yad --info \
    --title="Kết quả cài đặt" \
    --width=450 \
    --center \
    --text="$SUMMARY" \
    --button="Xem nhật ký:2" \
    --button="Đóng:0"

if [[ $? -eq 2 ]]; then
    yad --text-info \
        --title="Nhật ký cài đặt" \
        --filename="$LOG_FILE" \
        --width=750 --height=500
fi

exit 0

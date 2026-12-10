#!/usr/bin/env bash
# KUBUNTU SOFTWARE INSTALLER v1.4
# Author: longnguyen2026

set -u

APP_NAME="Kubuntu Software Installer"
TMP_DIR="$(mktemp -d)"
LOG_FILE="$HOME/kubuntu-installer.log"
SUDO_KEEPALIVE_PID=""

cleanup() {
    [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# ==========================================
# GIAO DIỆN COSMIC HUB (GTK3 CSS RIÊNG)
# ==========================================
GTK_CONFIG_DIR="$TMP_DIR/gtk-config"
mkdir -p "$GTK_CONFIG_DIR/gtk-3.0"

cat > "$GTK_CONFIG_DIR/gtk-3.0/gtk.css" <<'CSS'
/* Cosmic Hub palette: deep navy, violet, coral and gold */
window, dialog {
    background: linear-gradient(135deg, #17152d 0%, #29234f 55%, #373064 100%);
    color: #f4efff;
}
dialog > box, .dialog-vbox, .dialog-action-area {
    background-color: transparent;
    color: #f4efff;
}
label {
    color: #eee9ff;
}
entry, spinbutton, combobox {
    color: #f7f3ff;
    background: #393451;
    border: 1px solid #716b91;
    border-radius: 11px;
    padding: 9px 12px;
    caret-color: #ffd36e;
}
treeview {
    color: #f1edff;
    background-color: #292641;
    border-color: #514b70;
}
treeview.view {
    background-color: #292641;
    color: #f1edff;
}
treeview.view:selected,
treeview.view:selected:focus {
    background: linear-gradient(90deg, #5748d8, #7657ed);
    color: #ffffff;
}
treeview header button,
header button {
    color: #ffffff;
    background: linear-gradient(180deg, #6756e8, #4334ad);
    border: 1px solid #8174ff;
    border-radius: 0;
    padding: 12px 8px;
    font-weight: bold;
}
button {
    color: #fff9ec;
    background: linear-gradient(180deg, #49435f, #302b48);
    border: 1px solid #77708f;
    border-radius: 12px;
    padding: 10px 18px;
    font-weight: 600;
}
button:hover {
    background: linear-gradient(180deg, #6557a2, #493b82);
    border-color: #b39aff;
}
button:active, button:checked {
    background: linear-gradient(180deg, #f6b94d, #df8e37);
    color: #251b35;
    border-color: #ffda79;
}
button.suggested-action {
    color: #ffffff;
    background: linear-gradient(100deg, #ff795f, #ffb36b);
    border: 1px solid #ff9b72;
    border-radius: 12px;
    font-weight: bold;
}
button.destructive-action {
    color: #ffffff;
    background: linear-gradient(100deg, #a94462, #7c315c);
    border: 1px solid #d46b86;
}
check, radio {
    color: #ffd36e;
    background-color: #393451;
    border: 1px solid #a69acb;
    border-radius: 5px;
}
scrollbar slider {
    background-color: #7465d7;
    border-radius: 8px;
}
tooltip {
    color: #ffffff;
    background-color: #211d3b;
    border: 1px solid #8174ff;
}
CSS

# ==========================================
# 1. CẤU HÌNH LINK TẢI PHẦN MỀM
# ==========================================

# Google Drive - File ID của các gói DEB
CHROME_ID="1PhTEq1GxcD759s2GE28Py12sfBiJ9EkG"
COCCOC_ID="1kKah5IMxD64OWGbhWu5DV9N57Y6lZ8Hf"
EDGE_ID="1X-nD5GuIYvb1yBsuuDJ_-RqaQNGLgVCK"
ARTCRAFT_ID="1L2JyuyhiIRXQiJYlLXvwwy38g4is918E"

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

if ! command -v yad >/dev/null 2>&1; then
    echo "Đang cài đặt YAD..."
    sudo apt-get update || exit 1
    sudo apt-get install -y yad || exit 1
fi

for cmd in curl dpkg-deb; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        yad --error --title="$APP_NAME" --text="Thiếu công cụ: $cmd"
        exit 1
    fi
done

# Xác thực sudo trước khi mở giao diện và giữ phiên tự động
sudo -v || exit 1
(
    while true; do
        sleep 60
        sudo -n true 2>/dev/null || exit 0
    done
) &
SUDO_KEEPALIVE_PID=$!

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
    SELECTION=$(XDG_CONFIG_HOME="$GTK_CONFIG_DIR" GTK_THEME="Adwaita:dark" yad --list \
        --title="Kubuntu Software Center (v1.4)" \
        --window-icon="applications-system" \
        --width=860 --height=540 \
        --center \
        --borders=16 \
        --multiple \
        --separator="|" \
        --print-all \
        --search-column=3 \
        --column="Chọn":CHK \
        --column="ID" \
        --column="Phần mềm" \
        --column="Nguồn cài đặt" \
        --text="<span size='large' weight='bold'>TRUNG TÂM CÀI ĐẶT PHẦN MỀM</span>\n<span foreground='#94a3b8'>Chọn những ứng dụng bạn muốn cài đặt. Có thể chọn nhiều ứng dụng cùng lúc.</span>" \
        "$C_CHROME" chrome "<b>Google Chrome</b>" "Google Drive  •  DEB" \
        "$C_COCCOC" coccoc "<b>Cốc Cốc</b>" "Google Drive  •  DEB" \
        "$C_EDGE" edge "<b>Microsoft Edge</b>" "Google Drive  •  DEB" \
        "$C_VDKEY" vdkey "<b>VDKey</b>" "GitHub  •  Script" \
        "$C_FVIEWER" fviewer "<b>Fviewer (UltraViewer)</b>" "GitHub  •  Script" \
        "$C_FZALO" fzalo "<b>Fzalo</b>" "GitHub  •  Script" \
        "$C_ARTCRAFT" artcraft "<b>Artcraft (các loại)</b>" "Google Drive  •  DEB" \
        --button="Chọn tất cả:10" \
        --button="Bỏ chọn tất cả:11" \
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

{
    echo "=== RAW YAD OUTPUT ==="
    printf '%s\n' "$SELECTION"
    echo "======================"
} >> "$LOG_FILE"

VALID_SELECTED=()
while IFS='|' read -r is_checked app_id _rest; do
    is_checked="${is_checked^^}"
    app_id="${app_id//[[:space:]]/}"
    if [[ "$is_checked" == "TRUE" ]]; then
        case "$app_id" in
            chrome|coccoc|edge|vdkey|fviewer|fzalo|artcraft)
                VALID_SELECTED+=("$app_id")
                ;;
        esac
    fi
done <<< "$SELECTION"

SELECTED=("${VALID_SELECTED[@]}")
TOTAL=${#SELECTED[@]}

if [[ $TOTAL -eq 0 ]]; then
    yad --warning --title="$APP_NAME" \
        --text="Bạn chưa chọn phần mềm nào!"
    exit 0
fi

# ==========================================
# 5. KIỂM TRA PHẦN MỀM ĐÃ CÀI
# ==========================================

is_package_installed() {
    local pkg="$1"
    [[ -n "$pkg" ]] || return 1
    dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q '^install ok installed$'
}

is_app_installed() {
    local app="$1"

    case "$app" in
        chrome)
            is_package_installed "google-chrome-stable"
            ;;
        coccoc)
            is_package_installed "coccoc-browser-stable" || is_package_installed "coccoc"
            ;;
        edge)
            is_package_installed "microsoft-edge-stable"
            ;;
        vdkey)
            is_package_installed "fcitx5-vdkey" ||
            is_package_installed "vdkey" ||
            [[ -f /usr/lib/fcitx5/fcitx5-vdkey.so ]] ||
            [[ -f /usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-vdkey.so ]]
            ;;
        fviewer)
            is_package_installed "fviewer" ||
            [[ -x /opt/fviewer/fviewer ]] ||
            [[ -x /usr/bin/fviewer ]]
            ;;
        fzalo)
            is_package_installed "fzalo" ||
            [[ -x /opt/fzalo/fzalo ]] ||
            [[ -x /usr/bin/fzalo ]]
            ;;
        artcraft)
            is_package_installed "artcraft" ||
            is_package_installed "artcraft-app"
            ;;
        *)
            return 1
            ;;
    esac
}

# ==========================================
# 6. HÀM TẢI GOOGLE DRIVE & CÀI ĐẶT DEB
# ==========================================

download_gdrive() {
    local file_id="$1"
    local out_file="$2"
    local cookie_file="$TMP_DIR/gdrive_cookie.txt"

    rm -f "$out_file" "$cookie_file"

    curl -fL -c "$cookie_file" --retry 2 --connect-timeout 20 \
        "https://drive.usercontent.google.com/download?id=${file_id}&export=download&confirm=t" \
        -o "$out_file" >> "$LOG_FILE" 2>&1

    if [[ -s "$out_file" ]] && dpkg-deb --info "$out_file" >/dev/null 2>&1; then
        return 0
    fi

    curl -fL -b "$cookie_file" --retry 2 --connect-timeout 20 \
        "https://drive.google.com/uc?export=download&confirm=t&id=${file_id}" \
        -o "$out_file" >> "$LOG_FILE" 2>&1

    [[ -s "$out_file" ]] && dpkg-deb --info "$out_file" >/dev/null 2>&1
}

install_deb() {
    local name="$1"
    local file_id="$2"
    local file="$TMP_DIR/${name// /_}.deb"

    if [[ -z "$file_id" ]]; then
        echo "Chưa cấu hình ID Google Drive: $name" >> "$LOG_FILE"
        return 1
    fi

    if ! download_gdrive "$file_id" "$file"; then
        echo "Lỗi tải hoặc file DEB không hợp lệ: $name" >> "$LOG_FILE"
        return 1
    fi

    local pkg
    pkg="$(dpkg-deb -f "$file" Package 2>/dev/null)"
    if [[ -n "$pkg" ]] && is_package_installed "$pkg"; then
        echo "ĐÃ CÓ SẴN: $name (gói $pkg) - bỏ qua cài đặt." >> "$LOG_FILE"
        rm -f "$file"
        return 2
    fi

    DEBIAN_FRONTEND=noninteractive sudo apt-get install -y "$file" >> "$LOG_FILE" 2>&1
    local rc=$?
    rm -f "$file"
    return $rc
}

# ==========================================
# 7. HÀM CÀI ĐẶT SCRIPT GITHUB
# ==========================================

install_script() {
    local name="$1"
    local url="$2"
    local file="$TMP_DIR/installer.sh"

    rm -f "$file"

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

    chmod +x "$file"
    bash "$file" >> "$LOG_FILE" 2>&1
}

# ==========================================
# 8. BẢNG ĐIỀU KHIỂN CÀI ĐẶT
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
            TARGET="$CHROME_ID"
            TYPE="deb"
            ;;
        coccoc)
            NAME="Cốc Cốc"
            TARGET="$COCCOC_ID"
            TYPE="deb"
            ;;
        edge)
            NAME="Microsoft Edge"
            TARGET="$EDGE_ID"
            TYPE="deb"
            ;;
        vdkey)
            NAME="VDKey"
            TARGET="$VDKEY_URL"
            TYPE="script"
            ;;
        fviewer)
            NAME="Fviewer (UltraViewer)"
            TARGET="$FVIEWER_URL"
            TYPE="script"
            ;;
        fzalo)
            NAME="Fzalo"
            TARGET="$FZALO_URL"
            TYPE="script"
            ;;
        artcraft)
            NAME="Artcraft (các loại)"
            TARGET="$ARTCRAFT_ID"
            TYPE="deb"
            ;;
        *)
            continue
            ;;
    esac

    echo "$PERCENT" >&3
    echo "# Kiểm tra: $NAME" >&3
    echo "===== $NAME =====" >> "$LOG_FILE"

    if is_app_installed "$APP"; then
        echo "ĐÃ CÓ SẴN: $NAME - bỏ qua, không chạy cài đặt." >> "$LOG_FILE"
        SUCCESS+=("$NAME (đã có sẵn, bỏ qua)")
        echo "$(( (i+1) * 100 / TOTAL ))" >&3
        continue
    fi

    echo "# Đang cài đặt: $NAME" >&3

    if [[ "$TYPE" == "deb" ]]; then
        install_deb "$NAME" "$TARGET"
        STATUS=$?
    else
        install_script "$NAME" "$TARGET"
        STATUS=$?
    fi

    if [[ $STATUS -eq 0 ]]; then
        SUCCESS+=("$NAME")
        echo "THÀNH CÔNG: $NAME" >> "$LOG_FILE"
    elif [[ $STATUS -eq 2 ]]; then
        SUCCESS+=("$NAME (đã có sẵn, bỏ qua)")
        echo "ĐÃ CÓ SẴN: $NAME - bỏ qua." >> "$LOG_FILE"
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
# 9. TỔNG KẾT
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

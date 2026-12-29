#!/usr/bin/env bash
set -euo pipefail

CFG="$HOME/.config/ibus-bamboo/ibus-bamboo.config.json"
DEFAULT_MODE=6

# Kiểm tra các công cụ cơ bản
command -v python3 >/dev/null 2>&1 || { echo "Lỗi: Chưa cài python3."; exit 1; }

# Hàm kiểm tra app có tồn tại (hỗ trợ cả bản cài thường, Flatpak và Snap)
has_bin_or_pkg() {
  local bins="$1"
  local flatpak_id="$2"
  for b in $bins; do
    if command -v "$b" >/dev/null 2>&1; then
      return 0
    fi
  done
  if [[ -n "$flatpak_id" ]] && command -v flatpak >/dev/null 2>&1; then
    if flatpak list --app 2>/dev/null | grep -qi "$flatpak_id"; then
      return 0
    fi
  fi
  return 1
}

# Khai báo danh sách ứng dụng và các WM_CLASS phổ biến trong ibus-bamboo
# Định dạng: Tên hiển thị | các lệnh binary | flatpak_id | các WM_CLASS (ngăn cách bởi dấu phẩy)
APPS=(
  "LibreOffice|libreoffice soffice|org.libreoffice.LibreOffice|libreoffice:Libreoffice,libreoffice-writer:Libreoffice,libreoffice-calc:Libreoffice,libreoffice-impress:Libreoffice,soffice:Soffice"
  "WPS Office|wps et wpp|com.wps.Office|wps:wps,et:et,wpp:wpp,wpsoffice:wpsoffice"
  "OnlyOffice|onlyoffice-desktopeditors|org.onlyoffice.desktopeditors|DesktopEditors:DesktopEditors,onlyoffice-desktopeditors:DesktopEditors"
  "Google Chrome|google-chrome google-chrome-stable|com.google.Chrome|google-chrome:Google-chrome"
  "Cốc Cốc|coccoc-browser coccoc-browser-stable||coccoc-browser:Coccoc-browser,coccoc:Coccoc"
  "Firefox|firefox|org.mozilla.firefox|firefox:firefox,Navigator:firefox,firefox:Firefox"
  "Microsoft Edge|microsoft-edge microsoft-edge-stable|com.microsoft.Edge|microsoft-edge:Microsoft-edge"
)

# Đọc InputModeMapping hiện tại từ config JSON
read_current_mode() {
  local wm_first="$1"
  python3 - "$CFG" "$wm_first" <<'PY'
import json, sys, os
cfg, key = sys.argv[1], sys.argv[2]
if not os.path.exists(cfg):
    print("-")
    raise SystemExit
try:
    with open(cfg, "r", encoding="utf-8") as f:
        data = json.load(f)
    val = data.get("InputModeMapping", {}).get(key, "-")
    print(val)
except Exception:
    print("?")
PY
}

echo "================================================================"
echo "  CẤU HÌNH MẶC ĐỊNH IBUS-BAMBOO (MỤC $DEFAULT_MODE)"
echo "================================================================"
printf "%-4s %-18s %-14s %-12s\n" "STT" "Ứng dụng" "Trạng thái" "Mode hiện tại"
echo "----------------------------------------------------------------"

INSTALLED_INDICES=()
for i in "${!APPS[@]}"; do
  IFS='|' read -r name bins fpid classes <<< "${APPS[$i]}"
  first_class="${classes%%,*}"
  cur_mode="$(read_current_mode "$first_class")"
  if has_bin_or_pkg "$bins" "$fpid"; then
    status="Đã cài"
    INSTALLED_INDICES+=("$((i+1))")
  else
    status="Chưa cài"
  fi
  printf "%-4s %-18s %-14s %-12s\n" "$((i+1))." "$name" "$status" "$cur_mode"
done

echo "----------------------------------------------------------------"
echo "Tùy chọn nhập:"
echo "  - Nhập số (cách nhau dấu cách), ví dụ: 2 4 5"
echo "  - Nhập 'a' để chọn tất cả ứng dụng ĐÃ CÀI"
echo "  - Nhập 'all' để gán sẵn cho TẤT CẢ 7 ứng dụng (kể cả chưa cài)"
echo "  - Nhập 'q' để thoát"
echo ""
read -r -p "Chọn ứng dụng cần áp dụng: " CHOICE

if [[ "$CHOICE" == "q" || "$CHOICE" == "Q" || -z "$CHOICE" ]]; then
  echo "Đã hủy, không thay đổi cấu hình."
  exit 0
fi

read -r -p "Nhập số mục mode muốn gán [mặc định $DEFAULT_MODE]: " MODE_INPUT
TARGET_MODE="${MODE_INPUT:-$DEFAULT_MODE}"

if ! [[ "$TARGET_MODE" =~ ^[0-9]+$ ]]; then
  echo "Lỗi: Số mode phải là số nguyên (ví dụ 6)."
  exit 1
fi

# Xác định danh sách chỉ số cần áp dụng
SELECTED=()
if [[ "$CHOICE" == "a" || "$CHOICE" == "A" ]]; then
  if [[ ${#INSTALLED_INDICES[@]} -eq 0 ]]; then
    echo "Không phát hiện ứng dụng nào đã cài. Thoát."
    exit 0
  fi
  SELECTED=("${INSTALLED_INDICES[@]}")
elif [[ "$CHOICE" == "all" || "$CHOICE" == "ALL" ]]; then
  for i in "${!APPS[@]}"; do
    SELECTED+=("$((i+1))")
  done
else
  for token in $CHOICE; do
    if [[ "$token" =~ ^[0-9]+$ ]] && (( token >= 1 && token <= ${#APPS[@]} )); then
      SELECTED+=("$token")
    else
      echo "Bỏ qua lựa chọn không hợp lệ: $token"
    fi
  done
fi

if [[ ${#SELECTED[@]} -eq 0 ]]; then
  echo "Không có ứng dụng hợp lệ nào được chọn."
  exit 0
fi

# Sao lưu file cấu hình cũ nếu tồn tại
mkdir -p "$(dirname "$CFG")"
if [[ -f "$CFG" ]]; then
  BAK="$CFG.bak.$(date +%Y%m%d%H%M%S)"
  cp "$CFG" "$BAK"
  echo "Đã sao lưu cấu hình cũ tại: $BAK"
fi

# Gom các WM_CLASS cần cập nhật
CLASSES_TO_SET=""
APPLIED_NAMES=""
for idx in "${SELECTED[@]}"; do
  IFS='|' read -r name _ _ classes <<< "${APPS[$((idx-1))]}"
  APPLIED_NAMES+="$name, "
  if [[ -n "$CLASSES_TO_SET" ]]; then
    CLASSES_TO_SET+=",$classes"
  else
    CLASSES_TO_SET="$classes"
  fi
done

# Ghi vào ibus-bamboo.config.json
python3 - "$CFG" "$TARGET_MODE" "$CLASSES_TO_SET" <<'PY'
import json, sys, os

cfg_path = sys.argv[1]
mode = int(sys.argv[2])
classes = [c.strip() for c in sys.argv[3].split(",") if c.strip()]

data = {}
if os.path.exists(cfg_path):
    with open(cfg_path, "r", encoding="utf-8") as f:
        try:
            data = json.load(f)
        except json.JSONDecodeError:
            data = {}

mapping = data.get("InputModeMapping")
if not isinstance(mapping, dict):
    mapping = {}

for cls in classes:
    mapping[cls] = mode

data["InputModeMapping"] = mapping

with open(cfg_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY

# Khởi động lại IBus
if command -v ibus >/dev/null 2>&1; then
  ibus restart
fi

echo "----------------------------------------------------------------"
echo "Hoàn tất! Đã gán mode $TARGET_MODE cho: ${APPLIED_NAMES%, }"
echo "File cấu hình: $CFG"

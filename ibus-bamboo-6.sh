#!/usr/bin/env bash
set -euo pipefail

# Xác định đúng user và HOME khi chạy bằng sudo
TARGET_USER="${SUDO_USER:-$USER}"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
if [[ -z "${TARGET_HOME:-}" ]]; then
  TARGET_HOME="${HOME:-/home/$TARGET_USER}"
fi

CFG="$TARGET_HOME/.config/ibus-bamboo/ibus-bamboo.config.json"
DEFAULT_MODE=6

command -v python3 >/dev/null 2>&1 || { echo "Lỗi: Chưa cài python3."; exit 1; }
command -v ibus >/dev/null 2>&1 || { echo "Lỗi: Chưa cài ibus."; exit 1; }

# Chạy lệnh ibus dưới quyền user desktop (tránh lỗi DBus khi chạy sudo)
run_as_user() {
  if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
    sudo -u "$SUDO_USER" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$SUDO_USER")/bus" "$@"
  else
    "$@"
  fi
}

# 1. Tự động phát hiện engine ibus-bamboo đang dùng & có trên máy
CURRENT_ENGINE="$(run_as_user ibus engine 2>/dev/null | tr -d '[:space:]' || true)"
AVAILABLE_BAMBOO="$(run_as_user ibus list-engine 2>/dev/null | awk '/[Bb]amboo/ {print $1}' | sort -u || true)"

DETECTED_ENGINE=""
if [[ "$CURRENT_ENGINE" =~ [Bb]amboo ]]; then
  DETECTED_ENGINE="$CURRENT_ENGINE"
elif [[ -n "$AVAILABLE_BAMBOO" ]]; then
  # Ưu tiên giữ BambooUs nếu chỉ có mỗi bản layout US, ngược lại lấy Bamboo đầu tiên
  if echo "$AVAILABLE_BAMBOO" | grep -qx "Bamboo"; then
    DETECTED_ENGINE="Bamboo"
  else
    DETECTED_ENGINE="$(echo "$AVAILABLE_BAMBOO" | head -n1)"
  fi
fi

# Nhãn hiển thị dễ đọc
engine_label() {
  case "$1" in
    BambooUs|Bamboo::Us|bamboo-us) echo "ibus-bamboo (layout US) [$1]" ;;
    Bamboo|bamboo) echo "ibus-bamboo [$1]" ;;
    "") echo "Chưa phát hiện engine Bamboo" ;;
    *) echo "ibus-bamboo [$1]" ;;
  esac
}

echo "================================================================"
echo "  KIỂM TRA ENGINE IBUS-BAMBOO (User: $TARGET_USER)"
echo "================================================================"
echo "  Engine đang bật hiện tại : ${CURRENT_ENGINE:-không rõ}"
if [[ -n "$AVAILABLE_BAMBOO" ]]; then
  echo "  Các bản Bamboo trên máy  : $(echo "$AVAILABLE_BAMBOO" | tr '\n' ' ')"
else
  echo "  Các bản Bamboo trên máy  : (không tìm thấy)"
fi
echo "  Sẽ áp dụng cho           : $(engine_label "$DETECTED_ENGINE")"

# Nếu máy có cả 2 bản Bamboo và BambooUs thì cho phép chọn nhanh
if [[ $(echo "$AVAILABLE_BAMBOO" | wc -l) -gt 1 ]]; then
  echo ""
  echo "Phát hiện nhiều bản ibus-bamboo trên máy:"
  mapfile -t ENGINE_ARR <<< "$AVAILABLE_BAMBOO"
  for i in "${!ENGINE_ARR[@]}"; do
    printf "  %d) %s\n" "$((i+1))" "$(engine_label "${ENGINE_ARR[$i]}")"
  done
  read -r -p "Chọn bản muốn đặt mặc định [Enter = giữ $(engine_label "$DETECTED_ENGINE")]: " ENG_PICK
  if [[ "$ENG_PICK" =~ ^[0-9]+$ ]] && (( ENG_PICK >= 1 && ENG_PICK <= ${#ENGINE_ARR[@]} )); then
    DETECTED_ENGINE="${ENGINE_ARR[$((ENG_PICK-1))]}"
  fi
fi

# 2. Quét danh sách 7 ứng dụng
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

APPS=(
  "LibreOffice|libreoffice soffice|org.libreoffice.LibreOffice|libreoffice:Libreoffice,libreoffice-writer:Libreoffice,libreoffice-calc:Libreoffice,libreoffice-impress:Libreoffice,soffice:Soffice"
  "WPS Office|wps et wpp|com.wps.Office|wps:wps,et:et,wpp:wpp,wpsoffice:wpsoffice"
  "OnlyOffice|onlyoffice-desktopeditors|org.onlyoffice.desktopeditors|DesktopEditors:DesktopEditors,onlyoffice-desktopeditors:DesktopEditors"
  "Google Chrome|google-chrome google-chrome-stable|com.google.Chrome|google-chrome:Google-chrome"
  "Cốc Cốc|coccoc-browser coccoc-browser-stable||coccoc-browser:Coccoc-browser,coccoc:Coccoc"
  "Firefox|firefox|org.mozilla.firefox|firefox:firefox,Navigator:firefox,firefox:Firefox"
  "Microsoft Edge|microsoft-edge microsoft-edge-stable|com.microsoft.Edge|microsoft-edge:Microsoft-edge"
)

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

echo ""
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

# 3. Sao lưu & cập nhật file cấu hình JSON đúng quyền user
mkdir -p "$(dirname "$CFG")"
if [[ -f "$CFG" ]]; then
  BAK="$CFG.bak.$(date +%Y%m%d%H%M%S)"
  cp "$CFG" "$BAK"
  echo "Đã sao lưu cấu hình cũ tại: $BAK"
fi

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

if [[ "$EUID" -eq 0 && -n "${SUDO_USER:-}" ]]; then
  chown -R "$TARGET_USER:$TARGET_USER" "$(dirname "$CFG")"
fi

# 4. Khởi động lại IBus và kích hoạt lại đúng engine Bamboo đã phát hiện
run_as_user ibus restart || true
sleep 1
if [[ -n "$DETECTED_ENGINE" ]]; then
  run_as_user ibus engine "$DETECTED_ENGINE" || true
fi

echo "----------------------------------------------------------------"
echo "Hoàn tất!"
echo "  - Engine đã giữ/đặt : $(engine_label "$DETECTED_ENGINE")"
echo "  - Đã gán mode $TARGET_MODE cho : ${APPLIED_NAMES%, }"
echo "  - File cấu hình     : $CFG"

#!/usr/bin/env bash
set -euo pipefail

APP_RUN="${FZALO_APP_RUN:-/opt/fzalo/AppRun}"
DATA_DIR="${FZALO_DATA_DIR:-$HOME/.config/ZaloData}"
LOG_FILE="${FZALO_LOG_FILE:-/tmp/fzalo-261110.log}"
PURGE_BAK=false

for arg in "$@"; do
  case "$arg" in
    --purge-bak) PURGE_BAK=true ;;
  esac
done

if [ ! -x "$APP_RUN" ]; then
  echo "Không tìm thấy file thực thi có quyền chạy: $APP_RUN" >&2
  exit 1
fi

pkill -9 -f -i "fzalo\|zalo" 2>/dev/null || true

if [ -e "$DATA_DIR" ]; then
  bak_path="${DATA_DIR}.bak_$(date +%s)"
  mv "$DATA_DIR" "$bak_path"
  echo "Đã sao lưu dữ liệu cũ sang: $bak_path"
fi

if [ "$PURGE_BAK" = true ]; then
  rm -rf "${DATA_DIR}.bak_"*
  echo "Đã xóa toàn bộ bản sao lưu ${DATA_DIR}.bak_*"
fi

nohup "$APP_RUN" --password-store=basic >"$LOG_FILE" 2>&1 &
echo "Đã khởi chạy: $APP_RUN (log: $LOG_FILE)"

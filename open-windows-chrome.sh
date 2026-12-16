#!/usr/bin/env bash
set -euo pipefail
# Fix lỗi bấm "Show in folder" trên Google Chrome không mở cửa sổ thư mục (Kubuntu & Linux Mint)

echo "=== [1/4] XÁC ĐỊNH HỆ ĐIỀU HÀNH & TRÌNH QUẢN LÝ FILE MẶC ĐỊNH ==="
DESKTOP_FILE=""
if [[ -f /usr/share/applications/org.kde.dolphin.desktop ]]; then
    DESKTOP_FILE="org.kde.dolphin.desktop"
elif [[ -f /usr/share/applications/nemo.desktop ]]; then
    DESKTOP_FILE="nemo.desktop"
elif [[ -f /usr/share/applications/caja.desktop ]]; then
    DESKTOP_FILE="caja.desktop"
elif [[ -f /usr/share/applications/thunar.desktop ]]; then
    DESKTOP_FILE="thunar.desktop"#!/usr/bin/env bash
set -euo pipefail
# Fix lỗi bấm "Show in folder" trên Google Chrome không mở cửa sổ thư mục (Kubuntu & Linux Mint)

echo "=== [1/4] XÁC ĐỊNH HỆ ĐIỀU HÀNH & TRÌNH QUẢN LÝ FILE MẶC ĐỊNH ==="
DESKTOP_FILE=""
if [[ -f /usr/share/applications/org.kde.dolphin.desktop ]]; then
    DESKTOP_FILE="org.kde.dolphin.desktop"
elif [[ -f /usr/share/applications/nemo.desktop ]]; then
    DESKTOP_FILE="nemo.desktop"
elif [[ -f /usr/share/applications/caja.desktop ]]; then
    DESKTOP_FILE="caja.desktop"
elif [[ -f /usr/share/applications/thunar.desktop ]]; then
    DESKTOP_FILE="thunar.desktop"
fi

if [[ -z "$DESKTOP_FILE" ]]; then
    echo "LỖI: Không tìm thấy trình quản lý file (Dolphin/Nemo/Caja/Thunar) trên máy."
    exit 1
fi
echo "-> Trình quản lý file áp dụng: $DESKTOP_FILE"

echo "=== [2/4] XÁC ĐỊNH TÀI KHOẢN NGƯỜI DÙNG ==="
LOGIN_USER=$(logname 2>/dev/null || true)
SESSION_USER=""
if command -v loginctl >/dev/null 2>&1; then
    SESSION_USER=$(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $3}' | grep -v '^root$' | head -n 1 || true)
fi
WHO_USER=$(who 2>/dev/null | awk '{print $1}' | grep -v '^root$' | head -n 1 || true)

ACTUAL_USER="${SUDO_USER:-${USER:-}}"
if [[ -z "$ACTUAL_USER" || "$ACTUAL_USER" == "root" ]]; then
    ACTUAL_USER="${LOGIN_USER:-${SESSION_USER:-$WHO_USER}}"
fi

target_users=()
[[ -n "$ACTUAL_USER" && "$ACTUAL_USER" != "root" ]] && target_users+=("$ACTUAL_USER")
for candidate in it fhs long nhanvien; do
    if id "$candidate" >/dev/null 2>&1; then
        target_users+=("$candidate")
    fi
done
mapfile -t unique_users < <(printf '%s\n' "${target_users[@]}" | awk '!seen[$0]++')

if [[ ${#unique_users[@]} -eq 0 ]]; then
    echo "LỖI: Không tìm thấy tài khoản người dùng hợp lệ."
    exit 1
fi
echo "-> Tài khoản áp dụng: ${unique_users[*]}"

echo "=== [3/4] ĐẶT MẶC ĐỊNH INODE/DIRECTORY & CẬP NHẬT MIME CACHE ==="
for u in "${unique_users[@]}"; do
    u_uid=$(id -u "$u")
    u_home=$(getent passwd "$u" | cut -d: -f6)
    [[ -n "$u_home" && -d "$u_home" ]] || continue

    sudo -u "$u" mkdir -p "$u_home/.config" "$u_home/.local/share/applications" </dev/null

    # 1. Gán mặc định inode/directory qua xdg-mime
    sudo -u "$u" env HOME="$u_home" XDG_CONFIG_HOME="$u_home/.config" XDG_DATA_HOME="$u_home/.local/share" \
        xdg-mime default "$DESKTOP_FILE" inode/directory </dev/null >/dev/null 2>&1 || true

    # 2. Ghi trực tiếp vào ~/.config/mimeapps.list để chắc chắn không bị ứng dụng khác ghi đè
    sudo python3 - "$u_home/.config/mimeapps.list" "$DESKTOP_FILE" <<'PY'
import configparser, os, sys

path, desktop = sys.argv[1], sys.argv[2]
cfg = configparser.RawConfigParser()
cfg.optionxform = str

if os.path.exists(path):
    cfg.read(path, encoding="utf-8")

for section in ("Default Applications", "Added Associations"):
    if not cfg.has_section(section):
        cfg.add_section(section)

cfg.set("Default Applications", "inode/directory", desktop)
existing = cfg.get("Added Associations", "inode/directory", fallback="")
items = [x.strip() for x in existing.split(";") if x.strip()]
if desktop not in items:
    items.insert(0, desktop)
cfg.set("Added Associations", "inode/directory", ";".join(items) + ";")

with open(path, "w", encoding="utf-8") as f:
    cfg.write(f, space_around_delimiters=False)
PY
    sudo chown "$u:$u" "$u_home/.config/mimeapps.list"

    # 3. Làm mới desktop database & KDE Sycoca cache (nếu là Kubuntu)
    sudo -u "$u" update-desktop-database "$u_home/.local/share/applications" </dev/null >/dev/null 2>&1 || true
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
        sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${u_uid}" kbuildsycoca6 --noincremental </dev/null >/dev/null 2>&1 || true
    elif command -v kbuildsycoca5 >/dev/null 2>&1; then
        sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${u_uid}" kbuildsycoca5 --noincremental </dev/null >/dev/null 2>&1 || true
    fi

    echo "  - Đã cấu hình mở thư mục ($DESKTOP_FILE) cho user: $u"
done

echo "=== [4/4] CẬP NHẬT DATABASE HỆ THỐNG ==="
sudo update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
sudo update-mime-database /usr/share/mime >/dev/null 2>&1 || true

echo "=== HOÀN TẤT! BẤM 'SHOW IN FOLDER' TRÊN CHROME ĐỂ KIỂM TRA ==="
fi

if [[ -z "$DESKTOP_FILE" ]]; then
    echo "LỖI: Không tìm thấy trình quản lý file (Dolphin/Nemo/Caja/Thunar) trên máy."
    exit 1
fi
echo "-> Trình quản lý file áp dụng: $DESKTOP_FILE"

echo "=== [2/4] XÁC ĐỊNH TÀI KHOẢN NGƯỜI DÙNG ==="
LOGIN_USER=$(logname 2>/dev/null || true)
SESSION_USER=""
if command -v loginctl >/dev/null 2>&1; then
    SESSION_USER=$(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $3}' | grep -v '^root$' | head -n 1 || true)
fi
WHO_USER=$(who 2>/dev/null | awk '{print $1}' | grep -v '^root$' | head -n 1 || true)

ACTUAL_USER="${SUDO_USER:-${USER:-}}"
if [[ -z "$ACTUAL_USER" || "$ACTUAL_USER" == "root" ]]; then
    ACTUAL_USER="${LOGIN_USER:-${SESSION_USER:-$WHO_USER}}"
fi

target_users=()
[[ -n "$ACTUAL_USER" && "$ACTUAL_USER" != "root" ]] && target_users+=("$ACTUAL_USER")
for candidate in it fhs long nhanvien; do
    if id "$candidate" >/dev/null 2>&1; then
        target_users+=("$candidate")
    fi
done
mapfile -t unique_users < <(printf '%s\n' "${target_users[@]}" | awk '!seen[$0]++')

if [[ ${#unique_users[@]} -eq 0 ]]; then
    echo "LỖI: Không tìm thấy tài khoản người dùng hợp lệ."
    exit 1
fi
echo "-> Tài khoản áp dụng: ${unique_users[*]}"

echo "=== [3/4] ĐẶT MẶC ĐỊNH INODE/DIRECTORY & CẬP NHẬT MIME CACHE ==="
for u in "${unique_users[@]}"; do
    u_uid=$(id -u "$u")
    u_home=$(getent passwd "$u" | cut -d: -f6)
    [[ -n "$u_home" && -d "$u_home" ]] || continue

    sudo -u "$u" mkdir -p "$u_home/.config" "$u_home/.local/share/applications" </dev/null

    # 1. Gán mặc định inode/directory qua xdg-mime
    sudo -u "$u" env HOME="$u_home" XDG_CONFIG_HOME="$u_home/.config" XDG_DATA_HOME="$u_home/.local/share" \
        xdg-mime default "$DESKTOP_FILE" inode/directory </dev/null >/dev/null 2>&1 || true

    # 2. Ghi trực tiếp vào ~/.config/mimeapps.list để chắc chắn không bị ứng dụng khác ghi đè
    sudo python3 - "$u_home/.config/mimeapps.list" "$DESKTOP_FILE" <<'PY'
import configparser, os, sys

path, desktop = sys.argv[1], sys.argv[2]
cfg = configparser.RawConfigParser()
cfg.optionxform = str

if os.path.exists(path):
    cfg.read(path, encoding="utf-8")

for section in ("Default Applications", "Added Associations"):
    if not cfg.has_section(section):
        cfg.add_section(section)

cfg.set("Default Applications", "inode/directory", desktop)
existing = cfg.get("Added Associations", "inode/directory", fallback="")
items = [x.strip() for x in existing.split(";") if x.strip()]
if desktop not in items:
    items.insert(0, desktop)
cfg.set("Added Associations", "inode/directory", ";".join(items) + ";")

with open(path, "w", encoding="utf-8") as f:
    cfg.write(f, space_around_delimiters=False)
PY
    sudo chown "$u:$u" "$u_home/.config/mimeapps.list"

    # 3. Làm mới desktop database & KDE Sycoca cache (nếu là Kubuntu)
    sudo -u "$u" update-desktop-database "$u_home/.local/share/applications" </dev/null >/dev/null 2>&1 || true
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
        sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${u_uid}" kbuildsycoca6 --noincremental </dev/null >/dev/null 2>&1 || true
    elif command -v kbuildsycoca5 >/dev/null 2>&1; then
        sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${u_uid}" kbuildsycoca5 --noincremental </dev/null >/dev/null 2>&1 || true
    fi

    echo "  - Đã cấu hình mở thư mục ($DESKTOP_FILE) cho user: $u"
done

echo "=== [4/4] CẬP NHẬT DATABASE HỆ THỐNG ==="
sudo update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
sudo update-mime-database /usr/share/mime >/dev/null 2>&1 || true

echo "=== HOÀN TẤT! BẤM 'SHOW IN FOLDER' TRÊN CHROME ĐỂ KIỂM TRA ==="

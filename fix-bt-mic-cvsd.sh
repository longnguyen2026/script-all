#!/usr/bin/env bash
# fix-bt-mic-cvsd.sh — Tắt codec mSBC (hay gây câm mic trên chip Bluetooth Intel)
# để PipeWire/WirePlumber tự chuyển thẳng sang CVSD khi gọi Fzalo/Meet/Zoom,
# vẫn giữ A2DP chất lượng cao khi nghe nhạc.
#
# Tương thích:
#   - Kubuntu 24.04 / 24.10 / 25.x / 26.x (WirePlumber 0.4.x & 0.5.x)
#   - Linux Mint 22 / 22.1 / 22.2 / 22.3 (WirePlumber 0.4.x) và Mint 23+ (0.5.x)
#   - Ubuntu / Debian / Fedora / Arch dùng PipeWire + WirePlumber
#
# Cách dùng:
#   ./fix-bt-mic-cvsd.sh          # Áp dụng fix (tắt mSBC, ưu tiên CVSD khi gọi)
#   ./fix-bt-mic-cvsd.sh --undo   # Hoàn tác về mặc định ban đầu

set -euo pipefail

CONF_05="$HOME/.config/wireplumber/wireplumber.conf.d/51-bt-no-msbc.conf"
CONF_04="$HOME/.config/wireplumber/bluetooth.lua.d/51-bt-no-msbc.lua"

restart_audio() {
  echo "[*] Khởi động lại WirePlumber & PipeWire..."
  systemctl --user restart wireplumber pipewire pipewire-pulse
  sleep 2
}

reconnect_bt_audio() {
  if ! command -v bluetoothctl >/dev/null 2>&1 || ! command -v pactl >/dev/null 2>&1; then
    echo "[!] Vui lòng ngắt kết nối rồi kết nối lại tai nghe Bluetooth 1 lần để áp dụng."
    return
  fi
  mapfile -t MACS < <(
    pactl list cards short 2>/dev/null \
      | awk '/bluez_card\./ { sub(/^bluez_card\./, "", $2); gsub(/_/, ":", $2); print $2 }' || true
  )
  if [ "${#MACS[@]}" -eq 0 ]; then
    echo "[!] Chưa thấy tai nghe Bluetooth nào đang kết nối. Khi kết nối lại sẽ tự áp dụng."
    return
  fi
  for mac in "${MACS[@]}"; do
    echo "[*] Đang kết nối lại tai nghe Bluetooth $mac..."
    bluetoothctl disconnect "$mac" >/dev/null 2>&1 || true
    sleep 2
    bluetoothctl connect "$mac" >/dev/null 2>&1 || true
    sleep 3
  done
}

if [ "${1:-}" = "--undo" ] || [ "${1:-}" = "--revert" ]; then
  echo "[*] Đang hoàn tác cấu hình tắt mSBC..."
  rm -f "$CONF_05" "$CONF_04"
  restart_audio
  reconnect_bt_audio
  echo "[OK] Đã khôi phục mặc định ban đầu."
  exit 0
fi

if ! command -v wireplumber >/dev/null 2>&1; then
  echo "[!] Máy này không dùng WirePlumber (ví dụ Linux Mint 21.x dùng PulseAudio thuần)."
  echo "    Không cần áp dụng bản vá mSBC này."
  exit 0
fi

WP_VER=$(wireplumber --version 2>/dev/null | awk '/Linked with/ {print $NF}' | head -n 1)
echo "[*] Phát hiện WirePlumber phiên bản: ${WP_VER:-không rõ}"

# Xóa file cũ khác phiên bản để tránh xung đột
rm -f "$CONF_05" "$CONF_04"

if [[ "${WP_VER:-}" == 0.4.* ]]; then
  echo "[*] Ghi cấu hình Lua cho WirePlumber 0.4.x (Linux Mint 22.x / Kubuntu 24.04)..."
  mkdir -p "$(dirname "$CONF_04")"
  cat > "$CONF_04" <<'EOF'
-- Tắt mSBC (hay gây câm mic Bluetooth) -> tự chọn CVSD khi gọi, giữ A2DP khi nghe nhạc
bluez_monitor.properties["bluez5.enable-msbc"] = false
bluez_monitor.properties["bluez5.codecs"] = "[ sbc sbc_xq aac ldac aptx aptx_hd cvsd ]"
EOF
  echo "    Đã tạo: $CONF_04"
else
  echo "[*] Ghi cấu hình SPA-JSON cho WirePlumber 0.5.x (Kubuntu 24.10–26.x / Mint 23+)..."
  mkdir -p "$(dirname "$CONF_05")"
  cat > "$CONF_05" <<'EOF'
# Tắt mSBC (hay gây câm mic Bluetooth) -> tự chọn CVSD khi gọi, giữ A2DP khi nghe nhạc
monitor.bluez.properties = {
  bluez5.enable-msbc = false
  bluez5.codecs = [ sbc sbc_xq aac ldac aptx aptx_hd cvsd ]
}
EOF
  echo "    Đã tạo: $CONF_05"
fi

# Đảm bảo tính năng tự chuyển sang headset (nay chỉ còn CVSD) đang bật
if command -v wpctl >/dev/null 2>&1; then
  wpctl settings --save bluetooth.autoswitch-to-headset-profile true >/dev/null 2>&1 || true
fi

restart_audio
reconnect_bt_audio

echo ""
echo "=== KIỂM TRA PROFILE BLUETOOTH HIỆN TẠI ==="
if command -v pactl >/dev/null 2>&1; then
  BT_PROFILES=$(pactl list cards 2>/dev/null | awk '/Name: bluez_card/,/Active Profile:/' || true)
  if [ -n "$BT_PROFILES" ]; then
    echo "$BT_PROFILES" | grep -E "Name:|Profiles:|a2dp-sink|headset-head-unit|Active Profile:" || true
    if echo "$BT_PROFILES" | grep -qi "MSBC"; then
      echo ""
      echo "[CẢNH BÁO] Vẫn còn thấy MSBC — hãy tắt/bật lại Bluetooth 1 lần rồi kiểm tra lại."
    else
      echo ""
      echo "[OK] Đã tắt hẳn MSBC! Khi gọi điện hệ thống sẽ tự chọn CVSD, nghe nhạc vẫn dùng A2DP."
    fi
  else
    echo "(Chưa có tai nghe Bluetooth nào đang kết nối để hiển thị profile.)"
  fi
else
  echo "(Chưa cài pactl — cài thêm: sudo apt install -y pulseaudio-utils)"
fi

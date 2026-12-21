#!/usr/bin/env bash
# Script kiểm tra & fix lỗi báo ảo "encountered an error!" khi in từ WPS Office trên Linux Mint

# Đảm bảo chạy với quyền root
if [[ $EUID -ne 0 ]]; then
  echo -e "\033[1;31m[LỖI]\033[0m Vui lòng chạy script với quyền sudo."
  exit 1
fi

RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

print_header() {
  clear
  echo -e "${CYAN}============================================================${NC}"
  echo -e "${CYAN}   KIỂM TRA & FIX LỖI BÁO ẢO MÁY IN WPS OFFICE (LINUX MINT) ${NC}"
  echo -e "${CYAN}============================================================${NC}"
}

get_printer_info() {
  local p="$1"
  local uri alerts ppd_file driver state

  uri=$(lpstat -v "$p" 2>/dev/null | sed -E 's/^device for [^:]+: //')
  alerts=$(lpstat -l -p "$p" 2>/dev/null | awk -F'Alerts: ' '/Alerts:/ {print $2; exit}')
  [[ -z "$alerts" ]] && alerts="none"

  state=$(lpstat -p "$p" 2>/dev/null | head -n1)
  ppd_file="/etc/cups/ppd/${p}.ppd"
  if [[ -f "$ppd_file" ]]; then
    driver=$(grep -m1 '^\*NickName:' "$ppd_file" 2>/dev/null | cut -d'"' -f2)
    [[ -z "$driver" ]] && driver=$(grep -m1 '^\*ModelName:' "$ppd_file" 2>/dev/null | cut -d'"' -f2)
  else
    driver="Không tìm thấy PPD (Raw / Driverless)"
  fi

  echo -e "  ${CYAN}URI   :${NC} ${uri:-Không rõ}"
  echo -e "  ${CYAN}Driver:${NC} ${driver:-Không rõ}"

  if [[ "$alerts" != "none" ]]; then
    echo -e "  ${RED}Alerts:${NC} ${YELLOW}${alerts}${NC}  <-- Nguyên nhân WPS báo lỗi!"
  else
    echo -e "  ${GREEN}Alerts:${NC} none"
  fi

  if echo "$driver $uri" | grep -qiE "driverless|everywhere|implicitclass"; then
    echo -e "  ${YELLOW}Lưu ý :${NC} Đang dùng Driverless/IPP Everywhere (WPS thường bị trống Status/Type)"
  fi
}

select_printer() {
  mapfile -t PRINTERS < <(lpstat -p 2>/dev/null | awk '/^printer / {print $2}')

  if [[ ${#PRINTERS[@]} -eq 0 ]]; then
    echo -e "${RED}Không tìm thấy máy in nào được cài đặt trong CUPS.${NC}"
    exit 1
  fi

  echo -e "\n${YELLOW}Danh sách máy in hiện có trên máy:${NC}\n"
  local i=1
  for p in "${PRINTERS[@]}"; do
    echo -e "${GREEN}[$i] $p${NC}"
    get_printer_info "$p"
    echo "------------------------------------------------------------"
    ((i++))
  done

  local choice
  while true; do
    read -r -p "Nhập số thứ tự máy in cần xử lý (0 để thoát): " choice </dev/tty
    if [[ "$choice" == "0" ]]; then
      exit 0
    elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#PRINTERS[@]} )); then
      SELECTED_PRINTER="${PRINTERS[$((choice - 1))]}"
      break
    else
      echo -e "${RED}Lựa chọn không hợp lệ, vui lòng nhập lại.${NC}"
    fi
  done
}

fix_refresh_cups() {
  echo -e "\n${CYAN}[*] Đang làm mới trạng thái CUPS cho ${SELECTED_PRINTER}...${NC}"
  cupsenable "$SELECTED_PRINTER"
  cupsaccept "$SELECTED_PRINTER"
  systemctl restart cups
  sleep 2
  echo -e "${GREEN}[OK] Đã kích hoạt lại máy in và khởi động lại CUPS.${NC}"
  lpstat -p "$SELECTED_PRINTER"
}

fix_disable_snmp() {
  local current_uri new_uri
  current_uri=$(lpstat -v "$SELECTED_PRINTER" 2>/dev/null | sed -E 's/^device for [^:]+: //')

  if [[ ! "$current_uri" =~ ^(socket|lpd):// ]]; then
    echo -e "\n${YELLOW}[BỎ QUA] URI hiện tại là:${NC} $current_uri"
    echo -e "Tùy chọn ?snmp=false chỉ áp dụng cho máy in mạng dùng giao thức ${CYAN}socket://${NC} hoặc ${CYAN}lpd://${NC}."
    return
  fi

  if [[ "$current_uri" == *"snmp=false"* ]]; then
    echo -e "\n${GREEN}[INFO] Máy in này đã tắt SNMP sẵn rồi:${NC} $current_uri"
    return
  fi

  cp /etc/cups/printers.conf "/etc/cups/printers.conf.bak.$(date +%Y%m%d_%H%M%S)"
  if [[ "$current_uri" == *"?"* ]]; then
    new_uri="${current_uri}&snmp=false"
  else
    new_uri="${current_uri}?snmp=false"
  fi

  echo -e "\n${CYAN}[*] Đang cập nhật URI mới:${NC} $new_uri"
  lpadmin -p "$SELECTED_PRINTER" -v "$new_uri"
  systemctl restart cups
  sleep 2
  echo -e "${GREEN}[OK] Đã tắt SNMP cho ${SELECTED_PRINTER}. Hãy thử in lại từ WPS.${NC}"
}

fix_clear_jobs() {
  echo -e "\n${CYAN}[*] Đang xóa các lệnh in bị kẹt trong hàng đợi của ${SELECTED_PRINTER}...${NC}"
  cancel -a "$SELECTED_PRINTER" 2>/dev/null || true
  cupsenable "$SELECTED_PRINTER"
  cupsaccept "$SELECTED_PRINTER"
  echo -e "${GREEN}[OK] Đã dọn sạch hàng đợi in.${NC}"
}

test_print() {
  echo -e "\n${CYAN}[*] Đang gửi trang in thử (CUPS Test Page) tới ${SELECTED_PRINTER}...${NC}"
  if [[ -f /usr/share/cups/data/testprint ]]; then
    lp -d "$SELECTED_PRINTER" /usr/share/cups/data/testprint
    echo -e "${GREEN}[OK] Đã gửi lệnh in thử.${NC}"
  else
    echo "Test page from Linux Mint - $(date)" | lp -d "$SELECTED_PRINTER"
    echo -e "${GREEN}[OK] Đã gửi trang text in thử.${NC}"
  fi
}

# --- MAIN ---
print_header
select_printer

while true; do
  echo -e "\n${CYAN}=== ĐANG CHỌN MÁY IN: ${GREEN}${SELECTED_PRINTER}${CYAN} ===${NC}"
  get_printer_info "$SELECTED_PRINTER"
  echo -e "\nChọn thao tác xử lý:"
  echo "  1) Làm mới trạng thái & khởi động lại CUPS (Nhẹ nhất - nên thử trước)"
  echo "  2) Tắt truy vấn SNMP (?snmp=false) cho máy in mạng LAN (socket/lpd)"
  echo "  3) Xóa toàn bộ lệnh in bị kẹt trong hàng đợi"
  echo "  4) In 1 trang test để kiểm tra"
  echo "  5) Chọn lại máy in khác"
  echo "  0) Thoát"

  read -r -p "Nhập lựa chọn [0-5]: " action </dev/tty
  case "$action" in
    1) fix_refresh_cups ;;
    2) fix_disable_snmp ;;
    3) fix_clear_jobs ;;
    4) test_print ;;
    5) print_header; select_printer ;;
    0) echo "Đã thoát."; exit 0 ;;
    *) echo -e "${RED}Lựa chọn không hợp lệ.${NC}" ;;
  esac
done

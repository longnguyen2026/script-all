#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/local/sbin:/usr/sbin:/sbin:$PATH"

# Màu sắc hiển thị Terminal
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
CYAN='\033[1;36m'
NC='\033[0m'

# Xác định user thật để lưu & mở cửa sổ báo cáo đúng phiên desktop
if [ "$EUID" -eq 0 ]; then
    SUDO=""
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        REAL_USER="$SUDO_USER"
    else
        REAL_USER="root"
    fi
else
    SUDO="sudo"
    REAL_USER="$(id -un)"
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo -e "${RED}Lỗi: Thiếu python3. Hãy cài: sudo apt install python3${NC}"
    exit 1
fi

# Cấp quyền sudo một lần (tương thích cả chạy file trực tiếp lẫn bash <(curl ...))
if [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}[!] Cần quyền sudo để đọc S.M.A.R.T ổ cứng và log hệ thống...${NC}"
    sudo -v
fi

WORK_DIR=$(mktemp -d)
REPORT_FILE="/tmp/sysdiag-report-${REAL_USER}.html"
cleanup() {
    [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}   SYSDIAG 3D - CHẨN ĐOÁN Ổ CỨNG & LỖI TREO MÁY (LINUX)        ${NC}"
echo -e "${CYAN}================================================================${NC}"

# Kiểm tra & tự cài smartmontools nếu thiếu
if ! command -v smartctl >/dev/null 2>&1; then
    echo -e "${YELLOW} -> Chưa có smartmontools, đang cài đặt...${NC}"
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq smartmontools
fi

# Thu thập thông tin phần cứng & hệ điều hành
HOSTNAME_VAL="$(hostname 2>/dev/null || echo 'unknown')"
KERNEL_VAL="$(uname -r 2>/dev/null || echo 'unknown')"
OS_VAL="$(grep -m1 '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d= -f2- | tr -d '"' || echo 'Linux')"
CPU_VAL="$(lscpu 2>/dev/null | awk -F: '/Model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' || true)"
[ -z "$CPU_VAL" ] && CPU_VAL="$(grep -m1 '^model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2- | xargs || echo 'Không rõ CPU')"
UPTIME_VAL="$(uptime -p 2>/dev/null | sed 's/^up //' || echo 'N/A')"

printf '%s\n' "$HOSTNAME_VAL" > "$WORK_DIR/hostname.txt"
printf '%s\n' "$KERNEL_VAL" > "$WORK_DIR/kernel.txt"
printf '%s\n' "$OS_VAL" > "$WORK_DIR/os.txt"
printf '%s\n' "$CPU_VAL" > "$WORK_DIR/cpu.txt"
printf '%s\n' "$UPTIME_VAL" > "$WORK_DIR/uptime.txt"

echo -e "Máy: ${GREEN}${HOSTNAME_VAL}${NC} | OS: ${OS_VAL} | Kernel: ${KERNEL_VAL}"
echo -e "CPU: ${CPU_VAL} | Uptime: ${UPTIME_VAL}"
echo -e "${CYAN}[1/4] Đang quét danh sách ổ cứng & S.M.A.R.T...${NC}"

# Danh sách ổ cứng dạng JSON (an toàn với tên Model có dấu cách)
lsblk -d -J -o NAME,TYPE,SIZE,MODEL,ROTA,TRAN > "$WORK_DIR/lsblk.json" 2>/dev/null || echo '{"blockdevices":[]}' > "$WORK_DIR/lsblk.json"

mkdir -p "$WORK_DIR/smart"
DISK_NAMES=$(python3 - "$WORK_DIR/lsblk.json" <<'PY'
import json, re, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
    for d in data.get("blockdevices", []):
        name = str(d.get("name", ""))
        if d.get("type") == "disk" and not re.match(r"^(zram|loop|ram|sr)", name):
            print(name)
except Exception:
    pass
PY
)

for d in $DISK_NAMES; do
    DEV="/dev/$d"
    echo " -> Đọc S.M.A.R.T: $DEV"
    H_OUT=$($SUDO smartctl -H "$DEV" 2>&1 || true)
    A_OUT=$($SUDO smartctl -A "$DEV" 2>&1 || true)
    # Thử chế độ SAT nếu ổ SATA/USB không phản hồi ở chế độ tự động
    if ! printf '%s' "$H_OUT" | grep -qiE "overall-health|SMART Health Status"; then
        H_SAT=$($SUDO smartctl -d sat -H "$DEV" 2>&1 || true)
        A_SAT=$($SUDO smartctl -d sat -A "$DEV" 2>&1 || true)
        if printf '%s' "$H_SAT" | grep -qiE "overall-health|SMART Health Status"; then
            H_OUT="$H_SAT"
            A_OUT="$A_SAT"
        fi
    fi
    printf '%s\n' "$H_OUT" > "$WORK_DIR/smart/${d}.health"
    printf '%s\n' "$A_OUT" > "$WORK_DIR/smart/${d}.attr"
done

echo -e "${CYAN}[2/4] Đang kiểm tra RAM, Swap & dịch vụ bảo vệ...${NC}"
free -m > "$WORK_DIR/free.txt" 2>/dev/null || true
if systemctl is-active --quiet earlyoom 2>/dev/null; then
    echo "active" > "$WORK_DIR/earlyoom.txt"
else
    echo "inactive" > "$WORK_DIR/earlyoom.txt"
fi
[ -d /var/log/journal ] && echo "yes" > "$WORK_DIR/journal_persist.txt" || echo "no" > "$WORK_DIR/journal_persist.txt"
[ -e /opt/kingsoft/wps-office/office6/wpscloudsvr ] && echo "yes" > "$WORK_DIR/wps_bin.txt" || echo "no" > "$WORK_DIR/wps_bin.txt"
systemctl --failed --no-legend --plain > "$WORK_DIR/failed_units.txt" 2>/dev/null || true

echo -e "${CYAN}[3/4] Đang đọc cảm biến nhiệt độ hệ thống...${NC}"
: > "$WORK_DIR/temps.txt"
for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/temp" ] || continue
    RAW_T=$(cat "$z/temp" 2>/dev/null || echo "")
    LBL=$(cat "$z/type" 2>/dev/null || basename "$z")
    [ -n "$RAW_T" ] && printf '%s|%s\n' "$LBL" "$RAW_T" >> "$WORK_DIR/temps.txt"
done
for h in /sys/class/hwmon/hwmon*; do
    [ -d "$h" ] || continue
    HNAME=$(cat "$h/name" 2>/dev/null || basename "$h")
    for tf in "$h"/temp*_input; do
        [ -r "$tf" ] || continue
        RAW_T=$(cat "$tf" 2>/dev/null || echo "")
        LF="${tf%_input}_label"
        TLBL=$([ -r "$LF" ] && cat "$LF" 2>/dev/null || basename "$tf" _input)
        [ -n "$RAW_T" ] && printf '%s:%s|%s\n' "$HNAME" "$TLBL" "$RAW_T" >> "$WORK_DIR/temps.txt"
    done
done

echo -e "${CYAN}[4/4] Đang phân tích nhật ký treo máy & lỗi hệ thống...${NC}"
if $SUDO journalctl -b -1 -n 1 --no-pager >/dev/null 2>&1; then
    echo "yes" > "$WORK_DIR/has_prev.txt"
    $SUDO journalctl -b -1 --no-pager -n 25000 > "$WORK_DIR/prev_all.log" 2>/dev/null || true
    $SUDO journalctl -b -1 --no-pager -p 0..3 -n 5000 > "$WORK_DIR/prev_err.log" 2>/dev/null || true
else
    echo "no" > "$WORK_DIR/has_prev.txt"
    : > "$WORK_DIR/prev_all.log"
    : > "$WORK_DIR/prev_err.log"
fi
$SUDO journalctl -b 0 --no-pager -p 0..3 -n 3000 > "$WORK_DIR/curr_err.log" 2>/dev/null || true
$SUDO journalctl -b 0 --no-pager -n 12000 > "$WORK_DIR/curr_all.log" 2>/dev/null || true

# Phân tích dữ liệu + in Terminal + tạo báo cáo đồ họa 3D HTML
WORK_DIR="$WORK_DIR" REPORT_FILE="$REPORT_FILE" python3 - <<'PYEOF'
import collections
import datetime
import html
import json
import os
import pathlib
import re

wd = pathlib.Path(os.environ["WORK_DIR"])
report_file = os.environ["REPORT_FILE"]

def read_txt(path, default=""):
    try:
        return pathlib.Path(path).read_text(encoding="utf-8", errors="replace").strip()
    except Exception:
        return default

def first_int(text, default=0):
    if text is None:
        return default
    m = re.search(r"([0-9][0-9,]*)", str(text))
    if not m:
        return default
    try:
        return int(m.group(1).replace(",", ""))
    except ValueError:
        return default

def fmt_num(n):
    return f"{int(n):,}"

def fmt_pct(v):
    if 0 < v < 0.1:
        return f"{v:.2f}%"
    return f"{v:.1f}%"

hostname = read_txt(wd / "hostname.txt", "unknown")
kernel = read_txt(wd / "kernel.txt", "unknown")
os_name = read_txt(wd / "os.txt", "Linux")
cpu_name = read_txt(wd / "cpu.txt", "Không rõ CPU")
uptime_str = read_txt(wd / "uptime.txt", "N/A")
earlyoom_active = read_txt(wd / "earlyoom.txt") == "active"
journal_persist = read_txt(wd / "journal_persist.txt") == "yes"
has_wps_bin = read_txt(wd / "wps_bin.txt") == "yes"
has_prev = read_txt(wd / "has_prev.txt") == "yes"
failed_units = [ln.strip() for ln in read_txt(wd / "failed_units.txt").splitlines() if ln.strip()]
now_str = datetime.datetime.now().strftime("%d/%m/%Y %H:%M:%S")

issues = []     # {"cat": id, "sev": "crit"|"warn"|"info", "title": str}
advices = []    # {"cat": id, "text": str}
seen_adv = set()

def add_issue(cat, sev, title):
    issues.append({"cat": cat, "sev": sev, "title": title})

def add_advice(cat, text):
    if text not in seen_adv:
        seen_adv.add(text)
        advices.append({"cat": cat, "text": text})

score = 100
has_critical_disk = False

# ----------------- 1. PHÂN TÍCH Ổ CỨNG & S.M.A.R.T -----------------
disks = []
try:
    lsblk_data = json.loads(read_txt(wd / "lsblk.json", '{"blockdevices":[]}'))
except Exception:
    lsblk_data = {"blockdevices": []}

for b in lsblk_data.get("blockdevices", []):
    name = str(b.get("name", ""))
    if b.get("type") != "disk" or re.match(r"^(zram|loop|ram|sr)", name):
        continue
    dev = f"/dev/{name}"
    size = str(b.get("size") or "N/A").strip()
    model = str(b.get("model") or "Không rõ model").strip()
    tran = str(b.get("tran") or "").upper()
    rota = bool(b.get("rota"))
    is_nvme = name.startswith("nvme")
    disk_kind = "NVMe" if is_nvme else ("HDD" if rota else "SSD")
    if tran and tran not in disk_kind:
        disk_kind = f"{disk_kind}/{tran}"

    h_txt = read_txt(wd / "smart" / f"{name}.health")
    a_txt = read_txt(wd / "smart" / f"{name}.attr")

    m_h = re.search(r"(?:overall-health[^:]*|SMART Health Status)\s*:\s*([^\r\n]+)", h_txt, re.I)
    health_raw = m_h.group(1).strip() if m_h else "Không đọc được"
    h_upper = health_raw.upper()
    if "PASSED" in h_upper or h_upper == "OK":
        health_status = "ok"
        health_label = health_raw
    elif health_raw == "Không đọc được":
        health_status = "unknown"
        health_label = "Không đọc được"
    else:
        health_status = "fail"
        health_label = health_raw

    d_info = {
        "dev": dev,
        "name": name,
        "model": model,
        "size": size,
        "kind": disk_kind,
        "is_nvme": is_nvme,
        "health_label": health_label,
        "health_status": health_status,
        "bad_total": 0,
        "realloc": 0,
        "pending": 0,
        "uncorr": 0,
        "reported_uncorr": 0,
        "crc": 0,
        "spare": None,
        "spare_thresh": 10,
        "used": None,
        "err_log": 0,
        "unsafe_shutdowns": 0,
        "temp": None,
        "poh": None,
        "disk_score": 100,
    }

    if health_status == "fail":
        has_critical_disk = True
        score -= 50
        d_info["disk_score"] = 10
        add_issue("disk", "crit", f"Ổ cứng {dev} ({model}) báo trạng thái SMART: {health_label}.")
        add_advice("disk", f"Sao lưu dữ liệu trên {dev} ngay và thay ổ cứng mới.")
    elif health_status == "unknown":
        score -= 5
        d_info["disk_score"] = 75
        add_issue("disk", "info", f"Không đọc được trạng thái SMART trên {dev} ({model}) (có thể qua hộp USB hoặc quyền bị chặn).")

    if is_nvme:
        m = re.search(r"Media and Data Integrity Errors\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["bad_total"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Error Information Log Entries\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["err_log"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Available Spare\s*:\s*([0-9]+)\s*%", a_txt, re.I)
        d_info["spare"] = int(m.group(1)) if m else None
        m = re.search(r"Available Spare Threshold\s*:\s*([0-9]+)\s*%", a_txt, re.I)
        d_info["spare_thresh"] = int(m.group(1)) if m else 10
        m = re.search(r"Percentage Used\s*:\s*([0-9]+)\s*%", a_txt, re.I)
        d_info["used"] = int(m.group(1)) if m else None
        m = re.search(r"Unsafe Shutdowns\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["unsafe_shutdowns"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Power On Hours\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["poh"] = first_int(m.group(1)) if m else None
        m = re.search(r"Temperature\s*:\s*([0-9]+)\s*Celsius", a_txt, re.I)
        if m:
            tv = int(m.group(1))
            if 0 < tv < 120:
                d_info["temp"] = tv

        if d_info["bad_total"] > 0:
            has_critical_disk = True
            score -= min(40, 20 + d_info["bad_total"])
            d_info["disk_score"] = max(5, d_info["disk_score"] - min(60, 35 + d_info["bad_total"]))
            add_issue("disk", "crit", f"Ổ NVMe {dev} phát sinh {d_info['bad_total']:,} lỗi Media and Data Integrity Errors (bad block).")
            add_advice("disk", f"Sao lưu dữ liệu và theo dõi sát chỉ số Media Errors trên {dev}; nếu tiếp tục tăng nên thay ổ NVMe.")
        if d_info["spare"] is not None:
            if d_info["spare"] <= d_info["spare_thresh"]:
                score -= 20
                d_info["disk_score"] = max(10, d_info["disk_score"] - 35)
                add_issue("disk", "crit", f"Ổ NVMe {dev} còn vùng dự phòng rất thấp ({d_info['spare']}%, ngưỡng {d_info['spare_thresh']}%).")
                add_advice("disk", f"Lên kế hoạch thay thế ổ NVMe {dev} sớm.")
            elif d_info["spare"] < 25:
                score -= 8
                d_info["disk_score"] = max(20, d_info["disk_score"] - 15)
                add_issue("disk", "warn", f"Ổ NVMe {dev} có vùng dự phòng giảm còn {d_info['spare']}%.")
        if d_info["used"] is not None:
            if d_info["used"] >= 90:
                score -= 15
                d_info["disk_score"] = max(15, d_info["disk_score"] - 30)
                add_issue("disk", "warn", f"Ổ NVMe {dev} đã hao mòn {d_info['used']}% tuổi thọ thiết kế.")
                add_advice("disk", f"Sao lưu định kỳ và chuẩn bị thay {dev} do mức hao mòn đã cao.")
            elif d_info["used"] >= 75:
                score -= 7
                d_info["disk_score"] = max(30, d_info["disk_score"] - 15)
                add_issue("disk", "warn", f"Ổ NVMe {dev} đã hao mòn {d_info['used']}%.")
    else:
        for line in a_txt.splitlines():
            parts = line.split()
            if len(parts) < 10 or not parts[0].isdigit():
                continue
            aid = int(parts[0])
            aname = parts[1]
            raw_str = " ".join(parts[9:])
            if aid == 5 or aname == "Reallocated_Sector_Ct":
                d_info["realloc"] = first_int(raw_str)
            elif aid == 197 or aname == "Current_Pending_Sector":
                d_info["pending"] = first_int(raw_str)
            elif aid == 198 or aname == "Offline_Uncorrectable":
                d_info["uncorr"] = first_int(raw_str)
            elif aid == 187 or aname == "Reported_Uncorrect":
                d_info["reported_uncorr"] = first_int(raw_str)
            elif aid == 199 or aname == "UDMA_CRC_Error_Count":
                d_info["crc"] = first_int(raw_str)
            elif aid in (194, 190) or aname in ("Temperature_Celsius", "Airflow_Temperature_Cel"):
                tv = first_int(raw_str)
                if d_info["temp"] is None and 0 < tv < 120:
                    d_info["temp"] = tv
            elif aid == 9 or aname == "Power_On_Hours":
                d_info["poh"] = first_int(raw_str)

        d_info["bad_total"] = d_info["realloc"] + d_info["pending"] + d_info["uncorr"]
        if d_info["bad_total"] > 0:
            has_critical_disk = True
            score -= min(40, 20 + d_info["bad_total"])
            d_info["disk_score"] = max(5, d_info["disk_score"] - min(65, 35 + d_info["bad_total"]))
            add_issue(
                "disk",
                "crit",
                f"Ổ {dev} có {d_info['bad_total']:,} bad sector (Reallocated={d_info['realloc']}, Pending={d_info['pending']}, Uncorrectable={d_info['uncorr']}).",
            )
            add_advice("disk", f"Sao lưu dữ liệu trên {dev} và thay ổ mới để tránh treo máy khi đọc trúng vùng bad sector.")
        if d_info["reported_uncorr"] > 0:
            score -= 8
            d_info["disk_score"] = max(10, d_info["disk_score"] - 12)
            add_issue("disk", "warn", f"Ổ {dev} ghi nhận {d_info['reported_uncorr']:,} lỗi Reported_Uncorrect (ID 187).")
        if d_info["crc"] > 0:
            score -= 8
            d_info["disk_score"] = max(20, d_info["disk_score"] - 15)
            add_issue("disk", "warn", f"Ổ {dev} có {d_info['crc']:,} lỗi truyền tải UDMA CRC (thường do cáp SATA lỏng/hỏng).")
            add_advice("disk", f"Kiểm tra lại hoặc thay cáp SATA và vệ sinh cổng cắm trên mainboard cho ổ {dev}.")

    if d_info["temp"] is not None:
        if d_info["temp"] >= 65 and not is_nvme:
            add_issue("temp", "warn", f"Nhiệt độ ổ {dev} cao ({d_info['temp']}°C).")
        elif d_info["temp"] >= 75 and is_nvme:
            add_issue("temp", "warn", f"Nhiệt độ ổ NVMe {dev} cao ({d_info['temp']}°C).")

    disks.append(d_info)

# ----------------- 2. RAM & SWAP -----------------
ram_total = ram_used = ram_avail = swap_total = swap_used = 0
for line in read_txt(wd / "free.txt").splitlines():
    p = line.split()
    if line.startswith("Mem:") and len(p) >= 3:
        ram_total = first_int(p[1])
        ram_used = first_int(p[2])
        ram_avail = first_int(p[6]) if len(p) >= 7 else first_int(p[3])
    elif line.startswith("Swap:") and len(p) >= 3:
        swap_total = first_int(p[1])
        swap_used = first_int(p[2])

ram_pct = round(ram_used / ram_total * 100, 1) if ram_total else 0.0
swap_pct = round(swap_used / swap_total * 100, 1) if swap_total else 0.0

if swap_total == 0:
    score -= 10
    add_issue("ram", "warn", "Hệ thống chưa có Swap (0 MB), dễ đứng cứng khi hết RAM.")
    add_advice("ram", "Tạo /swapfile dung lượng 4GB–8GB để tránh treo máy đột ngột khi mở nhiều ứng dụng.")
elif swap_total < 4096 and ram_total <= 16384:
    score -= 6
    add_issue("ram", "warn", f"Dung lượng Swap thấp ({swap_total:,} MB), dễ gây đứng máy khi mở nhiều tab trình duyệt/ứng dụng.")
    add_advice("ram", "Tăng /swapfile lên 4GB–8GB và cân nhắc cài 'earlyoom' để tự giải phóng RAM trước khi treo.")

if not earlyoom_active:
    add_advice("ram", "Nên cài thêm 'sudo apt install earlyoom -y' để hạn chế tình trạng tràn RAM làm cứng chuột/bàn phím.")

# ----------------- 3. NHIỆT ĐỘ -----------------
temps = []
for line in read_txt(wd / "temps.txt").splitlines():
    if "|" not in line:
        continue
    lbl, raw_t = line.split("|", 1)
    try:
        val = int(raw_t.strip())
    except ValueError:
        continue
    if 0 < val < 150000:
        c = val / 1000.0
    elif 0 < val < 150:
        c = float(val)
    else:
        continue
    temps.append((lbl.strip(), round(c, 1)))

for d in disks:
    if d["temp"] is not None:
        temps.append((f"Disk {d['name']}", float(d["temp"])))

max_temp = max((t[1] for t in temps), default=0.0)
max_temp_src = max(temps, key=lambda x: x[1])[0] if temps else "N/A"
if max_temp >= 85:
    score -= 20
    add_issue("temp", "crit", f"Nhiệt độ hệ thống rất cao ({max_temp:.0f}°C tại {max_temp_src}), dễ gây sập nguồn hoặc treo CPU.")
    add_advice("temp", "Vệ sinh khe tản nhiệt, kiểm tra quạt CPU và thay keo tản nhiệt.")
elif max_temp >= 75:
    score -= 8
    add_issue("temp", "warn", f"Nhiệt độ hệ thống khá cao ({max_temp:.0f}°C tại {max_temp_src}).")
    add_advice("temp", "Theo dõi nhiệt độ khi chạy tải nặng và kiểm tra lưu thông gió/quạt tản nhiệt.")

# ----------------- 4. PHÂN TÍCH LOG HỆ THỐNG (-b -1 & -b 0) -----------------
PATTERNS = {
    "disk": re.compile(
        r"EXT4-fs error|BTRFS.*error|XFS.*error|FAT-fs.*error|Buffer I/O error|"
        r"I/O error,\s*dev|nvme.*timeout|nvme.*reset|ata\d+.*(?:failed command|hard resetting|exception|SRST failed)|"
        r"READ FPDMA QUEUED|blk_update_request:\s*I/O error|medium error|unrecovered read error",
        re.I,
    ),
    "ram": re.compile(r"Out of memory|oom-kill|invoked oom-killer|Killed process", re.I),
    "gpu": re.compile(r"GPU HANG|amdgpu.*ring.*timeout|i915.*GPU HANG|nouveau.*failed|NVRM:\s*Xid|drm:.*ERROR|gpu reset", re.I),
    "kernel": re.compile(r"Machine Check Exception|mce:\s*\[Hardware Error\]|Kernel panic|BUG:\s*soft lockup|BUG:\s*hard LOCKUP|Watchdog detected hard LOCKUP|Oops:", re.I),
    "crash": re.compile(r"dumped core|segfault at", re.I),
}

META = {
    "disk": ("Ổ cứng / I/O", "#ff4d6d"),
    "kernel": ("CPU / Kernel / MCE", "#ff6b35"),
    "gpu": ("GPU / Đồ họa", "#f472b6"),
    "ram": ("RAM / OOM Killer", "#a855f7"),
    "crash": ("Crash ứng dụng", "#facc15"),
    "shutdown": ("Tắt nóng bất thường", "#fb923c"),
    "other": ("Lỗi hệ thống khác", "#38bdf8"),
    "temp": ("Nhiệt độ cao", "#fb7185"),
}

counts_prev = collections.Counter()
counts_curr = collections.Counter()
sample_logs = []  # [{"src": "-b -1"|"-b 0", "cat": id, "line": str}]
seen_logs = set()
crash_procs = collections.Counter()
oom_killed_line = ""
abnormal_shutdown = False

def push_sample(src, cat, line):
    key = (src, cat, line[:140])
    if key in seen_logs:
        return
    if sum(1 for x in sample_logs if x["cat"] == cat) >= 12:
        return
    seen_logs.add(key)
    sample_logs.append({"src": src, "cat": cat, "line": line[:260]})

def scan_lines(lines, src_tag, counter, is_err_feed=False):
    global oom_killed_line
    for raw_ln in lines:
        ln = raw_ln.strip()
        if not ln:
            continue
        if "dev sr0" in ln:
            continue
        matched_cat = None
        for cat_id in ("kernel", "disk", "gpu", "ram", "crash"):
            if PATTERNS[cat_id].search(ln):
                matched_cat = cat_id
                break
        if matched_cat:
            if not is_err_feed:
                counter[matched_cat] += 1
            push_sample(src_tag, matched_cat, ln)
            if matched_cat == "ram" and "Killed process" in ln:
                oom_killed_line = ln
            if matched_cat == "crash" and not is_err_feed:
                mc = re.search(r"Process\s+\d+\s+\(([^)]+)\).*?dumped core", ln)
                if mc:
                    crash_procs[mc.group(1)] += 1
                else:
                    ms = re.search(r"\b([a-zA-Z0-9_.\-]+)\[\d+\]:\s*segfault at", ln)
                    if ms:
                        crash_procs[ms.group(1)] += 1
        elif is_err_feed:
            # Gom lỗi priority 0..3 khác không trùng 5 nhóm trên
            if "pam_systemd" not in ln and "Failed to open /dev/null" not in ln:
                counter["other"] += 1
                push_sample(src_tag, "other", ln)

prev_all = (wd / "prev_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
prev_err = (wd / "prev_err.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_all = (wd / "curr_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_err = (wd / "curr_err.log").read_text(encoding="utf-8", errors="replace").splitlines()

if has_prev:
    tail_txt = "\n".join(prev_all[-400:])
    if not re.search(r"Reached target (?:Shutdown|Reboot)|systemd-shutdown|Power down\.|Rebooting\.", tail_txt):
        abnormal_shutdown = True
        counts_prev["shutdown"] += 1
        score -= 15
        add_issue("shutdown", "crit", "Phiên trước (-b -1) kết thúc bất thường (có thể do treo cứng phải tắt nóng hoặc mất điện).")
    scan_lines(prev_all, "-b -1", counts_prev, is_err_feed=False)
    scan_lines(prev_err, "-b -1", counts_prev, is_err_feed=True)
else:
    add_issue("shutdown", "info", "Không tìm thấy nhật ký phiên trước (-b -1) (mới bật lưu log hoặc máy bị ngắt nguồn trước khi ghi).")

scan_lines(curr_all, "-b 0", counts_curr, is_err_feed=False)
scan_lines(curr_err, "-b 0", counts_curr, is_err_feed=True)

# Rút kết luận từ các nhóm log
has_nvme = any(d["is_nvme"] for d in disks)

if counts_prev["disk"] + counts_curr["disk"] > 0:
    score -= 20
    add_issue("disk", "crit", f"Phát hiện {counts_prev['disk'] + counts_curr['disk']} dòng lỗi đọc/ghi ổ cứng hoặc filesystem (EXT4/NVMe/ATA timeout).")
    if has_nvme:
        add_advice("disk", "Thêm tham số 'nvme_core.default_ps_max_latency_us=0' vào GRUB nếu SSD NVMe hay bị treo do chế độ ngủ sâu.")
    add_advice("disk", "Kiểm tra phân vùng hệ thống (chạy fsck từ Live USB hoặc 'sudo touch /forcefsck' rồi khởi động lại).")

if counts_prev["ram"] + counts_curr["ram"] > 0:
    score -= 20
    extra = f" ({oom_killed_line.split('Killed process', 1)[-1].strip()[:80]})" if oom_killed_line else ""
    add_issue("ram", "crit", f"Hệ thống ghi nhận {counts_prev['ram'] + counts_curr['ram']} sự kiện tràn RAM / OOM Killer{extra}.")
    add_advice("ram", "Tăng Swap lên 8GB, cài earlyoom và kiểm soát số tab trình duyệt mở đồng thời.")

if counts_prev["gpu"] + counts_curr["gpu"] > 0:
    score -= 15
    add_issue("gpu", "warn", f"Driver đồ họa (GPU) báo {counts_prev['gpu'] + counts_curr['gpu']} sự kiện treo/lỗi.")
    add_advice("gpu", "Tắt tăng tốc phần cứng (Hardware Acceleration) trên trình duyệt/Zalo và kiểm tra phiên bản Kernel/driver GPU.")

if counts_prev["kernel"] + counts_curr["kernel"] > 0:
    score -= 25
    add_issue("kernel", "crit", f"Phát hiện {counts_prev['kernel'] + counts_curr['kernel']} lỗi nghiêm trọng CPU/Phần cứng/Kernel (MCE, Lockup hoặc Panic).")
    add_advice("kernel", "Vệ sinh chân RAM, kiểm tra nguồn (PSU) và test RAM bằng MemTest86.")

if crash_procs:
    score -= min(12, 3 * len(crash_procs))
    for proc, cnt in crash_procs.most_common(6):
        add_issue("crash", "warn", f"Tiến trình '{proc}' bị crash/segfault {cnt} lần.")
        if proc == "wpscloudsvr" and has_wps_bin:
            add_advice("crash", "Nếu không dùng WPS Cloud, có thể vô hiệu hóa tiến trình wpscloudsvr: sudo chmod 000 /opt/kingsoft/wps-office/office6/wpscloudsvr")

if failed_units:
    score -= min(10, 4 * len(failed_units))
    names = ", ".join(u.split()[0] for u in failed_units[:4])
    add_issue("other", "warn", f"Có {len(failed_units)} dịch vụ systemd đang lỗi: {names}.")
    add_advice("other", "Xem chi tiết dịch vụ lỗi bằng: systemctl --failed && journalctl -u <ten-dich-vu> -b")

if not journal_persist:
    add_advice("other", "Bật lưu nhật ký bền vững để không mất log khi tắt nóng: sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald")

# Gom dữ liệu biểu đồ lỗi
err_items = []
for cat_id in ("disk", "kernel", "gpu", "ram", "crash", "shutdown", "other"):
    p_cnt = counts_prev[cat_id]
    c_cnt = counts_curr[cat_id]
    tot = p_cnt + c_cnt
    if tot > 0:
        label, color = META[cat_id]
        err_items.append({"id": cat_id, "name": label, "prev": p_cnt, "curr": c_cnt, "y": tot, "color": color})

# Thêm bad sector vật lý vào nhóm lỗi disk nếu log không có nhưng SMART có
bad_hw_total = sum(d["bad_total"] for d in disks)
if bad_hw_total > 0 and not any(x["id"] == "disk" for x in err_items):
    label, color = META["disk"]
    err_items.append({"id": "disk", "name": label, "prev": bad_hw_total, "curr": 0, "y": bad_hw_total, "color": color})

err_items.sort(key=lambda x: x["y"], reverse=True)
total_err_events = sum(x["y"] for x in err_items)
for x in err_items:
    x["pct"] = round(x["y"] / total_err_events * 100, 2) if total_err_events else 0.0

# Dữ liệu cột 3D sức khỏe phần cứng (0-100%)
health_bars = []
bar_palette = ["#00f5d4", "#a855f7", "#38bdf8", "#4ade80", "#facc15", "#f472b6", "#fb923c"]
for idx, d in enumerate(disks):
    lbl = f"{d['name']} Sức khỏe"
    col = "#4ade80" if d["disk_score"] >= 85 else ("#facc15" if d["disk_score"] >= 60 else "#ff4d6d")
    health_bars.append({
        "name": lbl, "short": d["name"], "y": d["disk_score"], "unit": "%",
        "detail": f"{d['model']} ({d['size']}) | Bad: {d['bad_total']} | SMART: {d['health_label']}",
        "color": col, "cat": "disk"
    })
    if d["is_nvme"] and d["spare"] is not None:
        health_bars.append({
            "name": f"{d['name']} Dự phòng", "short": f"{d['name']} Sp", "y": d["spare"], "unit": "%",
            "detail": f"Vùng dự phòng NVMe (ngưỡng {d['spare_thresh']}%)",
            "color": "#00f5d4" if d["spare"] > 25 else "#ff6b35", "cat": "disk"
        })
    if d["is_nvme"] and d["used"] is not None:
        rem = max(0, 100 - d["used"])
        health_bars.append({
            "name": f"{d['name']} Tuổi thọ", "short": f"{d['name']} Life", "y": rem, "unit": "%",
            "detail": f"Đã hao mòn {d['used']}% • Còn lại ~{rem}%",
            "color": "#a855f7" if rem >= 30 else "#ff6b35", "cat": "disk"
        })

health_bars.append({
    "name": "RAM đang dùng", "short": "RAM", "y": min(100, round(ram_pct)), "unit": "%",
    "detail": f"{ram_used:,} / {ram_total:,} MB (khả dụng {ram_avail:,} MB)",
    "color": "#38bdf8" if ram_pct < 80 else "#ff6b35", "cat": "ram"
})
health_bars.append({
    "name": "Swap đang dùng", "short": "Swap", "y": min(100, round(swap_pct)), "unit": "%",
    "detail": f"{swap_used:,} / {swap_total:,} MB",
    "color": "#f472b6" if swap_total >= 4096 else "#facc15", "cat": "ram"
})
if max_temp > 0:
    health_bars.append({
        "name": f"Nhiệt độ ({max_temp_src})", "short": "Temp", "y": min(100, round(max_temp)), "unit": "°C",
        "detail": f"Nhiệt độ cao nhất: {max_temp:.0f}°C tại {max_temp_src}",
        "color": "#4ade80" if max_temp < 70 else ("#facc15" if max_temp < 85 else "#ff4d6d"), "cat": "temp"
    })
health_bars = health_bars[:8]

score = max(0, min(100, score))
if score >= 85 and not has_critical_disk:
    verdict = "ỔN ĐỊNH"
    verdict_col = "#00f5d4"
elif score >= 60 and not has_critical_disk:
    verdict = "CẦN LƯU Ý"
    verdict_col = "#facc15"
else:
    verdict = "NGUY HIỂM"
    verdict_col = "#ff4d6d"

# ----------------- IN BÁO CÁO MÀU RA TERMINAL -----------------
print("")
print(f"{os.environ.get('TERM_BAR','')}{'='*64}")
print(f"  KẾT QUẢ CHẨN ĐOÁN | Điểm: {score}/100 ({verdict}) | {now_str}")
print(f"{'='*64}")
for d in disks:
    col = "\033[1;32m" if d["health_status"] == "ok" and d["bad_total"] == 0 else ("\033[1;33m" if d["health_status"] == "unknown" else "\033[1;31m")
    extra = f"Spare {d['spare']}% | Mòn {d['used']}%" if d["is_nvme"] else f"Realloc={d['realloc']} Pending={d['pending']} Uncorr={d['uncorr']} CRC={d['crc']}"
    print(f" • {d['dev']} ({d['model']} - {d['size']}): {col}{d['health_label']}\033[0m | Bad={d['bad_total']} | {extra}")
print(f" • RAM: {ram_used:,}/{ram_total:,} MB ({ram_pct:.1f}%) | Swap: {swap_used:,}/{swap_total:,} MB | Max Temp: {max_temp:.0f}°C")
print(f" • Tổng sự kiện lỗi log: {total_err_events:,} | Dịch vụ lỗi: {len(failed_units)} | earlyoom: {'Bật' if earlyoom_active else 'Tắt'}")
if issues:
    print("\n\033[1;31mCác vấn đề phát hiện:\033[0m")
    for i, it in enumerate(issues, 1):
        print(f"  {i}. {it['title']}")
else:
    print("\n\033[1;32m✔ Không phát hiện bad sector hay lỗi nghiêm trọng trong nhật ký.\033[0m")
if advices:
    print("\n\033[1;33mĐề xuất xử lý:\033[0m")
    for a in advices:
        print(f"  -> {a['text']}")

# Chuẩn bị chuỗi tóm tắt plain-text cho nút "Sao chép"
copy_lines = [
    f"BÁO CÁO CHẨN ĐOÁN Ổ CỨNG & HỆ THỐNG ({now_str})",
    f"Máy: {hostname} | OS: {os_name} | Kernel: {kernel}",
    f"Điểm sức khỏe: {score}/100 ({verdict}) | Nhiệt độ max: {max_temp:.0f}°C",
    "",
    "1. Ổ cứng:",
]
for d in disks:
    if d["is_nvme"]:
        copy_lines.append(f"- {d['dev']} ({d['model']} - {d['size']}): SMART {d['health_label']}, Media Errors={d['bad_total']}, Spare={d['spare']}%, Used={d['used']}%")
    else:
        copy_lines.append(f"- {d['dev']} ({d['model']} - {d['size']}): SMART {d['health_label']}, Bad={d['bad_total']} (Realloc={d['realloc']}, Pending={d['pending']}, Uncorr={d['uncorr']}), CRC={d['crc']}")
copy_lines.append(f"RAM: {ram_used:,}/{ram_total:,} MB | Swap: {swap_used:,}/{swap_total:,} MB | earlyoom: {'Đang bật' if earlyoom_active else 'Chưa bật'}")
copy_lines.append("")
copy_lines.append("2. Vấn đề phát hiện:")
if issues:
    for it in issues:
        copy_lines.append(f"- {it['title']}")
else:
    copy_lines.append("- Không phát hiện lỗi phần cứng hay lỗi nghiêm trọng.")
if advices:
    copy_lines.append("")
    copy_lines.append("3. Đề xuất xử lý:")
    for a in advices:
        copy_lines.append(f"- {a['text']}")
copy_text = "\n".join(copy_lines)

# ----------------- DỰNG HTML BẢNG & PHẦN TỬ -----------------
if err_items:
    bar_segments = "".join(
        f'<div class="seg" data-cat="{x["id"]}" style="width:{max(x["pct"], 0.8)}%;background:{x["color"]}" '
        f'title="{html.escape(x["name"])}: {x["y"]:,} ({fmt_pct(x["pct"])})"></div>'
        for x in err_items
    )
else:
    bar_segments = '<div class="seg" style="width:100%;background:#00f5d4" title="Hệ thống ổn định: 0 sự cố lỗi"></div>'

disk_rows_html = []
for d in disks:
    if d["health_status"] == "ok" and d["bad_total"] == 0:
        bcls = "ok"
    elif d["health_status"] == "unknown":
        bcls = "warn"
    else:
        bcls = "crit"
    if d["is_nvme"]:
        stat_col = f'Bad: <b>{d["bad_total"]}</b>'
        extra_col = f'Sp {d["spare"] if d["spare"] is not None else "N/A"}% • Mòn {d["used"] if d["used"] is not None else "N/A"}%'
        if d["temp"] is not None:
            extra_col += f' • {d["temp"]}°C'
    else:
        stat_col = f'Bad: <b>{d["bad_total"]}</b>'
        if d["crc"] > 0:
            stat_col += f' <span class="warn-txt">CRC:{d["crc"]}</span>'
        extra_col = f'R:{d["realloc"]} P:{d["pending"]} U:{d["uncorr"]}'
        if d["temp"] is not None:
            extra_col += f' • {d["temp"]}°C'
    disk_rows_html.append(
        f'<tr data-cat="disk">'
        f'<td><b>{html.escape(d["dev"])}</b><div class="sub">{html.escape(d["model"])} • {html.escape(d["size"])} ({html.escape(d["kind"])})</div></td>'
        f'<td class="mid"><span class="badge {bcls}">{html.escape(d["health_label"])}</span></td>'
        f'<td class="num">{stat_col}<div class="sub">{extra_col}</div></td>'
        f'</tr>'
    )

issue_rows_html = []
for it in issues:
    cat = it["cat"]
    col = META.get(cat, ("Khác", "#38bdf8"))[1]
    if it["sev"] == "info":
        col = "#38bdf8"
    issue_rows_html.append(
        f'<div class="item-row" data-cat="{cat}">'
        f'<span class="dot" style="background:{col};color:{col}"></span>'
        f'<span>{html.escape(it["title"])}</span>'
        f'</div>'
    )
if not issue_rows_html:
    issue_rows_html.append('<div class="item-row ok-box">✔ Không phát hiện bad sector hay lỗi nghiêm trọng trong nhật ký.</div>')

advice_rows_html = [
    f'<div class="item-row adv" data-cat="{a["cat"]}"><span>➜</span><span>{html.escape(a["text"])}</span></div>'
    for a in advices
]

err_table_html = []
for x in err_items:
    err_table_html.append(
        f'<tr data-cat="{x["id"]}">'
        f'<td><span class="dot" style="background:{x["color"]};color:{x["color"]}"></span>{html.escape(x["name"])}</td>'
        f'<td class="num">{x["prev"]:,}</td>'
        f'<td class="num">{x["curr"]:,}</td>'
        f'<td class="num pct">{fmt_pct(x["pct"])}</td>'
        f'</tr>'
    )

crash_table_html = [
    f'<tr><td><code>{html.escape(p)}</code></td><td class="num pct">{c:,}</td></tr>'
    for p, c in crash_procs.most_common(10)
]

log_lines_html = []
for sl in sample_logs[:50]:
    col = META.get(sl["cat"], ("", "#38bdf8"))[1]
    log_lines_html.append(
        f'<div class="log-ln" data-cat="{sl["cat"]}">'
        f'<span class="log-tag" style="border-color:{col};color:{col}">{html.escape(sl["src"])}</span> '
        f'{html.escape(sl["line"])}'
        f'</div>'
    )

html_template = r"""<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>SysDiag 3D - __HOST__</title>
<style>
  :root {
    --bg0: #090d16;
    --bg1: #131a2e;
    --card: rgba(18, 24, 38, 0.88);
    --border: rgba(255, 255, 255, 0.09);
    --text: #e6edf3;
    --muted: #8b949e;
    --accent: #00f5d4;
  }
  * { box-sizing: border-box; }
  html, body {
    margin: 0; padding: 0; height: 100vh; overflow: hidden;
    font-family: 'Segoe UI', system-ui, -apple-system, sans-serif;
    background:
      radial-gradient(circle at 12% 10%, rgba(168, 85, 247, 0.16), transparent 36%),
      radial-gradient(circle at 88% 12%, rgba(0, 245, 212, 0.12), transparent 34%),
      linear-gradient(155deg, var(--bg1), var(--bg0) 62%);
    color: var(--text);
  }
  .wrap {
    display: flex; flex-direction: column;
    width: 100%; height: 100vh; padding: 12px 16px; gap: 10px;
  }
  .header {
    display: flex; justify-content: space-between; align-items: center;
    gap: 14px; flex-shrink: 0; padding: 8px 14px;
    background: var(--card); border: 1px solid var(--border);
    border-radius: 14px; box-shadow: 0 8px 24px rgba(0,0,0,0.35);
  }
  .brand { min-width: 0; }
  .brand h1 {
    margin: 0; font-size: 20px; letter-spacing: 0.6px; line-height: 1.15;
    background: linear-gradient(90deg, #00f5d4, #a855f7, #f472b6);
    -webkit-background-clip: text; -webkit-text-fill-color: transparent;
  }
  .meta {
    margin-top: 2px; color: var(--muted); font-size: 11.5px;
    font-family: ui-monospace, SFMono-Regular, monospace;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .stats { display: flex; gap: 8px; flex-shrink: 0; align-items: center; }
  .pill {
    background: rgba(255,255,255,0.045);
    border: 1px solid rgba(255,255,255,0.1);
    padding: 5px 12px; border-radius: 10px; text-align: right; min-width: 88px;
  }
  .pill .lbl { font-size: 9.5px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.45px; }
  .pill .val { font-size: 17px; font-weight: 700; color: var(--accent); font-variant-numeric: tabular-nums; }
  .pill.purple .val { color: #c084fc; }
  .pill.score .val { color: __VERDICT_COL__; }
  .copy-btn {
    border: 1px solid rgba(0,245,212,0.45);
    background: rgba(0,245,212,0.12); color: #00f5d4;
    border-radius: 10px; padding: 8px 12px; font-size: 12px; font-weight: 600;
    cursor: pointer; transition: all 0.15s ease; white-space: nowrap;
  }
  .copy-btn:hover { background: rgba(0,245,212,0.24); }

  .lang-bar {
    display: flex; height: 11px; flex-shrink: 0;
    border-radius: 999px; overflow: hidden;
    background: #0d1117; border: 1px solid rgba(255,255,255,0.07);
    box-shadow: inset 0 2px 6px rgba(0,0,0,0.75);
  }
  .lang-bar .seg {
    height: 100%; cursor: pointer;
    background-image: linear-gradient(180deg, rgba(255,255,255,0.28), rgba(0,0,0,0.18));
    transition: filter 0.15s ease;
  }
  .lang-bar .seg:hover, .lang-bar .seg.active { filter: brightness(1.35); }

  .main-grid {
    flex: 1; min-height: 0;
    display: grid;
    grid-template-columns: minmax(280px, 0.96fr) minmax(320px, 1.08fr) minmax(360px, 1.16fr);
    gap: 12px;
  }
  .card {
    display: flex; flex-direction: column; min-height: 0; overflow: hidden;
    background: var(--card); border: 1px solid var(--border);
    border-radius: 16px; padding: 12px 14px;
    box-shadow: 0 12px 30px rgba(0,0,0,0.42), inset 0 1px 0 rgba(255,255,255,0.06);
  }
  .card-head {
    display: flex; justify-content: space-between; align-items: center;
    gap: 8px; flex-shrink: 0; margin-bottom: 6px; flex-wrap: wrap;
  }
  .card-head h2 { margin: 0; font-size: 13.5px; font-weight: 650; color: #dbe5f0; }
  .hint { font-size: 11px; color: var(--muted); }
  .ctrl-row { display: flex; gap: 6px; align-items: center; }
  .toggle-group {
    display: flex; background: rgba(0,0,0,0.35); padding: 2px;
    border-radius: 8px; border: 1px solid rgba(255,255,255,0.09);
  }
  .toggle-btn {
    border: 0; background: transparent; color: var(--muted);
    font-size: 10.5px; font-weight: 600; padding: 3px 8px; border-radius: 6px;
    cursor: pointer; transition: all 0.15s ease; white-space: nowrap;
  }
  .toggle-btn.active {
    background: linear-gradient(135deg, #00f5d4, #38bdf8);
    color: #06131c; box-shadow: 0 0 10px rgba(0,245,212,0.35);
  }

  .chart-box { flex: 1; min-height: 0; position: relative; width: 100%; }
  canvas { display: block; width: 100%; height: 100%; }
  #pieCanvas { cursor: grab; }
  #pieCanvas:active { cursor: grabbing; }

  .legend {
    display: flex; flex-wrap: wrap; gap: 5px 6px; flex-shrink: 0;
    margin-top: 6px; padding-top: 7px;
    border-top: 1px solid rgba(255,255,255,0.06);
    max-height: 68px; overflow-y: auto;
  }
  .leg-item {
    display: inline-flex; align-items: center; gap: 5px;
    font-size: 10.5px; color: #c9d1d9; cursor: pointer;
    padding: 2px 7px; border-radius: 999px;
    background: rgba(255,255,255,0.035); border: 1px solid rgba(255,255,255,0.06);
  }
  .leg-item:hover, .leg-item.active {
    background: rgba(0,245,212,0.14); border-color: rgba(0,245,212,0.45); color: #fff;
  }
  .leg-item b { color: var(--accent); font-variant-numeric: tabular-nums; }

  .tab-pane { display: none; flex: 1; min-height: 0; flex-direction: column; overflow-y: auto; gap: 10px; padding-right: 2px; }
  .tab-pane.active { display: flex; }

  .sec-title { font-size: 11px; text-transform: uppercase; letter-spacing: 0.5px; color: var(--muted); font-weight: 700; margin: 2px 0 4px; }
  table { width: 100%; border-collapse: collapse; font-size: 12px; }
  th {
    background: #141c2c; color: var(--muted); font-weight: 600;
    padding: 6px 7px; border-bottom: 1px solid rgba(255,255,255,0.1);
    text-align: left; font-size: 11px;
  }
  tbody tr { border-bottom: 1px solid rgba(255,255,255,0.05); transition: background 0.12s ease; }
  tbody tr:hover, tbody tr.active { background: rgba(0, 245, 212, 0.11); }
  td { padding: 6px 7px; vertical-align: middle; }
  td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
  td.mid, th.mid { text-align: center; white-space: nowrap; }
  td.pct { color: var(--accent); font-weight: 700; }
  .sub { font-size: 10.5px; color: var(--muted); margin-top: 2px; }
  .warn-txt { color: #facc15; font-size: 10.5px; margin-left: 4px; }

  .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 10.5px; font-weight: 700; }
  .badge.ok { background: rgba(74,222,128,0.16); color: #4ade80; border: 1px solid rgba(74,222,128,0.35); }
  .badge.warn { background: rgba(250,204,21,0.16); color: #facc15; border: 1px solid rgba(250,204,21,0.35); }
  .badge.crit { background: rgba(255,77,109,0.2); color: #ff6b81; border: 1px solid rgba(255,77,109,0.45); }

  .chip-grid { display: grid; grid-template-columns: repeat(2, 1fr); gap: 6px; }
  .info-chip {
    background: rgba(255,255,255,0.035); border: 1px solid rgba(255,255,255,0.08);
    border-radius: 10px; padding: 6px 9px; font-size: 11.5px;
  }
  .info-chip .k { color: var(--muted); font-size: 10px; }
  .info-chip .v { font-weight: 650; margin-top: 1px; color: #dbe5f0; }

  .item-list { display: flex; flex-direction: column; gap: 5px; }
  .item-row {
    display: flex; align-items: flex-start; gap: 8px; font-size: 12px; line-height: 1.38;
    padding: 6px 9px; border-radius: 9px; background: rgba(255,255,255,0.03);
    border: 1px solid rgba(255,255,255,0.06); transition: all 0.12s ease;
  }
  .item-row.active { background: rgba(0,245,212,0.12); border-color: rgba(0,245,212,0.45); }
  .item-row.adv { color: #fde68a; background: rgba(250,204,21,0.06); border-color: rgba(250,204,21,0.18); }
  .item-row.ok-box { color: #4ade80; background: rgba(74,222,128,0.08); border-color: rgba(74,222,128,0.28); }
  .dot {
    display: inline-block; width: 8px; height: 8px; border-radius: 50%;
    flex-shrink: 0; margin-top: 4px; box-shadow: 0 0 8px currentColor;
  }

  .log-box {
    background: #0a0e17; border: 1px solid rgba(255,255,255,0.09);
    border-radius: 10px; padding: 8px; font-family: ui-monospace, SFMono-Regular, monospace;
    font-size: 11px; line-height: 1.45; overflow-y: auto; max-height: 260px;
  }
  .log-ln { padding: 3px 4px; border-bottom: 1px solid rgba(255,255,255,0.04); word-break: break-word; color: #c9d1d9; }
  .log-ln.active { background: rgba(0,245,212,0.12); }
  .log-tag {
    display: inline-block; font-size: 9.5px; padding: 0 5px; border-radius: 4px;
    border: 1px solid; margin-right: 4px;
  }

  ::-webkit-scrollbar { width: 6px; height: 6px; }
  ::-webkit-scrollbar-thumb { background: rgba(255,255,255,0.18); border-radius: 999px; }
  ::-webkit-scrollbar-track { background: transparent; }

  #tooltip {
    position: fixed; pointer-events: none; z-index: 9999; display: none;
    background: rgba(9, 13, 22, 0.96); border: 1px solid rgba(0, 245, 212, 0.45);
    border-radius: 10px; padding: 8px 11px; box-shadow: 0 10px 28px rgba(0,0,0,0.65);
    font-size: 12px; color: #f0f6fc; line-height: 1.45; max-width: 300px;
  }
  #tooltip .tt-title { font-weight: 700; display: flex; align-items: center; gap: 6px; margin-bottom: 2px; }
  #tooltip .tt-pct { color: var(--accent); font-weight: 700; }

  @media (max-width: 1100px) {
    html, body { height: auto; overflow: auto; }
    .wrap { height: auto; }
    .main-grid { grid-template-columns: 1fr; }
    .chart-box { height: 310px; }
  }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="brand">
      <h1>SYSDIAG 3D REPORT</h1>
      <div class="meta">__SUBTITLE__</div>
    </div>
    <div class="stats">
      <div class="pill score"><div class="lbl">Sức khỏe</div><div class="val">__SCORE__/100</div></div>
      <div class="pill purple"><div class="lbl">Ổ cứng</div><div class="val">__DISK_COUNT__</div></div>
      <div class="pill"><div class="lbl">Sự kiện lỗi</div><div class="val">__ERR_TOTAL__</div></div>
      <div class="pill"><div class="lbl">Temp Max</div><div class="val">__MAX_TEMP__</div></div>
      <button class="copy-btn" id="copyBtn" title="Sao chép tóm tắt">Sao chép</button>
    </div>
  </div>

  <div class="lang-bar">__BAR_SEGMENTS__</div>

  <div class="main-grid">
    <!-- Column 1: 3D Donut -->
    <div class="card">
      <div class="card-head">
        <h2>Phân bố Lỗi & Trạng thái (3D Donut)</h2>
        <span class="hint">Kéo để xoay 3D</span>
      </div>
      <div class="chart-box"><canvas id="pieCanvas"></canvas></div>
      <div class="legend" id="pieLegend"></div>
    </div>

    <!-- Column 2: 3D Columns -->
    <div class="card">
      <div class="card-head">
        <h2 id="barTitle">Chỉ số & Nhóm lỗi (Cột 3D)</h2>
        <div class="ctrl-row">
          <div class="toggle-group" id="modeGroup">
            <button class="toggle-btn" data-mode="health">Sức khỏe</button>
            <button class="toggle-btn" data-mode="errors">Nhóm lỗi</button>
          </div>
          <div class="toggle-group" id="scaleGroup" style="display:none">
            <button class="toggle-btn active" data-scale="log">Log</button>
            <button class="toggle-btn" data-scale="linear">Tuyến</button>
          </div>
        </div>
      </div>
      <div class="chart-box"><canvas id="barCanvas"></canvas></div>
    </div>

    <!-- Column 3: Details & Advice -->
    <div class="card">
      <div class="card-head">
        <h2>Chi tiết & Đề xuất xử lý</h2>
        <div class="toggle-group" id="tabGroup">
          <button class="toggle-btn active" data-tab="overview">Tổng quan</button>
          <button class="toggle-btn" data-tab="logs">Chi tiết Log</button>
        </div>
      </div>

      <div class="tab-pane active" id="tab-overview">
        <div>
          <div class="sec-title">Ổ cứng & S.M.A.R.T</div>
          <table>
            <thead><tr><th>Thiết bị</th><th class="mid">SMART</th><th class="num">Bad / Chi tiết</th></tr></thead>
            <tbody>__DISK_ROWS__</tbody>
          </table>
        </div>

        <div class="chip-grid">
          <div class="info-chip"><div class="k">RAM đang dùng</div><div class="v">__RAM_INFO__</div></div>
          <div class="info-chip"><div class="k">Swap / earlyoom</div><div class="v">__SWAP_INFO__</div></div>
          <div class="info-chip"><div class="k">Nhật ký phiên trước (-b -1)</div><div class="v">__PREV_BOOT_INFO__</div></div>
          <div class="info-chip"><div class="k">Dịch vụ systemd lỗi</div><div class="v">__FAILED_INFO__</div></div>
        </div>

        <div>
          <div class="sec-title">Nguyên nhân phát hiện (__ISSUE_COUNT__)</div>
          <div class="item-list">__ISSUE_ROWS__</div>
        </div>

        __ADVICE_BLOCK__
      </div>

      <div class="tab-pane" id="tab-logs">
        <div>
          <div class="sec-title">Thống kê nhóm lỗi (Phiên -1 & Phiên hiện tại)</div>
          <table>
            <thead><tr><th>Nhóm lỗi</th><th class="num">-b -1</th><th class="num">-b 0</th><th class="num">Tỷ lệ</th></tr></thead>
            <tbody>__ERR_ROWS__</tbody>
          </table>
        </div>
        __CRASH_BLOCK__
        <div>
          <div class="sec-title">Trích đoạn nhật ký hệ thống (journalctl)</div>
          <div class="log-box">__LOG_HTML__</div>
        </div>
      </div>
    </div>
  </div>
</div>

<div id="tooltip"></div>

<script>
(() => {
  const ERR_DATA = __ERR_JSON__;
  const HEALTH_DATA = __HEALTH_JSON__;
  const VERDICT = __VERDICT_JSON__;
  const VERDICT_COL = __VERDICT_COL_JSON__;
  const SCORE = __SCORE_NUM__;
  const COPY_TEXT = __COPY_TEXT_JSON__;
  const TWO_PI = Math.PI * 2;

  let activeCat = '';
  let activeBarIdx = -1;
  let barMode = ERR_DATA.length ? 'errors' : 'health';
  let scaleMode = 'log';
  let rotation = 0;
  let dragging = false;
  let lastX = 0;
  let barHitBoxes = [];
  let pieGeom = null;

  const pieCanvas = document.getElementById('pieCanvas');
  const barCanvas = document.getElementById('barCanvas');
  const tooltip = document.getElementById('tooltip');
  const legendEl = document.getElementById('pieLegend');
  const scaleGroup = document.getElementById('scaleGroup');
  const barTitle = document.getElementById('barTitle');

  const fmtNum = n => Math.round(n).toLocaleString('en-US');
  const fmtPct = v => (v > 0 && v < 0.1) ? v.toFixed(2) + '%' : v.toFixed(1) + '%';
  const normAngle = a => ((a % TWO_PI) + TWO_PI) % TWO_PI;

  function shade(hex, amt) {
    const h = hex.replace('#', '');
    let r = parseInt(h.slice(0, 2), 16);
    let g = parseInt(h.slice(2, 4), 16);
    let b = parseInt(h.slice(4, 6), 16);
    if (amt >= 0) {
      r = Math.round(r + (255 - r) * amt);
      g = Math.round(g + (255 - g) * amt);
      b = Math.round(b + (255 - b) * amt);
    } else {
      const k = 1 + amt;
      r = Math.round(r * k);
      g = Math.round(g * k);
      b = Math.round(b * k);
    }
    return `rgb(${r},${g},${b})`;
  }

  function sizeCanvas(canvas) {
    const rect = canvas.parentElement.getBoundingClientRect();
    const dpr = Math.max(window.devicePixelRatio || 1, 1);
    const w = Math.max(10, Math.floor(rect.width));
    const h = Math.max(10, Math.floor(rect.height));
    if (canvas.width !== Math.floor(w * dpr) || canvas.height !== Math.floor(h * dpr)) {
      canvas.width = Math.floor(w * dpr);
      canvas.height = Math.floor(h * dpr);
    }
    const ctx = canvas.getContext('2d');
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    return { ctx, w, h };
  }

  function clipArc(a1, a2, winStart, winEnd) {
    if (a2 - a1 >= TWO_PI - 1e-6) return [[winStart, winEnd]];
    const out = [];
    for (let k = -2; k <= 2; k++) {
      const s = Math.max(a1, winStart + k * TWO_PI);
      const e = Math.min(a2, winEnd + k * TWO_PI);
      if (e - s > 0.0005) out.push([s, e]);
    }
    return out;
  }

  // Donut data (fallback vòng tròn khỏe nếu 0 lỗi)
  const DONUT = ERR_DATA.length
    ? ERR_DATA
    : [{ id: 'ok', name: 'Ổn định (0 sự cố)', y: 1, prev: 0, curr: 0, pct: 100, color: '#00f5d4' }];
  const DONUT_TOTAL = DONUT.reduce((s, d) => s + d.y, 0);

  DONUT.forEach(d => {
    const el = document.createElement('span');
    el.className = 'leg-item';
    el.dataset.cat = d.id;
    el.innerHTML = `<span class="dot" style="background:${d.color};color:${d.color};margin:0"></span>${d.name} <b>${fmtPct(d.pct)}</b>`;
    el.addEventListener('mouseenter', () => setActiveCat(d.id));
    el.addEventListener('mouseleave', () => setActiveCat(''));
    legendEl.appendChild(el);
  });

  function syncActiveDOM() {
    document.querySelectorAll('[data-cat]').forEach(el => {
      el.classList.toggle('active', Boolean(activeCat) && el.dataset.cat === activeCat);
    });
  }

  function setActiveCat(cat) {
    if (activeCat === cat) return;
    activeCat = cat;
    syncActiveDOM();
    drawDonut();
    drawBars();
  }

  function showTooltip(e, title, color, lines) {
    tooltip.innerHTML =
      `<div class="tt-title"><span class="dot" style="background:${color};color:${color};margin:0"></span>${title}</div>` +
      lines.map(l => `<div>${l}</div>`).join('');
    tooltip.style.display = 'block';
    const tw = tooltip.offsetWidth;
    const th = tooltip.offsetHeight;
    const x = Math.min(window.innerWidth - tw - 12, e.clientX + 14);
    const y = (e.clientY + th + 18 > window.innerHeight) ? (e.clientY - th - 12) : (e.clientY + 14);
    tooltip.style.left = Math.max(8, x) + 'px';
    tooltip.style.top = Math.max(8, y) + 'px';
  }

  function getSlices() {
    const firstRatio = DONUT_TOTAL ? (DONUT[0].y / DONUT_TOTAL) : 1;
    const nonFirstSpan = (1 - firstRatio) * TWO_PI;
    let cursor = Math.PI * 0.42 + nonFirstSpan / 2 + rotation;
    return DONUT.map(d => {
      const span = DONUT_TOTAL ? (d.y / DONUT_TOTAL) * TWO_PI : 0;
      const s = { d, start: cursor, end: cursor + span, span };
      cursor += span;
      return s;
    });
  }

  function drawDonut() {
    const { ctx, w, h } = sizeCanvas(pieCanvas);
    ctx.clearRect(0, 0, w, h);

    const tilt = 0.56;
    const rx = Math.max(48, Math.min(205, (w - 40) / 2, (h - 46) / (2 * tilt + 0.34)));
    const ry = rx * tilt;
    const irx = rx * 0.53;
    const iry = ry * 0.53;
    const depth = Math.max(22, Math.round(rx * 0.28));
    const cx = w / 2;
    const cy = (h - depth) / 2 + 2;

    const slices = getSlices();
    pieGeom = { cx, cy, rx, irx, tilt, depth, slices };

    // Drop shadow
    const shGrad = ctx.createRadialGradient(cx, cy + depth + 12, irx * 0.3, cx, cy + depth + 12, rx * 1.15);
    shGrad.addColorStop(0, 'rgba(0,0,0,0.62)');
    shGrad.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = shGrad;
    ctx.beginPath();
    ctx.ellipse(cx, cy + depth + 12, rx * 1.15, ry * 1.12, 0, 0, TWO_PI);
    ctx.fill();

    // Inner back wall
    slices.forEach(sl => {
      const isAct = sl.d.id === activeCat;
      clipArc(sl.start, sl.end, Math.PI, TWO_PI).forEach(([a1, a2]) => {
        ctx.fillStyle = shade(sl.d.color, isAct ? -0.22 : -0.48);
        ctx.beginPath();
        ctx.ellipse(cx, cy, irx, iry, 0, a1, a2, false);
        ctx.ellipse(cx, cy + depth, irx, iry, 0, a2, a1, true);
        ctx.closePath();
        ctx.fill();
      });
    });

    // Outer front wall
    const wallGrad = ctx.createLinearGradient(cx - rx, cy, cx + rx, cy);
    wallGrad.addColorStop(0, 'rgba(255,255,255,0.10)');
    wallGrad.addColorStop(0.35, 'rgba(255,255,255,0.22)');
    wallGrad.addColorStop(0.75, 'rgba(0,0,0,0.12)');
    wallGrad.addColorStop(1, 'rgba(0,0,0,0.34)');

    slices.forEach(sl => {
      const isAct = sl.d.id === activeCat;
      const rOut = isAct ? rx + 5 : rx;
      const rOutY = rOut * tilt;
      clipArc(sl.start, sl.end, 0, Math.PI).forEach(([a1, a2]) => {
        ctx.fillStyle = shade(sl.d.color, isAct ? -0.10 : -0.32);
        ctx.beginPath();
        ctx.ellipse(cx, cy, rOut, rOutY, 0, a1, a2, false);
        ctx.ellipse(cx, cy + depth, rOut, rOutY, 0, a2, a1, true);
        ctx.closePath();
        ctx.fill();
        ctx.fillStyle = wallGrad;
        ctx.fill();
      });
    });

    // Top ring
    slices.forEach(sl => {
      const isAct = sl.d.id === activeCat;
      const rOut = isAct ? rx + 5 : rx;
      const rOutY = rOut * tilt;
      const g = ctx.createLinearGradient(cx - rOut, cy - rOutY, cx + rOut, cy + rOutY);
      g.addColorStop(0, shade(sl.d.color, isAct ? 0.34 : 0.20));
      g.addColorStop(0.55, shade(sl.d.color, isAct ? 0.14 : 0.0));
      g.addColorStop(1, shade(sl.d.color, isAct ? 0.0 : -0.18));

      ctx.beginPath();
      ctx.ellipse(cx, cy, rOut, rOutY, 0, sl.start, sl.end, false);
      ctx.ellipse(cx, cy, irx, iry, 0, sl.end, sl.start, true);
      ctx.closePath();
      ctx.fillStyle = g;
      ctx.fill();

      if (DONUT.length > 1) {
        ctx.strokeStyle = isAct ? '#ffffff' : 'rgba(9,13,22,0.55)';
        ctx.lineWidth = isAct ? 1.8 : 1;
        ctx.stroke();
      }
    });

    ctx.beginPath();
    ctx.ellipse(cx, cy, rx - 1, ry - 0.6, 0, Math.PI * 1.05, Math.PI * 1.95);
    ctx.strokeStyle = 'rgba(255,255,255,0.28)';
    ctx.lineWidth = 1.4;
    ctx.stroke();

    // Center readout
    const focused = activeCat ? DONUT.find(x => x.id === activeCat) : null;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    if (focused && ERR_DATA.length) {
      ctx.fillStyle = '#e6edf3';
      ctx.font = `700 ${Math.max(18, Math.round(rx * 0.17))}px system-ui, sans-serif`;
      ctx.fillText(fmtPct(focused.pct), cx, cy - 8);
      ctx.fillStyle = focused.color;
      ctx.font = `600 ${Math.max(11, Math.round(rx * 0.08))}px system-ui, sans-serif`;
      ctx.fillText(focused.name, cx, cy + Math.max(11, Math.round(rx * 0.1)));
      ctx.fillStyle = '#8b949e';
      ctx.font = `500 ${Math.max(10, Math.round(rx * 0.068))}px system-ui, sans-serif`;
      ctx.fillText(fmtNum(focused.y) + ' sự kiện', cx, cy + Math.max(24, Math.round(rx * 0.2)));
    } else {
      ctx.fillStyle = '#e6edf3';
      ctx.font = `700 ${Math.max(18, Math.round(rx * 0.18))}px system-ui, sans-serif`;
      ctx.fillText(`${SCORE}/100`, cx, cy - 8);
      ctx.fillStyle = VERDICT_COL;
      ctx.font = `700 ${Math.max(11, Math.round(rx * 0.085))}px system-ui, sans-serif`;
      ctx.fillText(VERDICT, cx, cy + Math.max(12, Math.round(rx * 0.1)));
      ctx.fillStyle = '#8b949e';
      ctx.font = `500 ${Math.max(10, Math.round(rx * 0.068))}px system-ui, sans-serif`;
      ctx.fillText(ERR_DATA.length ? `${fmtNum(DONUT_TOTAL)} sự kiện` : '0 sự cố lỗi', cx, cy + Math.max(25, Math.round(rx * 0.2)));
    }
  }

  function updateBarControls() {
    document.querySelectorAll('#modeGroup .toggle-btn').forEach(b => {
      b.classList.toggle('active', b.dataset.mode === barMode);
    });
    scaleGroup.style.display = (barMode === 'errors' && ERR_DATA.length) ? 'flex' : 'none';
    barTitle.textContent = barMode === 'errors' ? 'Nhóm lỗi phát hiện (Cột 3D)' : 'Chỉ số sức khỏe phần cứng (3D)';
  }

  function drawBars() {
    const { ctx, w, h } = sizeCanvas(barCanvas);
    ctx.clearRect(0, 0, w, h);
    barHitBoxes = [];

    const items = barMode === 'errors' ? ERR_DATA : HEALTH_DATA;
    if (!items.length) {
      ctx.fillStyle = '#4ade80';
      ctx.font = '600 14px system-ui, sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText('✔ Không có sự kiện lỗi để hiển thị', w / 2, h / 2);
      return;
    }

    const isErr = barMode === 'errors';
    const n = items.length;
    const maxVal = isErr ? Math.max(...items.map(d => d.y), 1) : 100;
    const padL = 46;
    const padB = 54;
    const approxSlot = Math.max(32, (w - padL - 28) / n);
    const barW = Math.max(16, Math.min(52, approxSlot * 0.54));
    const dx = Math.round(barW * 0.34);
    const dy = -Math.round(barW * 0.24);
    const padR = Math.max(22, dx + 14);
    const padT = Math.max(40, Math.abs(dy) + 28);
    const plotW = Math.max(60, w - padL - padR);
    const plotH = Math.max(80, h - padT - padB);
    const baseY = padT + plotH;
    const slotW = plotW / n;

    // 3D Floor
    ctx.fillStyle = 'rgba(255,255,255,0.03)';
    ctx.beginPath();
    ctx.moveTo(padL, baseY);
    ctx.lineTo(padL + dx, baseY + dy);
    ctx.lineTo(padL + plotW + dx, baseY + dy);
    ctx.lineTo(padL + plotW, baseY);
    ctx.closePath();
    ctx.fill();

    ctx.font = '10.5px ui-monospace, monospace';
    ctx.textAlign = 'right';
    ctx.textBaseline = 'middle';
    const steps = 4;
    for (let i = 0; i <= steps; i++) {
      const t = i / steps;
      const y = baseY - t * plotH;
      ctx.strokeStyle = i === 0 ? 'rgba(255,255,255,0.22)' : 'rgba(255,255,255,0.07)';
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(padL, y);
      ctx.lineTo(padL + dx, y + dy);
      ctx.lineTo(padL + plotW + dx, y + dy);
      ctx.stroke();

      let tickVal = 0;
      if (t > 0) {
        tickVal = (isErr && scaleMode === 'log')
          ? Math.pow(maxVal + 1, t) - 1
          : maxVal * t;
      }
      ctx.fillStyle = '#8b949e';
      ctx.fillText(isErr ? fmtNum(tickVal) : `${Math.round(tickVal)}%`, padL - 7, y);
    }

    items.forEach((d, idx) => {
      const isAct = (isErr && d.id === activeCat) || (!isErr && idx === activeBarIdx) || (!isErr && activeCat && d.cat === activeCat);
      const ratio = (isErr && scaleMode === 'log')
        ? Math.log10(d.y + 1) / Math.log10(maxVal + 1)
        : Math.min(1, d.y / maxVal);
      const barH = Math.max(d.y > 0 ? 6 : 2, ratio * plotH);
      const x = padL + idx * slotW + (slotW - barW) / 2 - dx * 0.25;
      const topY = baseY - barH;

      barHitBoxes.push({ idx, item: d, x: x - 4, y: topY + dy - 16, w: barW + dx + 8, h: (baseY - topY) - dy + 22 });

      const glow = ctx.createRadialGradient(x + barW / 2, baseY + 3, 2, x + barW / 2, baseY + 3, barW * 0.85);
      glow.addColorStop(0, isAct ? 'rgba(0,245,212,0.35)' : 'rgba(255,255,255,0.08)');
      glow.addColorStop(1, 'rgba(0,0,0,0)');
      ctx.fillStyle = glow;
      ctx.fillRect(x - 10, baseY - 2, barW + dx + 20, 14);

      if (isAct) {
        ctx.save();
        ctx.shadowColor = d.color;
        ctx.shadowBlur = 18;
      }

      const fg = ctx.createLinearGradient(x, topY, x, baseY);
      fg.addColorStop(0, shade(d.color, isAct ? 0.30 : 0.14));
      fg.addColorStop(0.55, d.color);
      fg.addColorStop(1, shade(d.color, -0.35));
      ctx.fillStyle = fg;
      ctx.fillRect(x, topY, barW, barH);

      ctx.fillStyle = 'rgba(255,255,255,0.22)';
      ctx.fillRect(x, topY, 2, barH);

      ctx.fillStyle = shade(d.color, isAct ? -0.18 : -0.40);
      ctx.beginPath();
      ctx.moveTo(x + barW, topY);
      ctx.lineTo(x + barW + dx, topY + dy);
      ctx.lineTo(x + barW + dx, baseY + dy);
      ctx.lineTo(x + barW, baseY);
      ctx.closePath();
      ctx.fill();

      ctx.fillStyle = shade(d.color, isAct ? 0.48 : 0.32);
      ctx.beginPath();
      ctx.moveTo(x, topY);
      ctx.lineTo(x + dx, topY + dy);
      ctx.lineTo(x + barW + dx, topY + dy);
      ctx.lineTo(x + barW, topY);
      ctx.closePath();
      ctx.fill();

      if (isAct) ctx.restore();

      // Label value
      const valTxt = isErr ? fmtNum(d.y) : `${d.y}${d.unit || '%'}`;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'bottom';
      ctx.fillStyle = isAct ? '#ffffff' : '#dbe5f0';
      ctx.font = `${isAct ? '700' : '600'} 10.5px system-ui, sans-serif`;
      ctx.fillText(valTxt, x + (barW + dx) / 2, topY + dy - 4);

      // X label
      const lbl = isErr
        ? d.name.replace(' / ', '/').replace('bất thường', '').replace('ứng dụng', '').replace('hệ thống ', '').trim().slice(0, 12)
        : (d.short || d.name).slice(0, 11);
      ctx.save();
      ctx.translate(x + barW / 2, baseY + 11);
      ctx.rotate(-0.34);
      ctx.textAlign = 'right';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = isAct ? '#00f5d4' : '#c9d1d9';
      ctx.font = `${isAct ? '700' : '500'} 11px system-ui, sans-serif`;
      ctx.fillText(lbl, 4, 4);
      ctx.restore();
    });
  }

  function hitPie(clientX, clientY) {
    if (!pieGeom) return null;
    const rect = pieCanvas.getBoundingClientRect();
    const mx = clientX - rect.left;
    const my = clientY - rect.top;
    const { cx, cy, rx, irx, tilt, depth, slices } = pieGeom;

    const testRing = (offsetY) => {
      const dx = mx - cx;
      const dy = (my - offsetY) / tilt;
      const r = Math.hypot(dx, dy);
      if (r >= irx && r <= rx + 6) {
        const ang = Math.atan2(dy, dx);
        for (const sl of slices) {
          if (normAngle(ang - sl.start) <= sl.span + 0.0001) return sl.d;
        }
      }
      return null;
    };

    let hit = testRing(cy);
    if (!hit && my >= cy && my <= cy + depth + rx * tilt) {
      hit = testRing(cy + depth * 0.55);
      if (hit && (my - (cy + depth * 0.55)) / tilt < 0) hit = null;
    }
    return hit;
  }

  pieCanvas.addEventListener('mousedown', e => { dragging = true; lastX = e.clientX; });
  window.addEventListener('mouseup', () => { dragging = false; });
  pieCanvas.addEventListener('mousemove', e => {
    if (dragging) {
      rotation = normAngle(rotation + (e.clientX - lastX) * 0.012);
      lastX = e.clientX;
      drawDonut();
      tooltip.style.display = 'none';
      return;
    }
    const d = hitPie(e.clientX, e.clientY);
    if (d) {
      setActiveCat(d.id);
      if (ERR_DATA.length) {
        showTooltip(e, d.name, d.color, [
          `Tỷ lệ: <span class="tt-pct">${fmtPct(d.pct)}</span>`,
          `Tổng: <b>${fmtNum(d.y)}</b> sự kiện (-b -1: ${d.prev} | -b 0: ${d.curr})`
        ]);
      } else {
        showTooltip(e, d.name, d.color, [`Điểm sức khỏe: <span class="tt-pct">${SCORE}/100</span>`]);
      }
    } else {
      setActiveCat('');
      tooltip.style.display = 'none';
    }
  });
  pieCanvas.addEventListener('mouseleave', () => { setActiveCat(''); tooltip.style.display = 'none'; });

  barCanvas.addEventListener('mousemove', e => {
    const rect = barCanvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const my = e.clientY - rect.top;
    const hit = barHitBoxes.find(hb => mx >= hb.x && mx <= hb.x + hb.w && my >= hb.y && my <= hb.y + hb.h);
    if (hit) {
      const d = hit.item;
      if (barMode === 'errors') {
        setActiveCat(d.id);
        showTooltip(e, d.name, d.color, [
          `Số sự kiện: <b>${fmtNum(d.y)}</b> (<span class="tt-pct">${fmtPct(d.pct)}</span>)`,
          `Phiên trước (-b -1): <b>${d.prev}</b> | Phiên này: <b>${d.curr}</b>`
        ]);
      } else {
        activeBarIdx = hit.idx;
        drawBars();
        showTooltip(e, d.name, d.color, [
          `Giá trị: <span class="tt-pct">${d.y}${d.unit || '%'}</span>`,
          d.detail || ''
        ]);
      }
    } else {
      activeBarIdx = -1;
      setActiveCat('');
      tooltip.style.display = 'none';
      drawBars();
    }
  });
  barCanvas.addEventListener('mouseleave', () => {
    activeBarIdx = -1;
    setActiveCat('');
    tooltip.style.display = 'none';
  });

  // Hover sync with right tables & stacked bar
  document.querySelectorAll('[data-cat]').forEach(el => {
    if (el.classList.contains('leg-item')) return;
    el.addEventListener('mouseenter', () => setActiveCat(el.dataset.cat));
    el.addEventListener('mouseleave', () => setActiveCat(''));
  });

  // Toggle buttons
  document.querySelectorAll('#modeGroup .toggle-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      barMode = btn.dataset.mode;
      activeBarIdx = -1;
      updateBarControls();
      drawBars();
    });
  });
  document.querySelectorAll('#scaleGroup .toggle-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      scaleMode = btn.dataset.scale;
      document.querySelectorAll('#scaleGroup .toggle-btn').forEach(b => b.classList.toggle('active', b === btn));
      drawBars();
    });
  });
  document.querySelectorAll('#tabGroup .toggle-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      const tab = btn.dataset.tab;
      document.querySelectorAll('#tabGroup .toggle-btn').forEach(b => b.classList.toggle('active', b === btn));
      document.querySelectorAll('.tab-pane').forEach(p => p.classList.toggle('active', p.id === 'tab-' + tab));
    });
  });

  // Copy summary button (fallback hỗ trợ file://)
  const copyBtn = document.getElementById('copyBtn');
  copyBtn.addEventListener('click', () => {
    const done = () => {
      copyBtn.textContent = 'Đã chép!';
      setTimeout(() => { copyBtn.textContent = 'Sao chép'; }, 1600);
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(COPY_TEXT).then(done).catch(() => fallbackCopy(done));
    } else {
      fallbackCopy(done);
    }
  });
  function fallbackCopy(cb) {
    const ta = document.createElement('textarea');
    ta.value = COPY_TEXT;
    ta.style.position = 'fixed'; ta.style.left = '-9999px';
    document.body.appendChild(ta); ta.select();
    try { document.execCommand('copy'); } catch (e) {}
    document.body.removeChild(ta);
    cb();
  }

  function renderAll() {
    updateBarControls();
    drawDonut();
    drawBars();
  }

  window.addEventListener('resize', renderAll);
  if (typeof ResizeObserver !== 'undefined') {
    const ro = new ResizeObserver(renderAll);
    ro.observe(pieCanvas.parentElement);
    ro.observe(barCanvas.parentElement);
  }
  renderAll();
})();
</script>
</body>
</html>
"""

advice_block = ""
if advice_rows_html:
    advice_block = f'<div><div class="sec-title">Đề xuất xử lý</div><div class="item-list">{"".join(advice_rows_html)}</div></div>'

crash_block = ""
if crash_table_html:
    crash_block = (
        '<div><div class="sec-title">Tiến trình crash / segfault</div>'
        '<table><thead><tr><th>Tiến trình</th><th class="num">Số lần</th></tr></thead>'
        f'<tbody>{"".join(crash_table_html)}</tbody></table></div>'
    )

subtitle = f"{hostname} • {os_name} • Kernel {kernel} • {cpu_name} • {now_str}"
html_out = (
    html_template
    .replace("__HOST__", html.escape(hostname))
    .replace("__SUBTITLE__", html.escape(subtitle))
    .replace("__SCORE__", str(score))
    .replace("__SCORE_NUM__", str(score))
    .replace("__VERDICT_COL__", verdict_col)
    .replace("__VERDICT_COL_JSON__", json.dumps(verdict_col))
    .replace("__VERDICT_JSON__", json.dumps(verdict, ensure_ascii=False))
    .replace("__DISK_COUNT__", f"{len(disks)} ổ")
    .replace("__ERR_TOTAL__", fmt_num(total_err_events))
    .replace("__MAX_TEMP__", f"{max_temp:.0f}°C" if max_temp > 0 else "N/A")
    .replace("__BAR_SEGMENTS__", bar_segments)
    .replace("__DISK_ROWS__", "".join(disk_rows_html) or '<tr><td colspan="3">Không tìm thấy ổ đĩa vật lý</td></tr>')
    .replace("__RAM_INFO__", f"{ram_used:,} / {ram_total:,} MB ({ram_pct:.1f}%)")
    .replace("__SWAP_INFO__", f"{swap_used:,} / {swap_total:,} MB • earlyoom: {'Bật' if earlyoom_active else 'Tắt'}")
    .replace("__PREV_BOOT_INFO__", "Không có log" if not has_prev else ("Tắt nóng!" if abnormal_shutdown else "Tắt sạch"))
    .replace("__FAILED_INFO__", f"{len(failed_units)} lỗi" if failed_units else "0 lỗi")
    .replace("__ISSUE_COUNT__", str(len(issues)))
    .replace("__ISSUE_ROWS__", "".join(issue_rows_html))
    .replace("__ADVICE_BLOCK__", advice_block)
    .replace("__ERR_ROWS__", "".join(err_table_html) or '<tr><td colspan="4">Không phát hiện nhóm lỗi nào</td></tr>')
    .replace("__CRASH_BLOCK__", crash_block)
    .replace("__LOG_HTML__", "".join(log_lines_html) or '<div class="log-ln">Không có dòng log lỗi nào khớp mẫu.</div>')
    .replace("__ERR_JSON__", json.dumps(err_items, ensure_ascii=False).replace("</", "<\\/"))
    .replace("__HEALTH_JSON__", json.dumps(health_bars, ensure_ascii=False).replace("</", "<\\/"))
    .replace("__COPY_TEXT_JSON__", json.dumps(copy_text, ensure_ascii=False).replace("</", "<\\/"))
)

pathlib.Path(report_file).write_text(html_out, encoding="utf-8")
os.chmod(report_file, 0o644)
print(f"\n\033[1;32mĐã xuất báo cáo SysDiag 3D:\033[0m {report_file}")
PYEOF

if [ "$EUID" -eq 0 ] && [ "$REAL_USER" != "root" ] && [ -f "$REPORT_FILE" ]; then
    chown "$REAL_USER":"$(id -gn "$REAL_USER")" "$REPORT_FILE" 2>/dev/null || true
fi

# Mở cửa sổ báo cáo 3D đúng phiên desktop của user
open_report() {
    local url="file://$REPORT_FILE"
    if command -v google-chrome >/dev/null 2>&1; then
        google-chrome --app="$url" --start-maximized >/dev/null 2>&1 &
    elif command -v chromium >/dev/null 2>&1; then
        chromium --app="$url" --start-maximized >/dev/null 2>&1 &
    elif command -v chromium-browser >/dev/null 2>&1; then
        chromium-browser --app="$url" --start-maximized >/dev/null 2>&1 &
    elif command -v brave-browser >/dev/null 2>&1; then
        brave-browser --app="$url" --start-maximized >/dev/null 2>&1 &
    elif command -v firefox >/dev/null 2>&1; then
        firefox --new-window "$url" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$REPORT_FILE" >/dev/null 2>&1 &
    fi
}

if [ -f "$REPORT_FILE" ]; then
    if [ "$EUID" -eq 0 ] && [ "$REAL_USER" != "root" ]; then
        USER_UID=$(id -u "$REAL_USER")
        USER_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
        RUN_XDG="${XDG_RUNTIME_DIR:-/run/user/$USER_UID}"
        RUN_WAYLAND="${WAYLAND_DISPLAY:-}"
        [ -z "$RUN_WAYLAND" ] && [ -S "$RUN_XDG/wayland-0" ] && RUN_WAYLAND="wayland-0"
        RUN_DISPLAY="${DISPLAY:-:0}"
        RUN_XAUTH="${XAUTHORITY:-$USER_HOME/.Xauthority}"
        RUN_DBUS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$RUN_XDG/bus}"
        for br in google-chrome chromium chromium-browser brave-browser; do
            if command -v "$br" >/dev/null 2>&1; then
                sudo -u "$REAL_USER" env DISPLAY="$RUN_DISPLAY" WAYLAND_DISPLAY="$RUN_WAYLAND" \
                    XAUTHORITY="$RUN_XAUTH" XDG_RUNTIME_DIR="$RUN_XDG" DBUS_SESSION_BUS_ADDRESS="$RUN_DBUS" \
                    "$br" --app="file://$REPORT_FILE" --start-maximized >/dev/null 2>&1 &
                break 2 2>/dev/null || exit 0
            fi
        done
        if command -v firefox >/dev/null 2>&1; then
            sudo -u "$REAL_USER" env DISPLAY="$RUN_DISPLAY" WAYLAND_DISPLAY="$RUN_WAYLAND" \
                XAUTHORITY="$RUN_XAUTH" XDG_RUNTIME_DIR="$RUN_XDG" DBUS_SESSION_BUS_ADDRESS="$RUN_DBUS" \
                firefox --new-window "file://$REPORT_FILE" >/dev/null 2>&1 &
        fi
    elif [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; then
        open_report
    else
        echo -e "${YELLOW}Không phát hiện giao diện desktop (có thể đang chạy SSH). Mở file HTML trực tiếp tại: ${REPORT_FILE}${NC}"
    fi
fi

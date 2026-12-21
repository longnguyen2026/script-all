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
    echo -e "${YELLOW}[!] Cần quyền sudo để đọc S.M.A.R.T ổ cứng, thông tin RAM (dmidecode) và log hệ thống...${NC}"
    sudo -v
fi

WORK_DIR=$(mktemp -d)
REPORT_FILE="/tmp/sysdiag-report-${REAL_USER}.html"
cleanup() {
    [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}   SYSDIAG 3D - KIỂM TRA Ổ CỨNG, CPU, RAM & LỖI TREO MÁY        ${NC}"
echo -e "${CYAN}================================================================${NC}"

# Kiểm tra & tự cài smartmontools nếu thiếu
if ! command -v smartctl >/dev/null 2>&1; then
    echo -e "${YELLOW} -> Chưa có smartmontools, đang cài đặt...${NC}"
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq smartmontools
fi

# Thu thập thông tin hệ thống cơ bản
HOSTNAME_VAL="$(hostname 2>/dev/null || echo 'unknown')"
KERNEL_VAL="$(uname -r 2>/dev/null || echo 'unknown')"
ARCH_VAL="$(uname -m 2>/dev/null || echo 'unknown')"
OS_VAL="$(grep -m1 '^PRETTY_NAME=' /etc/os-release 2>/dev/null | cut -d= -f2- | tr -d '"' || echo 'Linux')"
UPTIME_VAL="$(uptime -p 2>/dev/null | sed 's/^up //' || echo 'N/A')"

printf '%s\n' "$HOSTNAME_VAL" > "$WORK_DIR/hostname.txt"
printf '%s\n' "$KERNEL_VAL" > "$WORK_DIR/kernel.txt"
printf '%s\n' "$ARCH_VAL" > "$WORK_DIR/arch.txt"
printf '%s\n' "$OS_VAL" > "$WORK_DIR/os.txt"
printf '%s\n' "$UPTIME_VAL" > "$WORK_DIR/uptime.txt"

echo -e "Máy: ${GREEN}${HOSTNAME_VAL}${NC} | OS: ${OS_VAL} | Kernel: ${KERNEL_VAL}"

# 1. Ổ CỨNG, S.M.A.R.T & PHÂN VÙNG
echo -e "${CYAN}[1/5] Đang quét ổ cứng, S.M.A.R.T & dung lượng phân vùng...${NC}"
lsblk -d -J -o NAME,TYPE,SIZE,MODEL,ROTA,TRAN,SERIAL > "$WORK_DIR/lsblk.json" 2>/dev/null || echo '{"blockdevices":[]}' > "$WORK_DIR/lsblk.json"
df -B1 -P -T > "$WORK_DIR/df.txt" 2>/dev/null || true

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
    I_OUT=$($SUDO smartctl -i "$DEV" 2>&1 || true)
    H_OUT=$($SUDO smartctl -H "$DEV" 2>&1 || true)
    A_OUT=$($SUDO smartctl -A "$DEV" 2>&1 || true)
    # Fallback -d sat nếu ổ SATA qua hộp USB/controller cần chuyển lệnh SAT
    if ! printf '%s' "$H_OUT" | grep -qiE "overall-health|SMART Health Status"; then
        I_SAT=$($SUDO smartctl -d sat -i "$DEV" 2>&1 || true)
        H_SAT=$($SUDO smartctl -d sat -H "$DEV" 2>&1 || true)
        A_SAT=$($SUDO smartctl -d sat -A "$DEV" 2>&1 || true)
        if printf '%s' "$H_SAT" | grep -qiE "overall-health|SMART Health Status"; then
            I_OUT="$I_SAT"
            H_OUT="$H_SAT"
            A_OUT="$A_SAT"
        fi
    fi
    printf '%s\n' "$I_OUT" > "$WORK_DIR/smart/${d}.info"
    printf '%s\n' "$H_OUT" > "$WORK_DIR/smart/${d}.health"
    printf '%s\n' "$A_OUT" > "$WORK_DIR/smart/${d}.attr"
done

# 2. CPU (thông số, tần số, mức tải tức thời, top tiến trình)
echo -e "${CYAN}[2/5] Đang đo thông số & mức tải CPU...${NC}"
LC_ALL=C lscpu > "$WORK_DIR/lscpu.txt" 2>/dev/null || true
cat /proc/loadavg > "$WORK_DIR/loadavg.txt" 2>/dev/null || true
cat /proc/cpuinfo > "$WORK_DIR/cpuinfo.txt" 2>/dev/null || true
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor > "$WORK_DIR/cpu_gov.txt" 2>/dev/null || true
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq > "$WORK_DIR/cpu_curfreq.txt" 2>/dev/null || true

grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat1.txt" 2>/dev/null || true
sleep 0.45
grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat2.txt" 2>/dev/null || true

ps -eo %cpu,%mem,rss,comm --sort=-%cpu --no-headers | head -n 6 > "$WORK_DIR/top_cpu.txt" 2>/dev/null || true

# 3. RAM & SWAP (meminfo, dmidecode, swapon, top tiến trình)
echo -e "${CYAN}[3/5] Đang đọc thông tin RAM, thanh nhớ & Swap...${NC}"
cat /proc/meminfo > "$WORK_DIR/meminfo.txt" 2>/dev/null || true
swapon --show=NAME,TYPE,SIZE,USED --noheadings --bytes > "$WORK_DIR/swapon.txt" 2>/dev/null || true
if command -v dmidecode >/dev/null 2>&1; then
    $SUDO dmidecode -t memory > "$WORK_DIR/dmidecode.txt" 2>/dev/null || true
else
    : > "$WORK_DIR/dmidecode.txt"
fi
ps -eo %mem,rss,%cpu,comm --sort=-rss --no-headers | head -n 6 > "$WORK_DIR/top_ram.txt" 2>/dev/null || true

if systemctl is-active --quiet earlyoom 2>/dev/null; then
    echo "active" > "$WORK_DIR/earlyoom.txt"
else
    echo "inactive" > "$WORK_DIR/earlyoom.txt"
fi
[ -d /var/log/journal ] && echo "yes" > "$WORK_DIR/journal_persist.txt" || echo "no" > "$WORK_DIR/journal_persist.txt"
[ -e /opt/kingsoft/wps-office/office6/wpscloudsvr ] && echo "yes" > "$WORK_DIR/wps_bin.txt" || echo "no" > "$WORK_DIR/wps_bin.txt"
systemctl --failed --no-legend --plain > "$WORK_DIR/failed_units.txt" 2>/dev/null || true

# 4. CẢM BIẾN NHIỆT ĐỘ
echo -e "${CYAN}[4/5] Đang đọc cảm biến nhiệt độ hệ thống...${NC}"
: > "$WORK_DIR/temps.txt"
for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/temp" ] || continue
    RAW_T=$(cat "$z/temp" 2>/dev/null || echo "")
    LBL=$(cat "$z/type" 2>/dev/null || basename "$z")
    [ -n "$RAW_T" ] && printf 'tz|%s|%s\n' "$LBL" "$RAW_T" >> "$WORK_DIR/temps.txt"
done
for h in /sys/class/hwmon/hwmon*; do
    [ -d "$h" ] || continue
    HNAME=$(cat "$h/name" 2>/dev/null || basename "$h")
    for tf in "$h"/temp*_input; do
        [ -r "$tf" ] || continue
        RAW_T=$(cat "$tf" 2>/dev/null || echo "")
        LF="${tf%_input}_label"
        TLBL=$([ -r "$LF" ] && cat "$LF" 2>/dev/null || basename "$tf" _input)
        [ -n "$RAW_T" ] && printf 'hw|%s:%s|%s\n' "$HNAME" "$TLBL" "$RAW_T" >> "$WORK_DIR/temps.txt"
    done
done

# 5. PHÂN TÍCH NHẬT KÝ (-b -1 & -b 0)
echo -e "${CYAN}[5/5] Đang phân tích nhật ký treo máy & lỗi hệ thống...${NC}"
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

# Phân tích toàn bộ dữ liệu + in Terminal + xuất HTML 3D offline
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

def fmt_bytes(b):
    if b <= 0:
        return "0 B"
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if b < 1024 or unit == "TB":
            return f"{b:.1f} {unit}" if unit in ("GB", "TB") else f"{b:.0f} {unit}"
        b /= 1024.0

def fmt_hours(h):
    if h is None:
        return "N/A"
    days = h // 24
    if days >= 1:
        return f"{h:,} giờ (~{days:,} ngày)"
    return f"{h:,} giờ"

def fmt_pct(v):
    if 0 < v < 1:
        return f"{v:.2f}%"
    return f"{v:.1f}%"

hostname = read_txt(wd / "hostname.txt", "unknown")
kernel = read_txt(wd / "kernel.txt", "unknown")
arch = read_txt(wd / "arch.txt", "unknown")
os_name = read_txt(wd / "os.txt", "Linux")
uptime_str = read_txt(wd / "uptime.txt", "N/A")
earlyoom_active = read_txt(wd / "earlyoom.txt") == "active"
journal_persist = read_txt(wd / "journal_persist.txt") == "yes"
has_wps_bin = read_txt(wd / "wps_bin.txt") == "yes"
has_prev = read_txt(wd / "has_prev.txt") == "yes"
failed_raw = [ln.strip() for ln in read_txt(wd / "failed_units.txt").splitlines() if ln.strip()]
failed_names = [re.sub(r"^[●*]\s*", "", ln).split()[0] for ln in failed_raw if ln.split()]
now_str = datetime.datetime.now().strftime("%d/%m/%Y %H:%M:%S")

# ----------------- 1. THU THẬP CẢM BIẾN NHIỆT ĐỘ -----------------
raw_temps = []
cpu_temp = None
cpu_temp_src = ""
for line in read_txt(wd / "temps.txt").splitlines():
    parts = line.split("|", 2)
    if len(parts) != 3:
        continue
    kind, lbl, raw_t = parts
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
    lbl_s = lbl.strip()
    raw_temps.append({"kind": kind, "label": lbl_s, "temp": round(c, 1)})
    ll = lbl_s.lower()
    if any(k in ll for k in ("x86_pkg_temp", "package id 0", "tctl", "tdie")):
        if cpu_temp is None or c > cpu_temp:
            cpu_temp = round(c, 1)
            cpu_temp_src = lbl_s
if cpu_temp is None:
    for t in raw_temps:
        if any(k in t["label"].lower() for k in ("coretemp", "k10temp", "zenpower", "cpu")):
            if cpu_temp is None or t["temp"] > cpu_temp:
                cpu_temp = t["temp"]
                cpu_temp_src = t["label"]

# ----------------- 2. THU THẬP THÔNG TIN Ổ CỨNG & PHÂN VÙNG -----------------
partitions = []
part_by_disk = collections.defaultdict(list)
skip_fs = {
    "tmpfs", "devtmpfs", "squashfs", "overlay", "efivarfs", "proc", "sysfs",
    "cgroup", "cgroup2", "ramfs", "fuse.portal", "fuse.gvfsd-fuse", "autofs"
}
seen_mounts = set()
df_lines = read_txt(wd / "df.txt").splitlines()
for ln in df_lines[1:]:
    p = ln.split()
    if len(p) < 7:
        continue
    fs, fstype, total_s, used_s, avail_s, pct_s = p[:6]
    mount = " ".join(p[6:])
    if fstype in skip_fs or not fs.startswith("/dev/") or fs.startswith("/dev/loop"):
        continue
    if (fs, mount) in seen_mounts:
        continue
    seen_mounts.add((fs, mount))
    try:
        tot_b = int(total_s)
        used_b = int(used_s)
        avail_b = int(avail_s)
    except ValueError:
        continue
    used_pct = round(used_b / tot_b * 100, 1) if tot_b else 0.0
    m_dk = re.match(r"^/dev/(nvme\d+n\d+|mmcblk\d+|[a-z]+)", fs)
    disk_key = m_dk.group(1) if m_dk else ""
    rec = {
        "fs": fs, "disk": disk_key, "fstype": fstype,
        "total_b": tot_b, "used_b": used_b, "avail_b": avail_b,
        "used_pct": used_pct, "mount": mount
    }
    partitions.append(rec)
    if disk_key:
        part_by_disk[disk_key].append(rec)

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
    serial = str(b.get("serial") or "").strip()
    is_nvme = name.startswith("nvme")
    disk_kind = "NVMe" if is_nvme else ("HDD" if rota else "SSD")
    if tran and tran not in disk_kind:
        disk_kind = f"{disk_kind}/{tran}"

    i_txt = read_txt(wd / "smart" / f"{name}.info")
    h_txt = read_txt(wd / "smart" / f"{name}.health")
    a_txt = read_txt(wd / "smart" / f"{name}.attr")

    def grab_info(pat):
        m = re.search(pat, i_txt, re.I)
        return m.group(1).strip() if m else ""

    fw = grab_info(r"Firmware Version:\s*([^\r\n]+)")
    if not serial:
        serial = grab_info(r"Serial Number:\s*([^\r\n]+)")
    iface = grab_info(r"SATA Version is:\s*([^\r\n]+)")
    form_factor = grab_info(r"Form Factor:\s*([^\r\n]+)")
    rot_rate = grab_info(r"Rotation Rate:\s*([^\r\n]+)")
    if iface:
        iface = re.sub(r"\s*\(current:\s*", " → ", iface).rstrip(")")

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
        "dev": dev, "name": name, "model": model, "size": size, "kind": disk_kind,
        "is_nvme": is_nvme, "serial": serial or "N/A", "firmware": fw or "N/A",
        "iface": iface or ("PCIe NVMe" if is_nvme else (tran or "N/A")),
        "form_factor": form_factor or "N/A", "rot_rate": rot_rate or ("SSD" if not rota else "HDD"),
        "health_label": health_label, "health_status": health_status,
        "bad_total": 0, "realloc": 0, "pending": 0, "uncorr": 0,
        "reported_uncorr": 0, "crc": 0,
        "spare": None, "spare_thresh": 10, "used": None, "life_left": None,
        "err_log": 0, "unsafe_shutdowns": 0,
        "temp": None, "poh": None, "cycles": None,
        "written_str": "", "read_str": "",
        "disk_score": 100,
        "parts": part_by_disk.get(name, []),
    }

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
        if m:
            d_info["used"] = int(m.group(1))
            d_info["life_left"] = max(0, 100 - d_info["used"])
        m = re.search(r"Unsafe Shutdowns\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["unsafe_shutdowns"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Power Cycles\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["cycles"] = first_int(m.group(1)) if m else None
        m = re.search(r"Power On Hours\s*:\s*([0-9,]+)", a_txt, re.I)
        d_info["poh"] = first_int(m.group(1)) if m else None
        m = re.search(r"Data Units Written\s*:[^\[]+\[([^\]]+)\]", a_txt, re.I)
        if m:
            d_info["written_str"] = m.group(1).strip()
        m = re.search(r"Data Units Read\s*:[^\[]+\[([^\]]+)\]", a_txt, re.I)
        if m:
            d_info["read_str"] = m.group(1).strip()
        m = re.search(r"Temperature\s*:\s*([0-9]+)\s*Celsius", a_txt, re.I)
        if m:
            tv = int(m.group(1))
            if 0 < tv < 120:
                d_info["temp"] = tv
    else:
        for line in a_txt.splitlines():
            parts = line.split()
            if len(parts) < 10 or not parts[0].isdigit():
                continue
            aid = int(parts[0])
            aname = parts[1]
            al = aname.lower()
            val_col = parts[3]
            raw_str = " ".join(parts[9:])
            raw_num = first_int(raw_str)
            if aid == 5 or aname == "Reallocated_Sector_Ct":
                d_info["realloc"] = raw_num
            elif aid == 197 or aname == "Current_Pending_Sector":
                d_info["pending"] = raw_num
            elif aid == 198 or aname == "Offline_Uncorrectable":
                d_info["uncorr"] = raw_num
            elif aid == 187 or aname == "Reported_Uncorrect":
                d_info["reported_uncorr"] = raw_num
            elif aid == 199 or aname == "UDMA_CRC_Error_Count":
                d_info["crc"] = raw_num
            elif aid in (194, 190) or aname in ("Temperature_Celsius", "Airflow_Temperature_Cel"):
                if d_info["temp"] is None and 0 < raw_num < 120:
                    d_info["temp"] = raw_num
            elif aid == 9 or aname == "Power_On_Hours":
                d_info["poh"] = raw_num
            elif aid == 12 or aname == "Power_Cycle_Count":
                d_info["cycles"] = raw_num
            elif "temp" not in al and aid in (177, 202, 231, 233):
                if any(k in al for k in ("life_left", "lifetime_remain", "wearout", "remaining_lifetime", "wear_leveling")):
                    if val_col.isdigit() and 0 < int(val_col) <= 100 and d_info["life_left"] is None:
                        d_info["life_left"] = int(val_col)
                        d_info["used"] = max(0, 100 - d_info["life_left"])
                elif "percentage_used" in al or "endurance" in al:
                    if 0 <= raw_num <= 100 and d_info["used"] is None:
                        d_info["used"] = raw_num
                        d_info["life_left"] = max(0, 100 - raw_num)
            elif any(k in al for k in ("total_lbas_written", "host_writes", "total_writes", "lifetime_writes")):
                if not d_info["written_str"] and raw_num > 0:
                    if "32mib" in al:
                        gb = raw_num * 32 / 1024.0
                    elif "gib" in al:
                        gb = raw_num * 1.07374
                    elif "lba" in al:
                        gb = raw_num * 512.0 / (1024 ** 3)
                    else:
                        gb = 0.0
                    if gb >= 1024:
                        d_info["written_str"] = f"{gb / 1024:.2f} TB"
                    elif gb >= 1:
                        d_info["written_str"] = f"{gb:.1f} GB"
            elif any(k in al for k in ("total_lbas_read", "host_reads", "total_reads")):
                if not d_info["read_str"] and raw_num > 0:
                    if "32mib" in al:
                        gb = raw_num * 32 / 1024.0
                    elif "gib" in al:
                        gb = raw_num * 1.07374
                    elif "lba" in al:
                        gb = raw_num * 512.0 / (1024 ** 3)
                    else:
                        gb = 0.0
                    if gb >= 1024:
                        d_info["read_str"] = f"{gb / 1024:.2f} TB"
                    elif gb >= 1:
                        d_info["read_str"] = f"{gb:.1f} GB"
        d_info["bad_total"] = d_info["realloc"] + d_info["pending"] + d_info["uncorr"]

    if d_info["temp"] is not None:
        raw_temps.append({"kind": "disk", "label": f"Disk {name} ({model[:18]})", "temp": float(d_info["temp"])})

    disks.append(d_info)

# ----------------- 3. THU THẬP THÔNG TIN CPU -----------------
lscpu_map = {}
for ln in read_txt(wd / "lscpu.txt").splitlines():
    if ":" in ln:
        k, v = ln.split(":", 1)
        lscpu_map[k.strip().lower()] = v.strip()

cpu_model = lscpu_map.get("model name", "")
if not cpu_model:
    m_cm = re.search(r"(?m)^model name\s*:\s*(.+)$", read_txt(wd / "cpuinfo.txt"))
    cpu_model = m_cm.group(1).strip() if m_cm else "Không rõ CPU"

sockets = first_int(lscpu_map.get("socket(s)"), 1) or 1
cores_per_socket = first_int(lscpu_map.get("core(s) per socket"), 0)
threads_per_core = first_int(lscpu_map.get("thread(s) per core"), 1) or 1
logical_cpus = first_int(lscpu_map.get("cpu(s)"), os.cpu_count() or 1) or 1
physical_cores = cores_per_socket * sockets if cores_per_socket else max(1, logical_cpus // threads_per_core)
l3_cache = lscpu_map.get("l3 cache", "N/A")
cpu_gov = read_txt(wd / "cpu_gov.txt", "N/A")

max_mhz = 0.0
m_max = re.search(r"([0-9]+(?:\.[0-9]+)?)", lscpu_map.get("cpu max mhz", ""))
if m_max:
    max_mhz = float(m_max.group(1))
min_mhz = 0.0
m_min = re.search(r"([0-9]+(?:\.[0-9]+)?)", lscpu_map.get("cpu min mhz", ""))
if m_min:
    min_mhz = float(m_min.group(1))

cur_freqs = []
for ln in read_txt(wd / "cpu_curfreq.txt").splitlines():
    try:
        cur_freqs.append(int(ln.strip()) / 1000.0)  # kHz -> MHz
    except ValueError:
        pass
if not cur_freqs:
    for m_f in re.findall(r"(?m)^cpu MHz\s*:\s*([0-9.]+)", read_txt(wd / "cpuinfo.txt")):
        cur_freqs.append(float(m_f))
cur_avg_mhz = sum(cur_freqs) / len(cur_freqs) if cur_freqs else 0.0
cur_max_mhz = max(cur_freqs) if cur_freqs else 0.0

def parse_cpu_stat(path):
    p = read_txt(path).split()
    if len(p) >= 6 and p[0] == "cpu":
        vals = [int(x) for x in p[1:9] if x.isdigit()]
        total = sum(vals)
        idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
        return total, idle
    return 0, 0

t1, i1 = parse_cpu_stat(wd / "cpu_stat1.txt")
t2, i2 = parse_cpu_stat(wd / "cpu_stat2.txt")
cpu_usage = round((1.0 - (i2 - i1) / (t2 - t1)) * 100.0, 1) if (t2 - t1) > 0 else 0.0
cpu_usage = max(0.0, min(100.0, cpu_usage))

load_parts = read_txt(wd / "loadavg.txt").split()
load_str = " / ".join(load_parts[:3]) if len(load_parts) >= 3 else "N/A"
load_1m = float(load_parts[0]) if load_parts else 0.0

top_cpu = []
for ln in read_txt(wd / "top_cpu.txt").splitlines():
    p = ln.split(None, 3)
    if len(p) == 4:
        top_cpu.append({"cpu": p[0], "mem": p[1], "rss_kb": first_int(p[2]), "cmd": p[3]})

# ----------------- 4. THU THẬP THÔNG TIN RAM & SWAP -----------------
meminfo = {}
for ln in read_txt(wd / "meminfo.txt").splitlines():
    if ":" in ln:
        k, v = ln.split(":", 1)
        meminfo[k.strip()] = first_int(v)  # kB

ram_total_mb = round(meminfo.get("MemTotal", 0) / 1024)
ram_avail_mb = round(meminfo.get("MemAvailable", 0) / 1024)
ram_free_mb = round(meminfo.get("MemFree", 0) / 1024)
ram_cache_mb = round((meminfo.get("Cached", 0) + meminfo.get("Buffers", 0)) / 1024)
ram_used_mb = max(0, ram_total_mb - ram_avail_mb)
ram_pct = round(ram_used_mb / ram_total_mb * 100, 1) if ram_total_mb else 0.0
ram_total_gb = round(meminfo.get("MemTotal", 0) / (1024 ** 2), 1)

swap_total_mb = round(meminfo.get("SwapTotal", 0) / 1024)
swap_free_mb = round(meminfo.get("SwapFree", 0) / 1024)
swap_used_mb = max(0, swap_total_mb - swap_free_mb)
swap_pct = round(swap_used_mb / swap_total_mb * 100, 1) if swap_total_mb else 0.0

swap_devs = []
for ln in read_txt(wd / "swapon.txt").splitlines():
    p = ln.split()
    if len(p) >= 4:
        swap_devs.append({"name": p[0], "type": p[1], "size_b": first_int(p[2]), "used_b": first_int(p[3])})

# Phân tích dmidecode RAM sticks
dmi_txt = read_txt(wd / "dmidecode.txt")
ram_slots_total = sum(int(x) for x in re.findall(r"Number Of Devices:\s*(\d+)", dmi_txt))
ram_sticks = []
sections = re.split(r"(?m)^Memory Device\s*$", dmi_txt)
for sec in sections[1:]:
    body = sec.split("\nHandle ")[0]
    kv = {}
    for ln in body.splitlines():
        if ":" in ln:
            k, v = ln.split(":", 1)
            kv[k.strip()] = v.strip()
    sz = kv.get("Size", "")
    if not sz or "no module" in sz.lower() or "unknown" in sz.lower() or sz.startswith("0 "):
        continue
    mtype = kv.get("Type", "RAM")
    if mtype.lower() in ("unknown", "other"):
        mtype = "RAM"
    speed = kv.get("Configured Memory Speed", "")
    if not speed or "unknown" in speed.lower():
        speed = kv.get("Speed", "")
    if "unknown" in speed.lower():
        speed = "N/A"
    mfr = kv.get("Manufacturer", "")
    if mfr.lower() in ("unknown", "not specified", "0000", "no dimm"):
        mfr = ""
    part = kv.get("Part Number", "")
    if part.lower() in ("unknown", "not specified", "no dimm"):
        part = ""
    ram_sticks.append({
        "locator": kv.get("Locator", kv.get("Bank Locator", "DIMM")),
        "size": sz, "type": mtype, "speed": speed or "N/A",
        "mfr": mfr or "Không rõ", "part": part or "N/A",
    })
if ram_slots_total < len(ram_sticks):
    ram_slots_total = len(ram_sticks)
if ram_sticks:
    types_set = sorted({s["type"] for s in ram_sticks if s["type"]})
    speeds_set = sorted({s["speed"] for s in ram_sticks if s["speed"] != "N/A"})
    ram_summary_hw = f"{len(ram_sticks)}/{ram_slots_total} khe • {'/'.join(types_set)}"
    if speeds_set:
        ram_summary_hw += f" • {'/'.join(speeds_set)}"
else:
    ram_summary_hw = "Không đọc được DMI (thiếu dmidecode hoặc máy ảo)"

top_ram = []
for ln in read_txt(wd / "top_ram.txt").splitlines():
    p = ln.split(None, 3)
    if len(p) == 4:
        top_ram.append({"mem": p[0], "rss_kb": first_int(p[1]), "cpu": p[2], "cmd": p[3]})

max_temp = max((t["temp"] for t in raw_temps), default=0.0)
max_temp_src = max(raw_temps, key=lambda x: x["temp"])["label"] if raw_temps else "N/A"

# ----------------- 5. PHÂN TÍCH LỖI LOG (-b -1 & -b 0) -----------------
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
    "temp": ("Nhiệt độ cao", "#fb7185"),
    "other": ("Lỗi hệ thống khác", "#38bdf8"),
}
UNIT_COLORS = ["#38bdf8", "#a855f7", "#00f5d4", "#facc15", "#f472b6", "#fb923c", "#4ade80", "#818cf8"]

SYSLOG_RE = re.compile(r"^(?:[A-Z][a-z]{2}\s+\d+\s+\d{2}:\d{2}:\d{2}|\d{4}-\d{2}-\d{2}T\S+)\s+\S+\s+([^\s\[:]+)(?:\[\d+\])?:")

counts_prev = collections.Counter()
counts_curr = collections.Counter()
other_prev = collections.Counter()
other_curr = collections.Counter()
sample_logs = []
seen_logs = set()
crash_procs = collections.Counter()
oom_killed_line = ""
abnormal_shutdown = False

def push_sample(src, cat, line):
    key = (src, cat, line[:140])
    if key in seen_logs:
        return
    if sum(1 for x in sample_logs if x["cat"] == cat) >= 12 or len(sample_logs) >= 80:
        return
    seen_logs.add(key)
    sample_logs.append({"src": src, "cat": cat, "line": line[:260]})

def scan_lines(lines, src_tag, counter, other_counter, is_err_feed=False):
    global oom_killed_line
    for raw_ln in lines:
        ln = raw_ln.strip()
        if not ln or "dev sr0" in ln:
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
            if "pam_systemd" in ln or "Failed to open /dev/null" in ln:
                continue
            mu = SYSLOG_RE.match(ln)
            unit = mu.group(1).strip() if mu else "khác"
            if unit.startswith("(") and unit.endswith(")"):
                unit = unit[1:-1]
            other_counter[unit] += 1
            push_sample(src_tag, f"u:{unit}", ln)

prev_all = (wd / "prev_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
prev_err = (wd / "prev_err.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_all = (wd / "curr_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_err = (wd / "curr_err.log").read_text(encoding="utf-8", errors="replace").splitlines()

if has_prev:
    tail_txt = "\n".join(prev_all[-400:])
    if not re.search(r"Reached target (?:Shutdown|Reboot)|systemd-shutdown|Power down\.|Rebooting\.", tail_txt):
        abnormal_shutdown = True
        counts_prev["shutdown"] += 1
    scan_lines(prev_all, "-b -1", counts_prev, other_prev, is_err_feed=False)
    scan_lines(prev_err, "-b -1", counts_prev, other_prev, is_err_feed=True)

scan_lines(curr_all, "-b 0", counts_curr, other_curr, is_err_feed=False)
scan_lines(curr_err, "-b 0", counts_curr, other_curr, is_err_feed=True)

# Gom top nguồn lỗi "other" thành các nhóm rõ ràng (thay vì gộp 1 cục 383 dòng)
other_total_by_unit = other_prev + other_curr
top_other_units = [u for u, _ in other_total_by_unit.most_common(5)]
other_misc_prev = sum(v for u, v in other_prev.items() if u not in top_other_units)
other_misc_curr = sum(v for u, v in other_curr.items() if u not in top_other_units)

# ----------------- 6. CHẨN ĐOÁN, CHẤM ĐIỂM & ĐỀ XUẤT -----------------
issues = []
advices = []
seen_adv = set()

def add_issue(cat, sev, title):
    issues.append({"cat": cat, "sev": sev, "title": title})

def add_advice(cat, text):
    if text not in seen_adv:
        seen_adv.add(text)
        advices.append({"cat": cat, "text": text})

score = 100
has_critical_disk = False

for d in disks:
    dev, model = d["dev"], d["model"]
    if d["health_status"] == "fail":
        has_critical_disk = True
        score -= 50
        d["disk_score"] = 10
        add_issue("disk", "crit", f"Ổ cứng {dev} ({model}) báo trạng thái SMART: {d['health_label']}.")
        add_advice("disk", f"Sao lưu dữ liệu trên {dev} ngay và thay ổ cứng mới.")
    elif d["health_status"] == "unknown":
        score -= 5
        d["disk_score"] = 75
        add_issue("disk", "info", f"Không đọc được SMART trên {dev} ({model}) (có thể qua hộp USB hoặc quyền giới hạn).")

    if d["is_nvme"]:
        if d["bad_total"] > 0:
            has_critical_disk = True
            score -= min(40, 20 + d["bad_total"])
            d["disk_score"] = max(5, d["disk_score"] - min(60, 35 + d["bad_total"]))
            add_issue("disk", "crit", f"Ổ NVMe {dev} phát sinh {d['bad_total']:,} lỗi Media and Data Integrity Errors.")
            add_advice("disk", f"Sao lưu dữ liệu và theo dõi sát chỉ số Media Errors trên {dev}; nếu tăng tiếp nên thay ổ.")
        if d["spare"] is not None:
            if d["spare"] <= d["spare_thresh"]:
                score -= 20
                d["disk_score"] = max(10, d["disk_score"] - 35)
                add_issue("disk", "crit", f"Ổ NVMe {dev} có vùng dự phòng thấp ({d['spare']}%, ngưỡng {d['spare_thresh']}%).")
            elif d["spare"] < 25:
                score -= 8
                d["disk_score"] = max(20, d["disk_score"] - 15)
                add_issue("disk", "warn", f"Ổ NVMe {dev} còn {d['spare']}% vùng dự phòng.")
        if d["used"] is not None and d["used"] >= 90:
            score -= 15
            d["disk_score"] = max(15, d["disk_score"] - 30)
            add_issue("disk", "warn", f"Ổ NVMe {dev} đã hao mòn {d['used']}%.")
            add_advice("disk", f"Sao lưu định kỳ và chuẩn bị thay ổ NVMe {dev}.")
    else:
        if d["bad_total"] > 0:
            has_critical_disk = True
            score -= min(40, 20 + d["bad_total"])
            d["disk_score"] = max(5, d["disk_score"] - min(65, 35 + d["bad_total"]))
            add_issue("disk", "crit", f"Ổ {dev} có {d['bad_total']:,} bad sector (R={d['realloc']}, P={d['pending']}, U={d['uncorr']}).")
            add_advice("disk", f"Sao lưu dữ liệu trên {dev} và thay ổ mới để tránh treo khi đọc trúng vùng bad sector.")
        if d["reported_uncorr"] > 0:
            score -= 8
            d["disk_score"] = max(10, d["disk_score"] - 12)
            add_issue("disk", "warn", f"Ổ {dev} ghi nhận {d['reported_uncorr']:,} lỗi Reported_Uncorrect (ID 187).")
        if d["crc"] > 0:
            score -= 8
            d["disk_score"] = max(20, d["disk_score"] - 15)
            add_issue("disk", "warn", f"Ổ {dev} có {d['crc']:,} lỗi UDMA CRC (thường do cáp SATA lỏng/hỏng).")
            add_advice("disk", f"Kiểm tra hoặc thay cáp SATA và vệ sinh cổng cắm cho {dev}.")
        if d["life_left"] is not None and d["life_left"] <= 15:
            score -= 12
            d["disk_score"] = max(15, d["disk_score"] - 25)
            add_issue("disk", "warn", f"Tuổi thọ SSD {dev} chỉ còn khoảng {d['life_left']}%.")
            add_advice("disk", f"Chuẩn bị kế hoạch sao lưu và thay SSD {dev}.")

    if d["temp"] is not None:
        if (not d["is_nvme"] and d["temp"] >= 65) or (d["is_nvme"] and d["temp"] >= 75):
            add_issue("temp", "warn", f"Nhiệt độ ổ {dev} cao ({d['temp']}°C).")
            add_advice("temp", f"Kiểm tra khe thoáng/tản nhiệt cho ổ {dev}.")

    for pt in d["parts"]:
        if pt["used_pct"] >= 92:
            score -= 6
            add_issue("disk", "warn", f"Phân vùng {pt['mount']} ({pt['fs']}) gần đầy ({pt['used_pct']:.1f}%).")
            add_advice("disk", f"Dọn bớt file tạm/log trên phân vùng {pt['mount']} để tránh lỗi ghi hệ thống.")

# Nhiệt độ CPU & tổng thể
thermald_failed = any("thermald" in fn.lower() for fn in failed_names)
if max_temp >= 85:
    score -= 20
    add_issue("temp", "crit", f"Nhiệt độ hệ thống rất cao ({max_temp:.0f}°C tại {max_temp_src}), dễ gây hạ xung (throttle), đứng máy hoặc tắt nguồn.")
    if thermald_failed:
        add_advice("temp", "Kiểm tra & khôi phục dịch vụ thermald.service đang lỗi (thường giúp điều tiết nhiệt CPU Intel): sudo systemctl status thermald.service && journalctl -u thermald.service -b")
    add_advice("temp", "Vệ sinh khe tản nhiệt, kiểm tra quạt CPU và tra lại keo tản nhiệt.")
elif max_temp >= 75:
    score -= 8
    add_issue("temp", "warn", f"Nhiệt độ hệ thống khá cao ({max_temp:.0f}°C tại {max_temp_src}).")
    if thermald_failed:
        add_advice("temp", "Dịch vụ thermald.service đang lỗi, kiểm tra log bằng: journalctl -u thermald.service -b")
    add_advice("temp", "Theo dõi nhiệt độ khi chạy tải nặng và kiểm tra lưu thông gió/quạt.")

# CPU tải cao
if cpu_usage >= 90 or (logical_cpus and load_1m > logical_cpus * 1.8):
    score -= 8
    add_issue("kernel", "warn", f"CPU đang tải cao ({cpu_usage:.1f}%, load avg {load_str} trên {logical_cpus} luồng).")
    if top_cpu:
        add_advice("kernel", f"Kiểm tra tiến trình đang dùng nhiều CPU nhất: '{top_cpu[0]['cmd']}' ({top_cpu[0]['cpu']}%).")

# RAM & Swap (nhận diện hợp lý theo dung lượng RAM thực tế)
if swap_total_mb == 0:
    score -= 10
    add_issue("ram", "warn", "Hệ thống chưa có Swap (0 MB), có thể đứng máy nếu xảy ra tràn RAM.")
    add_advice("ram", "Tạo /swapfile 4GB–8GB để làm vùng đệm an toàn khi RAM đầy.")
elif ram_total_mb <= 16384 and swap_total_mb < 4096:
    score -= 6
    add_issue("ram", "warn", f"Swap thấp ({swap_total_mb:,} MB trên máy {ram_total_gb} GB RAM), dễ đứng máy khi mở nhiều ứng dụng.")
    add_advice("ram", "Tăng /swapfile lên 4GB–8GB.")
elif ram_total_mb > 16384 and swap_total_mb < 1024:
    add_issue("ram", "info", f"Máy có RAM lớn ({ram_total_gb} GB, đang dùng {ram_pct:.1f}%) nhưng Swap chỉ {swap_total_mb:,} MB (đủ cho tác vụ thường ngày).")

oom_total = counts_prev["ram"] + counts_curr["ram"]
if oom_total > 0:
    score -= 20
    extra = f" ({oom_killed_line.split('Killed process', 1)[-1].strip()[:80]})" if oom_killed_line else ""
    add_issue("ram", "crit", f"Hệ thống ghi nhận {oom_total} sự kiện tràn RAM / OOM Killer{extra}.")
    add_advice("ram", "Tăng Swap và cài 'earlyoom' để tự đóng tiến trình ngốn RAM trước khi cứng máy.")
elif not earlyoom_active and (ram_total_mb <= 16384 or ram_pct >= 75):
    add_advice("ram", "Cân nhắc cài 'sudo apt install earlyoom -y' để hạn chế tràn RAM gây cứng chuột/bàn phím.")

# Kết luận từ log phiên trước & lỗi nghiêm trọng
if not has_prev:
    add_issue("shutdown", "info", "Không có nhật ký phiên trước (-b -1) (mới bật lưu log hoặc ngắt điện đột ngột).")
elif abnormal_shutdown:
    score -= 15
    add_issue("shutdown", "crit", "Phiên trước (-b -1) kết thúc bất thường (tắt nóng hoặc mất nguồn đột ngột).")

has_nvme = any(d["is_nvme"] for d in disks)
if counts_prev["disk"] + counts_curr["disk"] > 0:
    score -= 20
    add_issue("disk", "crit", f"Phát hiện {counts_prev['disk'] + counts_curr['disk']} dòng lỗi đọc/ghi ổ cứng hoặc filesystem (EXT4/NVMe/ATA timeout).")
    if has_nvme:
        add_advice("disk", "Thêm tham số 'nvme_core.default_ps_max_latency_us=0' vào GRUB nếu SSD NVMe hay treo do ngủ sâu.")
    add_advice("disk", "Kiểm tra phân vùng bằng fsck từ Live USB hoặc 'sudo touch /forcefsck' rồi khởi động lại.")

if counts_prev["gpu"] + counts_curr["gpu"] > 0:
    score -= 15
    add_issue("gpu", "warn", f"Driver đồ họa (GPU) báo {counts_prev['gpu'] + counts_curr['gpu']} sự kiện treo/lỗi.")
    add_advice("gpu", "Tắt tăng tốc phần cứng (Hardware Acceleration) trên trình duyệt/Zalo và thử kiểm tra bản Kernel/driver.")

if counts_prev["kernel"] + counts_curr["kernel"] > 0:
    score -= 25
    add_issue("kernel", "crit", f"Phát hiện {counts_prev['kernel'] + counts_curr['kernel']} lỗi nghiêm trọng CPU/Phần cứng/Kernel (MCE/Lockup/Panic).")
    add_advice("kernel", "Vệ sinh chân RAM, kiểm tra nguồn (PSU) và chạy MemTest86.")

if crash_procs:
    score -= min(12, 3 * len(crash_procs))
    for proc, cnt in crash_procs.most_common(6):
        add_issue("crash", "warn", f"Tiến trình '{proc}' bị crash/segfault {cnt} lần.")
        if proc == "wpscloudsvr" and has_wps_bin:
            add_advice("crash", "Nếu không dùng WPS Cloud, có thể vô hiệu hóa: sudo chmod 000 /opt/kingsoft/wps-office/office6/wpscloudsvr")

if failed_names:
    score -= min(10, 4 * len(failed_names))
    add_issue("other", "warn", f"Có {len(failed_names)} dịch vụ systemd đang lỗi: {', '.join(failed_names[:5])}.")
    if any("fwupd" in fn.lower() for fn in failed_names):
        add_advice("other", "fwupd-refresh.service thường chỉ là lỗi tải cập nhật firmware nền (mạng/LVFS), ít khả năng gây đứng máy.")
    add_advice("other", f"Xem chi tiết dịch vụ lỗi bằng: journalctl -u {failed_names[0]} -b --no-pager -n 40")

if not journal_persist:
    add_advice("other", "Bật lưu nhật ký bền vững để không mất log khi tắt nóng: sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald")

# Tạo dữ liệu biểu đồ lỗi (tách chi tiết top 5 nguồn lỗi "other")
err_items = []
for cat_id in ("disk", "kernel", "gpu", "ram", "crash", "shutdown"):
    p_cnt = counts_prev[cat_id]
    c_cnt = counts_curr[cat_id]
    if p_cnt + c_cnt > 0:
        label, color = META[cat_id]
        err_items.append({"id": cat_id, "name": label, "prev": p_cnt, "curr": c_cnt, "y": p_cnt + c_cnt, "color": color})

bad_hw_total = sum(d["bad_total"] for d in disks)
if bad_hw_total > 0 and not any(x["id"] == "disk" for x in err_items):
    label, color = META["disk"]
    err_items.append({"id": "disk", "name": label, "prev": bad_hw_total, "curr": 0, "y": bad_hw_total, "color": color})

for i, u in enumerate(top_other_units):
    p_cnt = other_prev[u]
    c_cnt = other_curr[u]
    if p_cnt + c_cnt > 0:
        err_items.append({
            "id": f"u:{u}", "name": f"Log: {u}", "prev": p_cnt, "curr": c_cnt,
            "y": p_cnt + c_cnt, "color": UNIT_COLORS[i % len(UNIT_COLORS)]
        })

if other_misc_prev + other_misc_curr > 0:
    err_items.append({
        "id": "other", "name": "Lỗi khác (nhỏ lẻ)", "prev": other_misc_prev,
        "curr": other_misc_curr, "y": other_misc_prev + other_misc_curr, "color": "#64748b"
    })

err_items.sort(key=lambda x: x["y"], reverse=True)
total_err_events = sum(x["y"] for x in err_items)
for x in err_items:
    x["pct"] = round(x["y"] / total_err_events * 100, 2) if total_err_events else 0.0

# Dữ liệu cột 3D "Sức khỏe" (phần cứng trực quan)
health_bars = []
for d in disks:
    col = "#4ade80" if d["disk_score"] >= 85 else ("#facc15" if d["disk_score"] >= 60 else "#ff4d6d")
    health_bars.append({
        "name": f"{d['name']} Sức khỏe", "short": d["name"], "y": d["disk_score"], "unit": "%",
        "detail": f"{d['model']} ({d['size']}) • Bad: {d['bad_total']} • SMART: {d['health_label']}",
        "color": col, "cat": "disk"
    })
    if d["life_left"] is not None:
        health_bars.append({
            "name": f"{d['name']} Tuổi thọ", "short": f"{d['name']} Life", "y": d["life_left"], "unit": "%",
            "detail": f"Tuổi thọ SSD còn ~{d['life_left']}% (đã dùng ~{d['used']}%)",
            "color": "#a855f7" if d["life_left"] >= 30 else "#ff6b35", "cat": "disk"
        })
    elif d["is_nvme"] and d["spare"] is not None:
        health_bars.append({
            "name": f"{d['name']} Dự phòng", "short": f"{d['name']} Sp", "y": d["spare"], "unit": "%",
            "detail": f"Vùng dự phòng NVMe (ngưỡng {d['spare_thresh']}%)",
            "color": "#00f5d4" if d["spare"] > 25 else "#ff6b35", "cat": "disk"
        })

health_bars.append({
    "name": "CPU đang tải", "short": "CPU", "y": min(100, round(cpu_usage)), "unit": "%",
    "detail": f"{physical_cores} nhân / {logical_cpus} luồng • Load {load_str} • {cur_avg_mhz/1000:.2f} GHz",
    "color": "#00f5d4" if cpu_usage < 70 else ("#facc15" if cpu_usage < 90 else "#ff4d6d"), "cat": "kernel"
})
if cpu_temp is not None:
    health_bars.append({
        "name": f"CPU Nhiệt ({cpu_temp_src})", "short": "CPU °C", "y": min(100, round(cpu_temp)), "unit": "°C",
        "detail": f"Nhiệt độ CPU: {cpu_temp:.0f}°C ({cpu_temp_src})",
        "color": "#4ade80" if cpu_temp < 70 else ("#facc15" if cpu_temp < 85 else "#ff4d6d"), "cat": "temp"
    })
elif max_temp > 0:
    health_bars.append({
        "name": f"Temp Max ({max_temp_src})", "short": "Temp °C", "y": min(100, round(max_temp)), "unit": "°C",
        "detail": f"Nhiệt độ cao nhất: {max_temp:.0f}°C tại {max_temp_src}",
        "color": "#4ade80" if max_temp < 70 else ("#facc15" if max_temp < 85 else "#ff4d6d"), "cat": "temp"
    })

health_bars.append({
    "name": "RAM đang dùng", "short": "RAM", "y": min(100, round(ram_pct)), "unit": "%",
    "detail": f"{ram_used_mb:,} / {ram_total_mb:,} MB (khả dụng {ram_avail_mb:,} MB)",
    "color": "#38bdf8" if ram_pct < 80 else "#ff6b35", "cat": "ram"
})
health_bars.append({
    "name": "Swap đang dùng", "short": "Swap", "y": min(100, round(swap_pct)), "unit": "%",
    "detail": f"{swap_used_mb:,} / {swap_total_mb:,} MB",
    "color": "#f472b6" if swap_total_mb >= 4096 else "#facc15", "cat": "ram"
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

# ----------------- 7. IN TERMINAL (ĐỦ Ổ CỨNG -> CPU -> RAM -> Ý KIẾN) -----------------
print("")
print("=" * 68)
print(f"  BÁO CÁO PHẦN CỨNG & CHẨN ĐOÁN | Điểm: {score}/100 ({verdict}) | {now_str}")
print("=" * 68)
print("\033[1;36m[1] Ổ CỨNG & S.M.A.R.T:\033[0m")
for d in disks:
    col = "\033[1;32m" if d["health_status"] == "ok" and d["bad_total"] == 0 else ("\033[1;33m" if d["health_status"] == "unknown" else "\033[1;31m")
    extra_parts = [f"POH={fmt_hours(d['poh'])}"]
    if d["cycles"] is not None:
        extra_parts.append(f"Cycles={d['cycles']:,}")
    if d["life_left"] is not None:
        extra_parts.append(f"Life={d['life_left']}%")
    if d["written_str"]:
        extra_parts.append(f"Written={d['written_str']}")
    if d["temp"] is not None:
        extra_parts.append(f"Temp={d['temp']}°C")
    print(f" • {d['dev']} ({d['model']} - {d['size']} - {d['kind']}): {col}{d['health_label']}\033[0m | Bad={d['bad_total']} | {' | '.join(extra_parts)}")

print(f"\n\033[1;36m[2] CPU:\033[0m {cpu_model}")
freq_txt = f"{cur_avg_mhz/1000:.2f} GHz" + (f" / Max {max_mhz/1000:.2f} GHz" if max_mhz else "")
print(f" • {physical_cores} nhân / {logical_cpus} luồng | Tải: {cpu_usage:.1f}% | Xung: {freq_txt} | Load: {load_str} | Temp: {f'{cpu_temp:.0f}°C' if cpu_temp is not None else 'N/A'} | Gov: {cpu_gov}")

print(f"\n\033[1;36m[3] RAM & SWAP:\033[0m")
print(f" • RAM: {ram_used_mb:,} / {ram_total_mb:,} MB ({ram_pct:.1f}%) | Khả dụng: {ram_avail_mb:,} MB | Cache: {ram_cache_mb:,} MB | {ram_summary_hw}")
for s in ram_sticks:
    print(f"   - {s['locator']}: {s['size']} {s['type']} @ {s['speed']} ({s['mfr']} / {s['part']})")
print(f" • Swap: {swap_used_mb:,} / {swap_total_mb:,} MB ({swap_pct:.1f}%) | earlyoom: {'Bật' if earlyoom_active else 'Tắt'}")

print(f"\n\033[1;36m[4] NHẬT KÝ LỖI:\033[0m Tổng {total_err_events:,} sự kiện | Dịch vụ lỗi: {', '.join(failed_names) if failed_names else '0'}")
if err_items:
    print(" • Phân nhóm: " + ", ".join(f"{x['name']} ({x['y']})" for x in err_items[:6]))

print("\n\033[1;31m[5] NGUYÊN NHÂN PHÁT HIỆN:\033[0m")
if issues:
    for i, it in enumerate(issues, 1):
        print(f"  {i}. {it['title']}")
else:
    print("  \033[1;32m✔ Không phát hiện bad sector hay lỗi nghiêm trọng.\033[0m")
if advices:
    print("\n\033[1;33m★ Ý KIẾN & ĐỀ XUẤT XỬ LÝ:\033[0m")
    for a in advices:
        print(f"  -> {a['text']}")

# Chuỗi copy plain-text (đủ thông tin Ổ cứng -> CPU -> RAM -> Ý kiến)
copy_lines = [
    f"BÁO CÁO PHẦN CỨNG & CHẨN ĐOÁN ({now_str})",
    f"Máy: {hostname} | OS: {os_name} | Kernel: {kernel} ({arch}) | Uptime: {uptime_str}",
    f"Điểm sức khỏe: {score}/100 ({verdict}) | Nhiệt độ max: {max_temp:.0f}°C ({max_temp_src})",
    "",
    "1. Ổ CỨNG & S.M.A.R.T:",
]
for d in disks:
    detail = f"SMART {d['health_label']}, Bad={d['bad_total']}"
    if not d["is_nvme"]:
        detail += f" (R:{d['realloc']} P:{d['pending']} U:{d['uncorr']} CRC:{d['crc']})"
    else:
        detail += f" (Spare:{d['spare']}%, Used:{d['used']}%)"
    if d["poh"] is not None:
        detail += f", POH={d['poh']:,}h"
    if d["life_left"] is not None:
        detail += f", Life={d['life_left']}%"
    if d["written_str"]:
        detail += f", Written={d['written_str']}"
    if d["temp"] is not None:
        detail += f", {d['temp']}°C"
    copy_lines.append(f"- {d['dev']} ({d['model']} - {d['size']} - {d['kind']}): {detail}")
    for pt in d["parts"]:
        copy_lines.append(f"  + {pt['mount']} ({pt['fs']}, {pt['fstype']}): {fmt_bytes(pt['used_b'])} / {fmt_bytes(pt['total_b'])} ({pt['used_pct']:.1f}%)")

copy_lines += [
    "",
    "2. CPU:",
    f"- {cpu_model} ({physical_cores} nhân / {logical_cpus} luồng, L3: {l3_cache})",
    f"- Tải: {cpu_usage:.1f}% | Xung: {freq_txt} | Load: {load_str} | Temp: {f'{cpu_temp:.0f}°C' if cpu_temp is not None else 'N/A'} | Gov: {cpu_gov}",
    "",
    "3. RAM & SWAP:",
    f"- RAM: {ram_used_mb:,} / {ram_total_mb:,} MB ({ram_pct:.1f}%) | Khả dụng: {ram_avail_mb:,} MB | Cache: {ram_cache_mb:,} MB | {ram_summary_hw}",
]
for s in ram_sticks:
    copy_lines.append(f"  + {s['locator']}: {s['size']} {s['type']} @ {s['speed']} ({s['mfr']} / {s['part']})")
copy_lines.append(f"- Swap: {swap_used_mb:,} / {swap_total_mb:,} MB ({swap_pct:.1f}%) | earlyoom: {'Bật' if earlyoom_active else 'Tắt'}")
copy_lines += [
    "",
    f"4. NGUYÊN NHÂN PHÁT HIỆN ({len(issues)}):",
]
if issues:
    for it in issues:
        copy_lines.append(f"- {it['title']}")
else:
    copy_lines.append("- Không phát hiện lỗi phần cứng hay lỗi nghiêm trọng.")
if advices:
    copy_lines += ["", "5. Ý KIẾN & ĐỀ XUẤT XỬ LÝ:"]
    for a in advices:
        copy_lines.append(f"- {a['text']}")
copy_text = "\n".join(copy_lines)

# ----------------- 8. DỰNG HTML GIAO DIỆN 3D -----------------
if err_items:
    bar_segments = "".join(
        f'<div class="seg" data-cat="{html.escape(x["id"])}" style="width:{max(x["pct"], 1.0)}%;background:{x["color"]}" '
        f'title="{html.escape(x["name"])}: {x["y"]:,} ({fmt_pct(x["pct"])})"></div>'
        for x in err_items
    )
else:
    bar_segments = '<div class="seg" style="width:100%;background:#00f5d4" title="Hệ thống ổn định: 0 sự cố lỗi"></div>'

disk_rows_overview = []
disk_rows_deep = []
for d in disks:
    bcls = "ok" if (d["health_status"] == "ok" and d["bad_total"] == 0) else ("warn" if d["health_status"] == "unknown" else "crit")
    sub_parts = [f'{d["model"]} • {d["size"]} ({d["kind"]})']
    meta_bits = []
    if d["poh"] is not None:
        meta_bits.append(f'POH: {d["poh"]:,}h')
    if d["cycles"] is not None:
        meta_bits.append(f'{d["cycles"]:,} lần bật')
    if d["life_left"] is not None:
        meta_bits.append(f'Life ~{d["life_left"]}%')
    if d["written_str"]:
        meta_bits.append(f'Ghi {d["written_str"]}')
    if d["temp"] is not None:
        meta_bits.append(f'{d["temp"]}°C')

    stat_col = f'Bad: <b>{d["bad_total"]}</b>'
    if not d["is_nvme"]:
        if d["crc"] > 0:
            stat_col += f' <span class="warn-txt">CRC:{d["crc"]}</span>'
        stat_sub = f'R:{d["realloc"]} P:{d["pending"]} U:{d["uncorr"]}'
    else:
        stat_sub = f'Sp {d["spare"] if d["spare"] is not None else "N/A"}% • Mòn {d["used"] if d["used"] is not None else "N/A"}%'
    if d["temp"] is not None:
        stat_sub += f' • {d["temp"]}°C'

    if d["parts"]:
        top_pt = sorted(d["parts"], key=lambda x: 0 if x["mount"] == "/" else (1 if x["mount"] == "/home" else 2))[0]
        pt_note = f'{top_pt["mount"]}: {fmt_bytes(top_pt["used_b"])}/{fmt_bytes(top_pt["total_b"])} ({top_pt["used_pct"]:.0f}%)'
        meta_bits.append(pt_note)

    disk_rows_overview.append(
        f'<tr data-cat="disk">'
        f'<td><b>{html.escape(d["dev"])}</b><div class="sub">{html.escape(" • ".join(sub_parts))}</div>'
        f'<div class="sub accent-sub">{html.escape(" • ".join(meta_bits))}</div></td>'
        f'<td class="mid"><span class="badge {bcls}">{html.escape(d["health_label"])}</span></td>'
        f'<td class="num">{stat_col}<div class="sub">{html.escape(stat_sub)}</div></td>'
        f'</tr>'
    )

    disk_rows_deep.append(
        f'<div class="hw-card">'
        f'<div class="hw-title"><span>{html.escape(d["dev"])} — {html.escape(d["model"])}</span>'
        f'<span class="badge {bcls}">{html.escape(d["health_label"])}</span></div>'
        f'<div class="hw-grid">'
        f'<div><span>Dung lượng / Loại</span><b>{html.escape(d["size"])} ({html.escape(d["kind"])})</b></div>'
        f'<div><span>Serial</span><b>{html.escape(d["serial"])}</b></div>'
        f'<div><span>Firmware</span><b>{html.escape(d["firmware"])}</b></div>'
        f'<div><span>Giao tiếp</span><b>{html.escape(d["iface"])}</b></div>'
        f'<div><span>Giờ chạy / Lần bật</span><b>{html.escape(fmt_hours(d["poh"]))} / {f"{d[\"cycles\"]:,}" if d["cycles"] is not None else "N/A"}</b></div>'
        f'<div><span>Nhiệt độ ổ</span><b>{f"{d[\"temp\"]}°C" if d["temp"] is not None else "N/A"}</b></div>'
        f'<div><span>Đã ghi / Đã đọc</span><b>{html.escape(d["written_str"] or "N/A")} / {html.escape(d["read_str"] or "N/A")}</b></div>'
        f'<div><span>Tuổi thọ / Bad</span><b>{f"~{d[\"life_left\"]}%" if d["life_left"] is not None else "N/A"} • Bad: {d["bad_total"]}</b></div>'
        f'</div></div>'
    )

part_rows_html = [
    f'<tr><td><code>{html.escape(pt["mount"])}</code><div class="sub">{html.escape(pt["fs"])} ({html.escape(pt["fstype"])})</div></td>'
    f'<td class="num">{fmt_bytes(pt["used_b"])} / {fmt_bytes(pt["total_b"])}</td>'
    f'<td class="num {"warn-txt" if pt["used_pct"]>=85 else "pct"}">{pt["used_pct"]:.1f}%</td></tr>'
    for pt in partitions
]

ram_stick_rows_html = [
    f'<tr><td><b>{html.escape(s["locator"])}</b><div class="sub">{html.escape(s["mfr"])} • {html.escape(s["part"])}</div></td>'
    f'<td class="mid">{html.escape(s["type"])}</td>'
    f'<td class="num"><b>{html.escape(s["size"])}</b><div class="sub">{html.escape(s["speed"])}</div></td></tr>'
    for s in ram_sticks
]

swap_rows_str = ", ".join(f'{os.path.basename(sw["name"])} ({sw["type"]}, {fmt_bytes(sw["size_b"])})' for sw in swap_devs) or f"{swap_total_mb:,} MB"

sensor_rows_html = [
    f'<tr><td>{html.escape(t["label"])}</td><td class="num {"crit-txt" if t["temp"]>=85 else ("warn-txt" if t["temp"]>=75 else "pct")}">{t["temp"]:.1f}°C</td></tr>'
    for t in sorted(raw_temps, key=lambda x: x["temp"], reverse=True)[:14]
]

top_cpu_rows = [
    f'<tr><td><code>{html.escape(p["cmd"])}</code></td><td class="num pct">{p["cpu"]}%</td><td class="num">{p["mem"]}%</td></tr>'
    for p in top_cpu
]
top_ram_rows = [
    f'<tr><td><code>{html.escape(p["cmd"])}</code></td><td class="num pct">{fmt_bytes(p["rss_kb"]*1024)}</td><td class="num">{p["mem"]}%</td></tr>'
    for p in top_ram
]

issue_rows_html = []
for it in issues:
    cat = it["cat"]
    col = "#38bdf8" if it["sev"] == "info" else META.get(cat, ("Khác", "#38bdf8"))[1]
    issue_rows_html.append(
        f'<div class="item-row" data-cat="{html.escape(cat)}">'
        f'<span class="dot" style="background:{col};color:{col}"></span>'
        f'<span>{html.escape(it["title"])}</span></div>'
    )
if not issue_rows_html:
    issue_rows_html.append('<div class="item-row ok-box">✔ Không phát hiện bad sector hay lỗi nghiêm trọng trong nhật ký.</div>')

advice_rows_html = [
    f'<div class="item-row adv" data-cat="{html.escape(a["cat"])}"><span>➜</span><span>{html.escape(a["text"])}</span></div>'
    for a in advices
]

err_table_html = [
    f'<tr data-cat="{html.escape(x["id"])}">'
    f'<td><span class="dot" style="background:{x["color"]};color:{x["color"]}"></span>{html.escape(x["name"])}</td>'
    f'<td class="num">{x["prev"]:,}</td><td class="num">{x["curr"]:,}</td>'
    f'<td class="num pct">{fmt_pct(x["pct"])}</td></tr>'
    for x in err_items
]

crash_table_html = [
    f'<tr><td><code>{html.escape(p)}</code></td><td class="num pct">{c:,}</td></tr>'
    for p, c in crash_procs.most_common(10)
]

# Gán màu cho dòng log
color_map = {x["id"]: x["color"] for x in err_items}
log_lines_html = []
for sl in sample_logs:
    col = color_map.get(sl["cat"], META.get(sl["cat"], ("", "#38bdf8"))[1])
    log_lines_html.append(
        f'<div class="log-ln" data-cat="{html.escape(sl["cat"])}">'
        f'<span class="log-tag" style="border-color:{col};color:{col}">{html.escape(sl["src"])}</span> '
        f'{html.escape(sl["line"])}</div>'
    )

# Build CPU/RAM chips for overview
freq_short = f"{cur_avg_mhz/1000:.2f}" + (f" / {max_mhz/1000:.2f} GHz" if max_mhz else " GHz")
cpu_temp_str = f"{cpu_temp:.0f}°C" if cpu_temp is not None else "N/A"
cpu_temp_cls = "crit-txt" if (cpu_temp or 0) >= 85 else ("warn-txt" if (cpu_temp or 0) >= 75 else "ok-txt")
ram_hw_short = f"{len(ram_sticks)}/{ram_slots_total} khe" if ram_sticks else "Không rõ DMI"
if ram_sticks:
    ts = sorted({s["type"] for s in ram_sticks})
    sp = sorted({s["speed"] for s in ram_sticks if s["speed"] != "N/A"})
    ram_hw_short += f" • {'/'.join(ts)}" + (f" @ {'/'.join(sp)}" if sp else "")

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
  .wrap { display: flex; flex-direction: column; width: 100%; height: 100vh; padding: 11px 14px; gap: 9px; }
  .header {
    display: flex; justify-content: space-between; align-items: center; gap: 14px; flex-shrink: 0;
    padding: 8px 14px; background: var(--card); border: 1px solid var(--border);
    border-radius: 14px; box-shadow: 0 8px 24px rgba(0,0,0,0.35);
  }
  .brand { min-width: 0; }
  .brand h1 {
    margin: 0; font-size: 19px; letter-spacing: 0.6px; line-height: 1.15;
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
    background: rgba(255,255,255,0.045); border: 1px solid rgba(255,255,255,0.1);
    padding: 5px 11px; border-radius: 10px; text-align: right; min-width: 82px;
  }
  .pill .lbl { font-size: 9.5px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.4px; }
  .pill .val { font-size: 16.5px; font-weight: 700; color: var(--accent); font-variant-numeric: tabular-nums; }
  .pill.purple .val { color: #c084fc; }
  .pill.score .val { color: __VERDICT_COL__; }
  .copy-btn {
    border: 1px solid rgba(0,245,212,0.45); background: rgba(0,245,212,0.12); color: #00f5d4;
    border-radius: 10px; padding: 8px 12px; font-size: 12px; font-weight: 600;
    cursor: pointer; transition: all 0.15s ease; white-space: nowrap;
  }
  .copy-btn:hover { background: rgba(0,245,212,0.24); }

  .lang-bar {
    display: flex; height: 11px; flex-shrink: 0; border-radius: 999px; overflow: hidden;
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
    flex: 1; min-height: 0; display: grid;
    grid-template-columns: minmax(265px, 0.86fr) minmax(295px, 0.96fr) minmax(420px, 1.38fr);
    gap: 11px;
  }
  .card {
    display: flex; flex-direction: column; min-height: 0; overflow: hidden;
    background: var(--card); border: 1px solid var(--border); border-radius: 16px;
    padding: 11px 13px; box-shadow: 0 12px 30px rgba(0,0,0,0.42), inset 0 1px 0 rgba(255,255,255,0.06);
  }
  .card-head {
    display: flex; justify-content: space-between; align-items: center;
    gap: 8px; flex-shrink: 0; margin-bottom: 6px; flex-wrap: wrap;
  }
  .card-head h2 { margin: 0; font-size: 13.5px; font-weight: 650; color: #dbe5f0; }
  .hint { font-size: 10.5px; color: var(--muted); }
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
    margin-top: 6px; padding-top: 6px; border-top: 1px solid rgba(255,255,255,0.06);
    max-height: 70px; overflow-y: auto;
  }
  .leg-item {
    display: inline-flex; align-items: center; gap: 5px;
    font-size: 10.5px; color: #c9d1d9; cursor: pointer;
    padding: 2px 7px; border-radius: 999px;
    background: rgba(255,255,255,0.035); border: 1px solid rgba(255,255,255,0.06);
  }
  .leg-item:hover, .leg-item.active { background: rgba(0,245,212,0.14); border-color: rgba(0,245,212,0.45); color: #fff; }
  .leg-item b { color: var(--accent); font-variant-numeric: tabular-nums; }

  .tab-pane { display: none; flex: 1; min-height: 0; flex-direction: column; overflow-y: auto; gap: 9px; padding-right: 3px; }
  .tab-pane.active { display: flex; }

  .sec-title {
    font-size: 10.5px; text-transform: uppercase; letter-spacing: 0.55px;
    color: #94a3b8; font-weight: 700; margin: 1px 0 4px;
    display: flex; align-items: center; gap: 6px;
  }
  .sec-title .step {
    display: inline-flex; align-items: center; justify-content: center;
    width: 15px; height: 15px; border-radius: 4px; font-size: 9.5px;
    background: rgba(0,245,212,0.16); color: #00f5d4;
  }
  table { width: 100%; border-collapse: collapse; font-size: 11.5px; }
  th {
    background: #141c2c; color: var(--muted); font-weight: 600;
    padding: 5px 7px; border-bottom: 1px solid rgba(255,255,255,0.1);
    text-align: left; font-size: 10.5px;
  }
  tbody tr { border-bottom: 1px solid rgba(255,255,255,0.05); transition: background 0.12s ease; }
  tbody tr:hover, tbody tr.active { background: rgba(0, 245, 212, 0.11); }
  td { padding: 5px 7px; vertical-align: middle; }
  td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
  td.mid, th.mid { text-align: center; white-space: nowrap; }
  td.pct { color: var(--accent); font-weight: 700; }
  .sub { font-size: 10px; color: var(--muted); margin-top: 1px; line-height: 1.3; }
  .accent-sub { color: #93c5fd; }
  .ok-txt { color: #4ade80; }
  .warn-txt { color: #facc15; }
  .crit-txt { color: #ff6b81; font-weight: 700; }

  .badge { display: inline-block; padding: 2px 7px; border-radius: 999px; font-size: 10px; font-weight: 700; }
  .badge.ok { background: rgba(74,222,128,0.16); color: #4ade80; border: 1px solid rgba(74,222,128,0.35); }
  .badge.warn { background: rgba(250,204,21,0.16); color: #facc15; border: 1px solid rgba(250,204,21,0.35); }
  .badge.crit { background: rgba(255,77,109,0.2); color: #ff6b81; border: 1px solid rgba(255,77,109,0.45); }

  .hw-box {
    background: rgba(255,255,255,0.03); border: 1px solid rgba(255,255,255,0.08);
    border-radius: 10px; padding: 7px 10px;
  }
  .hw-box .hw-name { font-size: 11.5px; font-weight: 650; color: #e2e8f0; margin-bottom: 4px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .hw-kv { display: grid; grid-template-columns: repeat(4, 1fr); gap: 6px; font-size: 10.5px; }
  .hw-kv span { display: block; color: var(--muted); font-size: 9.5px; }
  .hw-kv b { color: #e6edf3; font-weight: 650; }
  .hw-kv.cols3 { grid-template-columns: repeat(3, 1fr); }

  .hw-card {
    background: rgba(255,255,255,0.03); border: 1px solid rgba(255,255,255,0.08);
    border-radius: 10px; padding: 8px 10px; margin-bottom: 6px;
  }
  .hw-title { display: flex; justify-content: space-between; align-items: center; gap: 6px; font-size: 11.5px; font-weight: 700; margin-bottom: 6px; }
  .hw-grid { display: grid; grid-template-columns: repeat(2, 1fr); gap: 4px 10px; font-size: 11px; }
  .hw-grid span { display: block; color: var(--muted); font-size: 9.5px; }
  .hw-grid b { color: #dbe5f0; word-break: break-word; }
  .split2 { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }

  .chip-grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 6px; }
  .info-chip {
    background: rgba(255,255,255,0.03); border: 1px solid rgba(255,255,255,0.07);
    border-radius: 9px; padding: 5px 8px; font-size: 11px;
  }
  .info-chip .k { color: var(--muted); font-size: 9.5px; }
  .info-chip .v { font-weight: 650; color: #dbe5f0; margin-top: 1px; }

  .item-list { display: flex; flex-direction: column; gap: 4px; }
  .item-row {
    display: flex; align-items: flex-start; gap: 7px; font-size: 11.5px; line-height: 1.36;
    padding: 5px 8px; border-radius: 8px; background: rgba(255,255,255,0.03);
    border: 1px solid rgba(255,255,255,0.06); transition: all 0.12s ease;
  }
  .item-row.active { background: rgba(0,245,212,0.12); border-color: rgba(0,245,212,0.45); }
  .item-row.adv { color: #fde68a; background: rgba(250,204,21,0.06); border-color: rgba(250,204,21,0.18); }
  .item-row.ok-box { color: #4ade80; background: rgba(74,222,128,0.08); border-color: rgba(74,222,128,0.28); }
  .dot {
    display: inline-block; width: 8px; height: 8px; border-radius: 50%;
    flex-shrink: 0; margin-top: 3px; box-shadow: 0 0 8px currentColor;
  }

  .log-box {
    background: #0a0e17; border: 1px solid rgba(255,255,255,0.09); border-radius: 10px;
    padding: 7px; font-family: ui-monospace, SFMono-Regular, monospace; font-size: 10.5px;
    line-height: 1.42; overflow-y: auto; max-height: 270px;
  }
  .log-ln { padding: 3px 4px; border-bottom: 1px solid rgba(255,255,255,0.04); word-break: break-word; color: #c9d1d9; }
  .log-ln.active { background: rgba(0,245,212,0.12); }
  .log-tag { display: inline-block; font-size: 9px; padding: 0 5px; border-radius: 4px; border: 1px solid; margin-right: 4px; }

  ::-webkit-scrollbar { width: 6px; height: 6px; }
  ::-webkit-scrollbar-thumb { background: rgba(255,255,255,0.18); border-radius: 999px; }
  ::-webkit-scrollbar-track { background: transparent; }

  #tooltip {
    position: fixed; pointer-events: none; z-index: 9999; display: none;
    background: rgba(9, 13, 22, 0.96); border: 1px solid rgba(0, 245, 212, 0.45);
    border-radius: 10px; padding: 8px 11px; box-shadow: 0 10px 28px rgba(0,0,0,0.65);
    font-size: 11.5px; color: #f0f6fc; line-height: 1.45; max-width: 320px;
  }
  #tooltip .tt-title { font-weight: 700; display: flex; align-items: center; gap: 6px; margin-bottom: 2px; }
  #tooltip .tt-pct { color: var(--accent); font-weight: 700; }

  @media (max-width: 1120px) {
    html, body { height: auto; overflow: auto; }
    .wrap { height: auto; }
    .main-grid { grid-template-columns: 1fr; }
    .chart-box { height: 300px; }
    .hw-kv { grid-template-columns: repeat(2, 1fr); }
    .split2 { grid-template-columns: 1fr; }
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

    <!-- Column 3: Disk -> CPU -> RAM -> Diagnosis & Advice -->
    <div class="card">
      <div class="card-head">
        <h2>Phần cứng, Chẩn đoán & Ý kiến</h2>
        <div class="toggle-group" id="tabGroup">
          <button class="toggle-btn active" data-tab="overview">Tổng quan</button>
          <button class="toggle-btn" data-tab="hardware">Phần cứng</button>
          <button class="toggle-btn" data-tab="logs">Chi tiết Log</button>
        </div>
      </div>

      <!-- TAB 1: TỔNG QUAN (Ổ CỨNG -> CPU -> RAM -> NGUYÊN NHÂN -> Ý KIẾN) -->
      <div class="tab-pane active" id="tab-overview">
        <div>
          <div class="sec-title"><span class="step">1</span>Ổ cứng & S.M.A.R.T</div>
          <table>
            <thead><tr><th>Thiết bị / Thông số</th><th class="mid">SMART</th><th class="num">Bad / Chi tiết</th></tr></thead>
            <tbody>__DISK_ROWS_OVERVIEW__</tbody>
          </table>
        </div>

        <div class="hw-box" data-cat="kernel">
          <div class="sec-title" style="margin-bottom:3px"><span class="step">2</span>CPU — Vi xử lý</div>
          <div class="hw-name">__CPU_MODEL__</div>
          <div class="hw-kv">
            <div><span>Nhân / Luồng</span><b>__CPU_CORES__</b></div>
            <div><span>Tải / Load</span><b>__CPU_LOAD__</b></div>
            <div><span>Xung TB / Max</span><b>__CPU_FREQ__</b></div>
            <div><span>Nhiệt độ / Gov</span><b class="__CPU_TEMP_CLS__">__CPU_TEMP__</b> <span style="display:inline;color:#8b949e">(__CPU_GOV__)</span></div>
          </div>
        </div>

        <div class="hw-box" data-cat="ram">
          <div class="sec-title" style="margin-bottom:3px"><span class="step">3</span>RAM & Swap</div>
          <div class="hw-kv cols3">
            <div><span>RAM sử dụng</span><b>__RAM_USED__</b></div>
            <div><span>Khả dụng / Cache</span><b>__RAM_AVAIL_CACHE__</b></div>
            <div><span>Cấu hình thanh RAM</span><b>__RAM_HW_SHORT__</b></div>
          </div>
          <div class="sub" style="margin-top:4px">Swap: <b>__SWAP_INFO__</b> • earlyoom: <b>__EARLYOOM__</b></div>
        </div>

        <div class="chip-grid">
          <div class="info-chip"><div class="k">Phiên trước (-b -1)</div><div class="v">__PREV_BOOT_INFO__</div></div>
          <div class="info-chip"><div class="k">Dịch vụ systemd lỗi</div><div class="v">__FAILED_INFO__</div></div>
          <div class="info-chip"><div class="k">Uptime hiện tại</div><div class="v">__UPTIME__</div></div>
        </div>

        <div>
          <div class="sec-title"><span class="step">4</span>Nguyên nhân phát hiện (__ISSUE_COUNT__)</div>
          <div class="item-list">__ISSUE_ROWS__</div>
        </div>

        __ADVICE_BLOCK__
      </div>

      <!-- TAB 2: PHẦN CỨNG SÂU -->
      <div class="tab-pane" id="tab-hardware">
        <div>
          <div class="sec-title">Chi tiết từng ổ cứng</div>
          __DISK_ROWS_DEEP__
        </div>
        <div>
          <div class="sec-title">Phân vùng & Dung lượng (df)</div>
          <table>
            <thead><tr><th>Mount / Thiết bị</th><th class="num">Đã dùng / Tổng</th><th class="num">%</th></tr></thead>
            <tbody>__PART_ROWS__</tbody>
          </table>
        </div>
        <div>
          <div class="sec-title">Chi tiết thanh RAM (dmidecode)</div>
          <table>
            <thead><tr><th>Khe / Hãng & Mã</th><th class="mid">Loại</th><th class="num">Dung lượng / Bus</th></tr></thead>
            <tbody>__RAM_STICK_ROWS__</tbody>
          </table>
          <div class="sub" style="margin-top:3px">Swap chi tiết: __SWAP_DEVS__</div>
        </div>
        <div class="split2">
          <div>
            <div class="sec-title">Top tiến trình CPU</div>
            <table>
              <thead><tr><th>Tiến trình</th><th class="num">CPU</th><th class="num">RAM</th></tr></thead>
              <tbody>__TOP_CPU_ROWS__</tbody>
            </table>
          </div>
          <div>
            <div class="sec-title">Top tiến trình RAM</div>
            <table>
              <thead><tr><th>Tiến trình</th><th class="num">RSS</th><th class="num">%</th></tr></thead>
              <tbody>__TOP_RAM_ROWS__</tbody>
            </table>
          </div>
        </div>
        <div>
          <div class="sec-title">Tất cả cảm biến nhiệt độ</div>
          <table>
            <thead><tr><th>Cảm biến</th><th class="num">Nhiệt độ</th></tr></thead>
            <tbody>__SENSOR_ROWS__</tbody>
          </table>
        </div>
      </div>

      <!-- TAB 3: CHI TIẾT LOG -->
      <div class="tab-pane" id="tab-logs">
        <div>
          <div class="sec-title">Phân loại sự kiện lỗi (-b -1 & -b 0)</div>
          <table>
            <thead><tr><th>Nhóm / Nguồn lỗi</th><th class="num">-b -1</th><th class="num">-b 0</th><th class="num">Tỷ lệ</th></tr></thead>
            <tbody>__ERR_ROWS__</tbody>
          </table>
        </div>
        __CRASH_BLOCK__
        <div>
          <div class="sec-title">Trích đoạn nhật ký (journalctl)</div>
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
  let barMode = ERR_DATA.length >= 2 ? 'errors' : 'health';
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
  const fmtPct = v => (v > 0 && v < 1) ? v.toFixed(2) + '%' : v.toFixed(1) + '%';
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
      r = Math.round(r * k); g = Math.round(g * k); b = Math.round(b * k);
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
    const rx = Math.max(48, Math.min(195, (w - 36) / 2, (h - 46) / (2 * tilt + 0.34)));
    const ry = rx * tilt;
    const irx = rx * 0.53;
    const iry = ry * 0.53;
    const depth = Math.max(22, Math.round(rx * 0.28));
    const cx = w / 2;
    const cy = (h - depth) / 2 + 2;

    const slices = getSlices();
    pieGeom = { cx, cy, rx, irx, tilt, depth, slices };

    const shGrad = ctx.createRadialGradient(cx, cy + depth + 12, irx * 0.3, cx, cy + depth + 12, rx * 1.15);
    shGrad.addColorStop(0, 'rgba(0,0,0,0.62)');
    shGrad.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = shGrad;
    ctx.beginPath();
    ctx.ellipse(cx, cy + depth + 12, rx * 1.15, ry * 1.12, 0, 0, TWO_PI);
    ctx.fill();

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

    const focused = activeCat ? DONUT.find(x => x.id === activeCat) : null;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    if (focused && ERR_DATA.length) {
      ctx.fillStyle = '#e6edf3';
      ctx.font = `700 ${Math.max(18, Math.round(rx * 0.17))}px system-ui, sans-serif`;
      ctx.fillText(fmtPct(focused.pct), cx, cy - 8);
      ctx.fillStyle = focused.color;
      ctx.font = `600 ${Math.max(10.5, Math.round(rx * 0.075))}px system-ui, sans-serif`;
      ctx.fillText(focused.name.replace('Log: ', ''), cx, cy + Math.max(11, Math.round(rx * 0.1)));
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
    barTitle.textContent = barMode === 'errors' ? 'Nguồn lỗi phát hiện (Cột 3D)' : 'Chỉ số sức khỏe phần cứng (3D)';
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
    const padL = 44;
    const padB = 56;
    const approxSlot = Math.max(30, (w - padL - 26) / n);
    const barW = Math.max(15, Math.min(48, approxSlot * 0.54));
    const dx = Math.round(barW * 0.34);
    const dy = -Math.round(barW * 0.24);
    const padR = Math.max(20, dx + 14);
    const padT = Math.max(38, Math.abs(dy) + 26);
    const plotW = Math.max(60, w - padL - padR);
    const plotH = Math.max(80, h - padT - padB);
    const baseY = padT + plotH;
    const slotW = plotW / n;

    ctx.fillStyle = 'rgba(255,255,255,0.03)';
    ctx.beginPath();
    ctx.moveTo(padL, baseY);
    ctx.lineTo(padL + dx, baseY + dy);
    ctx.lineTo(padL + plotW + dx, baseY + dy);
    ctx.lineTo(padL + plotW, baseY);
    ctx.closePath();
    ctx.fill();

    ctx.font = '10px ui-monospace, monospace';
    ctx.textAlign = 'right';
    ctx.textBaseline = 'middle';
    for (let i = 0; i <= 4; i++) {
      const t = i / 4;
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
        tickVal = (isErr && scaleMode === 'log') ? Math.pow(maxVal + 1, t) - 1 : maxVal * t;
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

      if (isAct) { ctx.save(); ctx.shadowColor = d.color; ctx.shadowBlur = 18; }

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

      const valTxt = isErr ? fmtNum(d.y) : `${d.y}${d.unit || '%'}`;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'bottom';
      ctx.fillStyle = isAct ? '#ffffff' : '#dbe5f0';
      ctx.font = `${isAct ? '700' : '600'} 10.5px system-ui, sans-serif`;
      ctx.fillText(valTxt, x + (barW + dx) / 2, topY + dy - 4);

      const lbl = isErr
        ? d.name.replace('Log: ', '').replace(' (nhỏ lẻ)', '').replace(' / ', '/').slice(0, 12)
        : (d.short || d.name).slice(0, 11);
      ctx.save();
      ctx.translate(x + barW / 2, baseY + 11);
      ctx.rotate(-0.36);
      ctx.textAlign = 'right';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = isAct ? '#00f5d4' : '#c9d1d9';
      ctx.font = `${isAct ? '700' : '500'} 10.5px system-ui, sans-serif`;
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
          `Tổng: <b>${fmtNum(d.y)}</b> (-b -1: ${d.prev} | -b 0: ${d.curr})`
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
          `Sự kiện: <b>${fmtNum(d.y)}</b> (<span class="tt-pct">${fmtPct(d.pct)}</span>)`,
          `-b -1: <b>${d.prev}</b> | -b 0: <b>${d.curr}</b>`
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

  document.querySelectorAll('[data-cat]').forEach(el => {
    if (el.classList.contains('leg-item')) return;
    el.addEventListener('mouseenter', () => setActiveCat(el.dataset.cat));
    el.addEventListener('mouseleave', () => setActiveCat(''));
  });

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
    advice_block = f'<div><div class="sec-title"><span class="step">5</span>Ý kiến & Đề xuất xử lý</div><div class="item-list">{"".join(advice_rows_html)}</div></div>'

crash_block = ""
if crash_table_html:
    crash_block = (
        '<div><div class="sec-title">Tiến trình crash / segfault</div>'
        '<table><thead><tr><th>Tiến trình</th><th class="num">Số lần</th></tr></thead>'
        f'<tbody>{"".join(crash_table_html)}</tbody></table></div>'
    )

subtitle = f"{hostname} • {os_name} • Kernel {kernel} ({arch}) • {cpu_model} • {now_str}"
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
    .replace("__DISK_ROWS_OVERVIEW__", "".join(disk_rows_overview) or '<tr><td colspan="3">Không tìm thấy ổ đĩa vật lý</td></tr>')
    .replace("__CPU_MODEL__", html.escape(cpu_model))
    .replace("__CPU_CORES__", f"{physical_cores}C / {logical_cpus}T (L3 {l3_cache})")
    .replace("__CPU_LOAD__", f"{cpu_usage:.1f}% ({load_str})")
    .replace("__CPU_FREQ__", html.escape(freq_short))
    .replace("__CPU_TEMP__", html.escape(cpu_temp_str))
    .replace("__CPU_TEMP_CLS__", cpu_temp_cls)
    .replace("__CPU_GOV__", html.escape(cpu_gov))
    .replace("__RAM_USED__", f"{ram_used_mb:,} / {ram_total_mb:,} MB ({ram_pct:.1f}%)")
    .replace("__RAM_AVAIL_CACHE__", f"{ram_avail_mb:,} / {ram_cache_mb:,} MB")
    .replace("__RAM_HW_SHORT__", html.escape(ram_hw_short))
    .replace("__SWAP_INFO__", f"{swap_used_mb:,} / {swap_total_mb:,} MB ({swap_pct:.1f}%)")
    .replace("__EARLYOOM__", "Bật" if earlyoom_active else "Tắt")
    .replace("__PREV_BOOT_INFO__", "Không có log" if not has_prev else ("Tắt nóng!" if abnormal_shutdown else "Tắt sạch"))
    .replace("__FAILED_INFO__", f"{len(failed_names)} lỗi" if failed_names else "0 lỗi")
    .replace("__UPTIME__", html.escape(uptime_str))
    .replace("__ISSUE_COUNT__", str(len(issues)))
    .replace("__ISSUE_ROWS__", "".join(issue_rows_html))
    .replace("__ADVICE_BLOCK__", advice_block)
    .replace("__DISK_ROWS_DEEP__", "".join(disk_rows_deep) or '<div class="sub">Không có ổ đĩa vật lý</div>')
    .replace("__PART_ROWS__", "".join(part_rows_html) or '<tr><td colspan="3">Không đọc được phân vùng</td></tr>')
    .replace("__RAM_STICK_ROWS__", "".join(ram_stick_rows_html) or '<tr><td colspan="3">Không đọc được chi tiết DMI (thiếu dmidecode hoặc chạy trên VM)</td></tr>')
    .replace("__SWAP_DEVS__", html.escape(swap_rows_str))
    .replace("__TOP_CPU_ROWS__", "".join(top_cpu_rows) or '<tr><td colspan="3">N/A</td></tr>')
    .replace("__TOP_RAM_ROWS__", "".join(top_ram_rows) or '<tr><td colspan="3">N/A</td></tr>')
    .replace("__SENSOR_ROWS__", "".join(sensor_rows_html) or '<tr><td colspan="2">Không đọc được cảm biến</td></tr>')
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
if [ -f "$REPORT_FILE" ]; then
    URL="file://$REPORT_FILE"
    OPENED=0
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
                    "$br" --app="$URL" --start-maximized >/dev/null 2>&1 &
                OPENED=1
                break
            fi
        done
        if [ "$OPENED" -eq 0 ] && command -v firefox >/dev/null 2>&1; then
            sudo -u "$REAL_USER" env DISPLAY="$RUN_DISPLAY" WAYLAND_DISPLAY="$RUN_WAYLAND" \
                XAUTHORITY="$RUN_XAUTH" XDG_RUNTIME_DIR="$RUN_XDG" DBUS_SESSION_BUS_ADDRESS="$RUN_DBUS" \
                firefox --new-window "$URL" >/dev/null 2>&1 &
            OPENED=1
        fi
    elif [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; then
        if command -v google-chrome >/dev/null 2>&1; then
            google-chrome --app="$URL" --start-maximized >/dev/null 2>&1 &
        elif command -v chromium >/dev/null 2>&1; then
            chromium --app="$URL" --start-maximized >/dev/null 2>&1 &
        elif command -v chromium-browser >/dev/null 2>&1; then
            chromium-browser --app="$URL" --start-maximized >/dev/null 2>&1 &
        elif command -v brave-browser >/dev/null 2>&1; then
            brave-browser --app="$URL" --start-maximized >/dev/null 2>&1 &
        elif command -v firefox >/dev/null 2>&1; then
            firefox --new-window "$URL" >/dev/null 2>&1 &
        elif command -v xdg-open >/dev/null 2>&1; then
            xdg-open "$REPORT_FILE" >/dev/null 2>&1 &
        fi
    else
        echo -e "${YELLOW}Không phát hiện giao diện desktop. Mở file HTML trực tiếp tại: ${REPORT_FILE}${NC}"
    fi
fi

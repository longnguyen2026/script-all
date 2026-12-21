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

# Cấp quyền sudo một lần (chạy tốt cả file cục bộ lẫn bash <(curl ...))
if [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}[!] Cần quyền sudo để đọc S.M.A.R.T, RAM (dmidecode) và log hệ thống...${NC}"
    sudo -v
fi

WORK_DIR=$(mktemp -d)
REPORT_FILE="/tmp/sysdiag-report-${REAL_USER}.html"
cleanup() {
    [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}   SYSDIAG 2D - Ổ CỨNG, RAM/CPU QUÁ TẢI & LỖI TREO/ĐỨNG MÁY    ${NC}"
echo -e "${CYAN}================================================================${NC}"

if ! command -v smartctl >/dev/null 2>&1; then
    echo -e "${YELLOW} -> Chưa có smartmontools, đang cài đặt...${NC}"
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq smartmontools
fi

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

# 1. Ổ CỨNG, S.M.A.R.T, SELFTEST & PHÂN VÙNG
echo -e "${CYAN}[1/5] Đang quét ổ cứng, S.M.A.R.T & phân vùng...${NC}"
LC_ALL=C lsblk -d -J -o NAME,TYPE,SIZE,MODEL,ROTA,TRAN,SERIAL > "$WORK_DIR/lsblk.json" 2>/dev/null || echo '{"blockdevices":[]}' > "$WORK_DIR/lsblk.json"
LC_ALL=C df -B1 -P -T > "$WORK_DIR/df.txt" 2>/dev/null || true

mkdir -p "$WORK_DIR/smart"
DISK_NAMES=$(python3 - "$WORK_DIR/lsblk.json" <<'PY'
import json, re, sys
try:
    with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
        data = json.load(f)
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
    SMART_MODE=()
    I_OUT=$(LC_ALL=C $SUDO smartctl -i "$DEV" 2>&1 || true)
    H_OUT=$(LC_ALL=C $SUDO smartctl -H "$DEV" 2>&1 || true)
    A_OUT=$(LC_ALL=C $SUDO smartctl -A "$DEV" 2>&1 || true)
    if ! printf '%s' "$H_OUT" | grep -qiE "overall-health|SMART Health Status"; then
        I_SAT=$(LC_ALL=C $SUDO smartctl -d sat -i "$DEV" 2>&1 || true)
        H_SAT=$(LC_ALL=C $SUDO smartctl -d sat -H "$DEV" 2>&1 || true)
        A_SAT=$(LC_ALL=C $SUDO smartctl -d sat -A "$DEV" 2>&1 || true)
        if printf '%s' "$H_SAT" | grep -qiE "overall-health|SMART Health Status"; then
            SMART_MODE=(-d sat)
            I_OUT="$I_SAT"
            H_OUT="$H_SAT"
            A_OUT="$A_SAT"
        fi
    fi
    T_OUT=$(LC_ALL=C $SUDO smartctl "${SMART_MODE[@]}" -l selftest "$DEV" 2>&1 || true)
    printf '%s\n' "$I_OUT" > "$WORK_DIR/smart/${d}.info"
    printf '%s\n' "$H_OUT" > "$WORK_DIR/smart/${d}.health"
    printf '%s\n' "$A_OUT" > "$WORK_DIR/smart/${d}.attr"
    printf '%s\n' "$T_OUT" > "$WORK_DIR/smart/${d}.selftest"
done

# 2. CPU, THROTTLE & ÁP LỰC (PSI)
echo -e "${CYAN}[2/5] Đang đo CPU, iowait, hạ xung nhiệt & PSI...${NC}"
LC_ALL=C lscpu > "$WORK_DIR/lscpu.txt" 2>/dev/null || true
cat /proc/loadavg > "$WORK_DIR/loadavg.txt" 2>/dev/null || true
cat /proc/cpuinfo > "$WORK_DIR/cpuinfo.txt" 2>/dev/null || true
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor > "$WORK_DIR/cpu_gov.txt" 2>/dev/null || true
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq > "$WORK_DIR/cpu_curfreq.txt" 2>/dev/null || true

: > "$WORK_DIR/throttle.txt"
for tf in /sys/devices/system/cpu/cpu*/thermal_throttle/*_throttle_count; do
    [ -r "$tf" ] || continue
    printf '%s|%s\n' "$(basename "$tf")" "$(cat "$tf" 2>/dev/null || echo 0)" >> "$WORK_DIR/throttle.txt"
done

for pr in cpu memory io; do
    if [ -r "/proc/pressure/$pr" ]; then
        cat "/proc/pressure/$pr" > "$WORK_DIR/psi_${pr}.txt" 2>/dev/null || true
    else
        : > "$WORK_DIR/psi_${pr}.txt"
    fi
done

grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat1.txt" 2>/dev/null || true
sleep 0.5
grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat2.txt" 2>/dev/null || true

{ ps -eo %cpu,%mem,rss,comm --sort=-%cpu --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_cpu.txt" || true

# 3. RAM & SWAP
echo -e "${CYAN}[3/5] Đang đọc RAM, khe nhớ, Swap & tiến trình...${NC}"
cat /proc/meminfo > "$WORK_DIR/meminfo.txt" 2>/dev/null || true
LC_ALL=C swapon --show=NAME,TYPE,SIZE,USED --noheadings --bytes > "$WORK_DIR/swapon.txt" 2>/dev/null || true
if command -v dmidecode >/dev/null 2>&1; then
    LC_ALL=C $SUDO dmidecode -t memory > "$WORK_DIR/dmidecode.txt" 2>/dev/null || true
else
    : > "$WORK_DIR/dmidecode.txt"
fi
{ ps -eo %mem,rss,%cpu,comm --sort=-rss --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_ram.txt" || true

if systemctl is-active --quiet earlyoom 2>/dev/null; then
    echo "active" > "$WORK_DIR/earlyoom.txt"
else
    echo "inactive" > "$WORK_DIR/earlyoom.txt"
fi
[ -d /var/log/journal ] && echo "yes" > "$WORK_DIR/journal_persist.txt" || echo "no" > "$WORK_DIR/journal_persist.txt"
[ -e /opt/kingsoft/wps-office/office6/wpscloudsvr ] && echo "yes" > "$WORK_DIR/wps_bin.txt" || echo "no" > "$WORK_DIR/wps_bin.txt"
LC_ALL=C systemctl --failed --no-legend --plain > "$WORK_DIR/failed_units.txt" 2>/dev/null || true

# 4. CẢM BIẾN NHIỆT ĐỘ
echo -e "${CYAN}[4/5] Đang đọc cảm biến nhiệt độ...${NC}"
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

# 5. PHÂN TÍCH NHẬT KÝ (-b -1, -b 0, kernel -k)
echo -e "${CYAN}[5/5] Đang phân tích lỗi động & nhật ký treo/đứng máy...${NC}"
if LC_ALL=C $SUDO journalctl -b -1 -n 1 --no-pager >/dev/null 2>&1; then
    echo "yes" > "$WORK_DIR/has_prev.txt"
    LC_ALL=C $SUDO journalctl -b -1 --no-pager -o short-iso -n 25000 > "$WORK_DIR/prev_all.log" 2>/dev/null || true
    LC_ALL=C $SUDO journalctl -b -1 --no-pager -o short-iso -p 0..3 -n 5000 > "$WORK_DIR/prev_err.log" 2>/dev/null || true
else
    echo "no" > "$WORK_DIR/has_prev.txt"
    : > "$WORK_DIR/prev_all.log"
    : > "$WORK_DIR/prev_err.log"
fi
LC_ALL=C $SUDO journalctl -b 0 --no-pager -o short-iso -n 15000 > "$WORK_DIR/curr_all.log" 2>/dev/null || true
LC_ALL=C $SUDO journalctl -k -b 0 --no-pager -o short-iso -p 0..4 -n 2000 > "$WORK_DIR/curr_kern.log" 2>/dev/null || true
LC_ALL=C $SUDO journalctl -b 0 --no-pager -o short-iso -p 0..3 -n 4000 > "$WORK_DIR/curr_err.log" 2>/dev/null || true

# Phân tích dữ liệu + in Terminal + tạo HTML 2D gọn gàng
WORK_DIR="$WORK_DIR" REPORT_FILE="$REPORT_FILE" python3 - <<'PYEOF'
import collections
import datetime
import html
import json
import math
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

def fmt_bytes(b):
    if b <= 0:
        return "0 B"
    val = float(b)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if val < 1024 or unit == "TB":
            return f"{val:.1f} {unit}" if unit in ("GB", "TB") else f"{val:.0f} {unit}"
        val /= 1024.0
    return f"{val:.1f} TB"

def fmt_hours(h):
    if h is None:
        return "N/A"
    days = h // 24
    return f"{h:,}h (~{days:,} ngày)" if days >= 1 else f"{h:,}h"

def fmt_pct(v):
    if 0 < v < 1:
        return f"{v:.2f}%"
    return f"{v:.1f}%"

def parse_psi(path):
    txt = read_txt(path)
    out = {"some10": 0.0, "some60": 0.0, "some300": 0.0, "full10": 0.0, "ok": False}
    if not txt:
        return out
    ms = re.search(r"some\s+avg10=([0-9.]+)\s+avg60=([0-9.]+)\s+avg300=([0-9.]+)", txt)
    if ms:
        out["some10"] = float(ms.group(1))
        out["some60"] = float(ms.group(2))
        out["some300"] = float(ms.group(3))
        out["ok"] = True
    mf = re.search(r"full\s+avg10=([0-9.]+)", txt)
    if mf:
        out["full10"] = float(mf.group(1))
    return out

def svg_ring(pct, color, label_top, label_sub="", size=68, stroke=7):
    pct_c = max(0.0, min(100.0, float(pct)))
    r = (size - stroke) / 2.0
    circ = 2.0 * math.pi * r
    dash = circ * (pct_c / 100.0)
    cx = size / 2.0
    ty = cx + (1 if not label_sub else -4)
    sub_svg = ""
    if label_sub:
        sub_svg = (
            f'<text x="{cx:.1f}" y="{cx + 10.5:.1f}" text-anchor="middle" '
            f'fill="#94a3b8" font-size="8.8" font-weight="600">{html.escape(label_sub)}</text>'
        )
    fsize = 13.5 if size >= 64 else 11.5
    return (
        f'<svg width="{size}" height="{size}" viewBox="0 0 {size} {size}" class="ring-svg">'
        f'<circle cx="{cx:.1f}" cy="{cx:.1f}" r="{r:.2f}" fill="none" stroke="rgba(255,255,255,0.09)" stroke-width="{stroke}"/>'
        f'<circle cx="{cx:.1f}" cy="{cx:.1f}" r="{r:.2f}" fill="none" stroke="{color}" stroke-width="{stroke}" '
        f'stroke-linecap="round" stroke-dasharray="{dash:.2f} {circ:.2f}" transform="rotate(-90 {cx:.1f} {cx:.1f})"/>'
        f'<text x="{cx:.1f}" y="{ty:.1f}" text-anchor="middle" dominant-baseline="middle" fill="#f1f5f9" '
        f'font-size="{fsize}" font-weight="800">{html.escape(label_top)}</text>'
        f'{sub_svg}</svg>'
    )

def badge_cls(status):
    if status == "ok":
        return "ok"
    if status == "warn":
        return "warn"
    return "crit"

def color_for(status):
    if status == "ok":
        return "#22c55e"
    if status == "warn":
        return "#eab308"
    return "#ef4444"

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

# ----------------- 1. CẢM BIẾN NHIỆT ĐỘ -----------------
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
cpu_temp_disp = f"{cpu_temp:.0f}°C" if cpu_temp is not None else "N/A"

# ----------------- 2. Ổ CỨNG & PHÂN VÙNG -----------------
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
        "used_pct": used_pct, "mount": mount,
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
    rota = str(b.get("rota", "")).lower() in ("true", "1")
    serial = str(b.get("serial") or "").strip()
    is_nvme = name.startswith("nvme")
    disk_kind = "NVMe" if is_nvme else ("HDD" if rota else "SSD")
    if tran and tran not in disk_kind:
        disk_kind = f"{disk_kind}/{tran}"

    i_txt = read_txt(wd / "smart" / f"{name}.info")
    h_txt = read_txt(wd / "smart" / f"{name}.health")
    a_txt = read_txt(wd / "smart" / f"{name}.attr")
    st_txt = read_txt(wd / "smart" / f"{name}.selftest")

    def grab_info(pat):
        m = re.search(pat, i_txt, re.I)
        return m.group(1).strip() if m else ""

    fw = grab_info(r"Firmware Version:\s*([^\r\n]+)")
    if not serial:
        serial = grab_info(r"Serial Number:\s*([^\r\n]+)")
    iface = grab_info(r"SATA Version is:\s*([^\r\n]+)")
    if iface:
        iface = re.sub(r"\s*\(current:\s*", " → ", iface).rstrip(")")

    selftest_str = "Chưa ghi nhận"
    m_st = re.search(r"(?m)^#\s*1\s+(.+?)\s{2,}(.+?)\s{2,}(\d+%)\s+(\d+)", st_txt)
    if m_st:
        selftest_str = f"{m_st.group(1).strip()}: {m_st.group(2).strip()} ({m_st.group(4)}h)"
    elif "no self-tests" in st_txt.lower():
        selftest_str = "Chưa chạy self-test"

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
        "is_nvme": is_nvme, "is_hdd": rota and not is_nvme,
        "serial": serial or "N/A", "firmware": fw or "N/A",
        "iface": iface or ("PCIe NVMe" if is_nvme else (tran or "N/A")),
        "health_label": health_label, "health_status": health_status,
        "selftest": selftest_str,
        "bad_total": 0, "realloc": 0, "pending": 0, "uncorr": 0,
        "reported_uncorr": 0, "crc": 0,
        "spare": None, "spare_thresh": 10, "used": None, "life_left": None,
        "err_log": 0, "unsafe_shutdowns": 0,
        "temp": None, "poh": None, "cycles": None,
        "written_str": "", "read_str": "",
        "disk_score": 100, "disk_status": "ok",
        "parts": sorted(part_by_disk.get(name, []), key=lambda x: 0 if x["mount"] == "/" else (1 if x["mount"] == "/home" else 2)),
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
        m = re.search(r"(?m)^Temperature\s*:\s*([0-9]+)\s*Celsius", a_txt, re.I)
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
            raw_num = first_int(" ".join(parts[9:]))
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

# ----------------- 3. CPU, THROTTLE & PSI -----------------
psi_cpu = parse_psi(wd / "psi_cpu.txt")
psi_mem = parse_psi(wd / "psi_memory.txt")
psi_io = parse_psi(w

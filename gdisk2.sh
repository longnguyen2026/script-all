#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/local/sbin:/usr/sbin:/sbin:$PATH"

RED='\033[1;31m'; GREEN='\033[1;32m'; YELLOW='\033[1;33m'; CYAN='\033[1;36m'; NC='\033[0m'

if [ "$EUID" -eq 0 ]; then
    SUDO=""
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then REAL_USER="$SUDO_USER"; else REAL_USER="root"; fi
else
    SUDO="sudo"; REAL_USER="$(id -un)"
fi

command -v python3 >/dev/null 2>&1 || { echo -e "${RED}Lỗi: Thiếu python3.${NC}"; exit 1; }
if [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}[!] Cần quyền sudo để đọc S.M.A.R.T, RAM (dmidecode) và log hệ thống...${NC}"
    sudo -v
fi

WORK_DIR=$(mktemp -d)
REPORT_FILE="/tmp/sysdiag-report-${REAL_USER}.html"
cleanup() { [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"; }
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

# 1. Ổ CỨNG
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
            SMART_MODE=(-d sat); I_OUT="$I_SAT"; H_OUT="$H_SAT"; A_OUT="$A_SAT"
        fi
    fi
    T_OUT=$(LC_ALL=C $SUDO smartctl "${SMART_MODE[@]}" -l selftest "$DEV" 2>&1 || true)
    printf '%s\n' "$I_OUT" > "$WORK_DIR/smart/${d}.info"
    printf '%s\n' "$H_OUT" > "$WORK_DIR/smart/${d}.health"
    printf '%s\n' "$A_OUT" > "$WORK_DIR/smart/${d}.attr"
    printf '%s\n' "$T_OUT" > "$WORK_DIR/smart/${d}.selftest"
done

# 2. CPU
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
    if [ -r "/proc/pressure/$pr" ]; then cat "/proc/pressure/$pr" > "$WORK_DIR/psi_${pr}.txt" 2>/dev/null || true
    else : > "$WORK_DIR/psi_${pr}.txt"; fi
done

grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat1.txt" 2>/dev/null || true
sleep 0.5
grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat2.txt" 2>/dev/null || true

{ ps -eo %cpu,%mem,rss,comm --sort=-%cpu --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_cpu.txt" || true

# 3. RAM
echo -e "${CYAN}[3/5] Đang đọc RAM, khe nhớ, Swap & tiến trình...${NC}"
cat /proc/meminfo > "$WORK_DIR/meminfo.txt" 2>/dev/null || true
LC_ALL=C swapon --show=NAME,TYPE,SIZE,USED --noheadings --bytes > "$WORK_DIR/swapon.txt" 2>/dev/null || true
if command -v dmidecode >/dev/null 2>&1; then
    LC_ALL=C $SUDO dmidecode -t memory > "$WORK_DIR/dmidecode.txt" 2>/dev/null || true
else : > "$WORK_DIR/dmidecode.txt"; fi
{ ps -eo %mem,rss,%cpu,comm --sort=-rss --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_ram.txt" || true

systemctl is-active --quiet earlyoom 2>/dev/null && echo "active" > "$WORK_DIR/earlyoom.txt" || echo "inactive" > "$WORK_DIR/earlyoom.txt"
[ -d /var/log/journal ] && echo "yes" > "$WORK_DIR/journal_persist.txt" || echo "no" > "$WORK_DIR/journal_persist.txt"
[ -e /opt/kingsoft/wps-office/office6/wpscloudsvr ] && echo "yes" > "$WORK_DIR/wps_bin.txt" || echo "no" > "$WORK_DIR/wps_bin.txt"
LC_ALL=C systemctl --failed --no-legend --plain > "$WORK_DIR/failed_units.txt" 2>/dev/null || true

# 4. NHIỆT ĐỘ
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

# 5. LOG
echo -e "${CYAN}[5/5] Đang phân tích lỗi động & nhật ký treo/đứng máy...${NC}"
if LC_ALL=C $SUDO journalctl -b -1 -n 1 --no-pager >/dev/null 2>&1; then
    echo "yes" > "$WORK_DIR/has_prev.txt"
    LC_ALL=C $SUDO journalctl -b -1 --no-pager -o short-iso -n 25000 > "$WORK_DIR/prev_all.log" 2>/dev/null || true
    LC_ALL=C $SUDO journalctl -b -1 --no-pager -o short-iso -p 0..3 -n 5000 > "$WORK_DIR/prev_err.log" 2>/dev/null || true
else
    echo "no" > "$WORK_DIR/has_prev.txt"; : > "$WORK_DIR/prev_all.log"; : > "$WORK_DIR/prev_err.log"
fi
LC_ALL=C $SUDO journalctl -b 0 --no-pager -o short-iso -n 15000 > "$WORK_DIR/curr_all.log" 2>/dev/null || true
LC_ALL=C $SUDO journalctl -k -b 0 --no-pager -o short-iso -p 0..4 -n 2000 > "$WORK_DIR/curr_kern.log" 2>/dev/null || true
LC_ALL=C $SUDO journalctl -b 0 --no-pager -o short-iso -p 0..3 -n 4000 > "$WORK_DIR/curr_err.log" 2>/dev/null || true

WORK_DIR="$WORK_DIR" REPORT_FILE="$REPORT_FILE" python3 - <<'PYEOF'
import collections, datetime, html, json, math, os, pathlib, re

wd = pathlib.Path(os.environ["WORK_DIR"])
report_file = os.environ["REPORT_FILE"]

def read_txt(path, default=""):
    try: return pathlib.Path(path).read_text(encoding="utf-8", errors="replace").strip()
    except Exception: return default

def first_int(text, default=0):
    if text is None: return default
    m = re.search(r"([0-9][0-9,]*)", str(text))
    if not m: return default
    try: return int(m.group(1).replace(",", ""))
    except ValueError: return default

def fmt_bytes(b):
    if b <= 0: return "0 B"
    val = float(b)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if val < 1024 or unit == "TB":
            return f"{val:.1f} {unit}" if unit in ("GB", "TB") else f"{val:.0f} {unit}"
        val /= 1024.0
    return f"{val:.1f} TB"

def fmt_hours(h):
    if h is None: return "N/A"
    d = h // 24
    return f"{h:,}h (~{d:,} ngày)" if d >= 1 else f"{h:,}h"

def fmt_pct(v):
    return f"{v:.2f}%" if 0 < v < 1 else f"{v:.1f}%"

def parse_psi(path):
    txt = read_txt(path)
    out = {"some10": 0.0, "some60": 0.0, "some300": 0.0, "full10": 0.0, "ok": False}
    if not txt: return out
    ms = re.search(r"some\s+avg10=([0-9.]+)\s+avg60=([0-9.]+)\s+avg300=([0-9.]+)", txt)
    if ms:
        out["some10"] = float(ms.group(1)); out["some60"] = float(ms.group(2))
        out["some300"] = float(ms.group(3)); out["ok"] = True
    mf = re.search(r"full\s+avg10=([0-9.]+)", txt)
    if mf: out["full10"] = float(mf.group(1))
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
        sub_svg = (f'<text x="{cx:.1f}" y="{cx + 10.5:.1f}" text-anchor="middle" '
                   f'fill="#94a3b8" font-size="8.8" font-weight="600">{html.escape(label_sub)}</text>')
    fsize = 13.5 if size >= 64 else 11.5
    return (f'<svg width="{size}" height="{size}" viewBox="0 0 {size} {size}" class="ring-svg">'
            f'<circle cx="{cx:.1f}" cy="{cx:.1f}" r="{r:.2f}" fill="none" stroke="rgba(255,255,255,0.09)" stroke-width="{stroke}"/>'
            f'<circle cx="{cx:.1f}" cy="{cx:.1f}" r="{r:.2f}" fill="none" stroke="{color}" stroke-width="{stroke}" '
            f'stroke-linecap="round" stroke-dasharray="{dash:.2f} {circ:.2f}" transform="rotate(-90 {cx:.1f} {cx:.1f})"/>'
            f'<text x="{cx:.1f}" y="{ty:.1f}" text-anchor="middle" dominant-baseline="middle" fill="#f1f5f9" '
            f'font-size="{fsize}" font-weight="800">{html.escape(label_top)}</text>{sub_svg}</svg>')

def badge_cls(s): return "ok" if s == "ok" else ("warn" if s == "warn" else "crit")
def color_for(s): return "#22c55e" if s == "ok" else ("#eab308" if s == "warn" else "#ef4444")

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

# ===== 1. TEMPS =====
raw_temps, cpu_temp, cpu_temp_src = [], None, ""
for line in read_txt(wd / "temps.txt").splitlines():
    parts = line.split("|", 2)
    if len(parts) != 3: continue
    _, lbl, raw_t = parts
    try: val = int(raw_t.strip())
    except ValueError: continue
    if 0 < val < 150000: c = val / 1000.0
    elif 0 < val < 150: c = float(val)
    else: continue
    lbl_s = lbl.strip()
    raw_temps.append({"kind": parts[0], "label": lbl_s, "temp": round(c, 1)})
    ll = lbl_s.lower()
    if any(k in ll for k in ("x86_pkg_temp", "package id 0", "tctl", "tdie")):
        if cpu_temp is None or c > cpu_temp: cpu_temp, cpu_temp_src = round(c, 1), lbl_s
if cpu_temp is None:
    for t in raw_temps:
        if any(k in t["label"].lower() for k in ("coretemp", "k10temp", "zenpower", "cpu")):
            if cpu_temp is None or t["temp"] > cpu_temp: cpu_temp, cpu_temp_src = t["temp"], t["label"]
cpu_temp_disp = f"{cpu_temp:.0f}°C" if cpu_temp is not None else "N/A"

# ===== 2. DISKS =====
partitions, part_by_disk = [], collections.defaultdict(list)
skip_fs = {"tmpfs","devtmpfs","squashfs","overlay","efivarfs","proc","sysfs","cgroup","cgroup2","ramfs","fuse.portal","fuse.gvfsd-fuse","autofs"}
seen_mounts = set()
for ln in read_txt(wd / "df.txt").splitlines()[1:]:
    p = ln.split()
    if len(p) < 7: continue
    fs, fstype, total_s, used_s, avail_s, _ = p[:6]
    mount = " ".join(p[6:])
    if fstype in skip_fs or not fs.startswith("/dev/") or fs.startswith("/dev/loop"): continue
    if (fs, mount) in seen_mounts: continue
    seen_mounts.add((fs, mount))
    try: tot_b, used_b, avail_b = int(total_s), int(used_s), int(avail_s)
    except ValueError: continue
    used_pct = round(used_b / tot_b * 100, 1) if tot_b else 0.0
    m_dk = re.match(r"^/dev/(nvme\d+n\d+|mmcblk\d+|[a-z]+)", fs)
    dk = m_dk.group(1) if m_dk else ""
    rec = {"fs": fs, "disk": dk, "fstype": fstype, "total_b": tot_b, "used_b": used_b,
           "avail_b": avail_b, "used_pct": used_pct, "mount": mount}
    partitions.append(rec)
    if dk: part_by_disk[dk].append(rec)

disks = []
try: lsblk_data = json.loads(read_txt(wd / "lsblk.json", '{"blockdevices":[]}'))
except Exception: lsblk_data = {"blockdevices": []}

for b in lsblk_data.get("blockdevices", []):
    name = str(b.get("name", ""))
    if b.get("type") != "disk" or re.match(r"^(zram|loop|ram|sr)", name): continue
    dev = f"/dev/{name}"
    size = str(b.get("size") or "N/A").strip()
    model = str(b.get("model") or "Không rõ model").strip()
    tran = str(b.get("tran") or "").upper()
    rota = str(b.get("rota", "")).lower() in ("true", "1")
    serial = str(b.get("serial") or "").strip()
    is_nvme = name.startswith("nvme")
    disk_kind = "NVMe" if is_nvme else ("HDD" if rota else "SSD")
    if tran and tran not in disk_kind: disk_kind = f"{disk_kind}/{tran}"

    i_txt = read_txt(wd / "smart" / f"{name}.info")
    h_txt = read_txt(wd / "smart" / f"{name}.health")
    a_txt = read_txt(wd / "smart" / f"{name}.attr")
    st_txt = read_txt(wd / "smart" / f"{name}.selftest")

    def grab_info(pat):
        m = re.search(pat, i_txt, re.I)
        return m.group(1).strip() if m else ""

    fw = grab_info(r"Firmware Version:\s*([^\r\n]+)")
    if not serial: serial = grab_info(r"Serial Number:\s*([^\r\n]+)")
    iface = grab_info(r"SATA Version is:\s*([^\r\n]+)")
    if iface: iface = re.sub(r"\s*\(current:\s*", " → ", iface).rstrip(")")

    selftest_str = "Chưa ghi nhận"
    m_st = re.search(r"(?m)^#\s*1\s+(.+?)\s{2,}(.+?)\s{2,}(\d+%)\s+(\d+)", st_txt)
    if m_st: selftest_str = f"{m_st.group(1).strip()}: {m_st.group(2).strip()} ({m_st.group(4)}h)"
    elif "no self-tests" in st_txt.lower(): selftest_str = "Chưa chạy self-test"

    m_h = re.search(r"(?:overall-health[^:]*|SMART Health Status)\s*:\s*([^\r\n]+)", h_txt, re.I)
    health_raw = m_h.group(1).strip() if m_h else "Không đọc được"
    hu = health_raw.upper()
    if "PASSED" in hu or hu == "OK": health_status, health_label = "ok", health_raw
    elif health_raw == "Không đọc được": health_status, health_label = "unknown", "Không đọc được"
    else: health_status, health_label = "fail", health_raw

    d_info = {
        "dev": dev, "name": name, "model": model, "size": size, "kind": disk_kind,
        "is_nvme": is_nvme, "is_hdd": rota and not is_nvme,
        "serial": serial or "N/A", "firmware": fw or "N/A",
        "iface": iface or ("PCIe NVMe" if is_nvme else (tran or "N/A")),
        "health_label": health_label, "health_status": health_status, "selftest": selftest_str,
        "bad_total": 0, "realloc": 0, "pending": 0, "uncorr": 0, "reported_uncorr": 0, "crc": 0,
        "spare": None, "spare_thresh": 10, "used": None, "life_left": None,
        "err_log": 0, "unsafe_shutdowns": 0, "temp": None, "poh": None, "cycles": None,
        "written_str": "", "read_str": "", "disk_score": 100, "disk_status": "ok",
        "parts": sorted(part_by_disk.get(name, []), key=lambda x: 0 if x["mount"]=="/" else (1 if x["mount"]=="/home" else 2)),
    }

    if is_nvme:
        m = re.search(r"Media and Data Integrity Errors\s*:\s*([0-9,]+)", a_txt, re.I); d_info["bad_total"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Error Information Log Entries\s*:\s*([0-9,]+)", a_txt, re.I); d_info["err_log"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Available Spare\s*:\s*([0-9]+)\s*%", a_txt, re.I); d_info["spare"] = int(m.group(1)) if m else None
        m = re.search(r"Available Spare Threshold\s*:\s*([0-9]+)\s*%", a_txt, re.I); d_info["spare_thresh"] = int(m.group(1)) if m else 10
        m = re.search(r"Percentage Used\s*:\s*([0-9]+)\s*%", a_txt, re.I)
        if m: d_info["used"] = int(m.group(1)); d_info["life_left"] = max(0, 100 - d_info["used"])
        m = re.search(r"Unsafe Shutdowns\s*:\s*([0-9,]+)", a_txt, re.I); d_info["unsafe_shutdowns"] = first_int(m.group(1)) if m else 0
        m = re.search(r"Power Cycles\s*:\s*([0-9,]+)", a_txt, re.I); d_info["cycles"] = first_int(m.group(1)) if m else None
        m = re.search(r"Power On Hours\s*:\s*([0-9,]+)", a_txt, re.I); d_info["poh"] = first_int(m.group(1)) if m else None
        m = re.search(r"Data Units Written\s*:[^\[]+\[([^\]]+)\]", a_txt, re.I)
        if m: d_info["written_str"] = m.group(1).strip()
        m = re.search(r"Data Units Read\s*:[^\[]+\[([^\]]+)\]", a_txt, re.I)
        if m: d_info["read_str"] = m.group(1).strip()
        m = re.search(r"(?m)^Temperature\s*:\s*([0-9]+)\s*Celsius", a_txt, re.I)
        if m and 0 < int(m.group(1)) < 120: d_info["temp"] = int(m.group(1))
    else:
        for line in a_txt.splitlines():
            parts = line.split()
            if len(parts) < 10 or not parts[0].isdigit(): continue
            aid, aname, al, val_col = int(parts[0]), parts[1], parts[1].lower(), parts[3]
            raw_num = first_int(" ".join(parts[9:]))
            if aid == 5 or aname == "Reallocated_Sector_Ct": d_info["realloc"] = raw_num
            elif aid == 197 or aname == "Current_Pending_Sector": d_info["pending"] = raw_num
            elif aid == 198 or aname == "Offline_Uncorrectable": d_info["uncorr"] = raw_num
            elif aid == 187 or aname == "Reported_Uncorrect": d_info["reported_uncorr"] = raw_num
            elif aid == 199 or aname == "UDMA_CRC_Error_Count": d_info["crc"] = raw_num
            elif aid in (194, 190) or aname in ("Temperature_Celsius", "Airflow_Temperature_Cel"):
                if d_info["temp"] is None and 0 < raw_num < 120: d_info["temp"] = raw_num
            elif aid == 9 or aname == "Power_On_Hours": d_info["poh"] = raw_num
            elif aid == 12 or aname == "Power_Cycle_Count": d_info["cycles"] = raw_num
            elif "temp" not in al and aid in (177, 202, 231, 233):
                if any(k in al for k in ("life_left","lifetime_remain","wearout","remaining_lifetime","wear_leveling")):
                    if val_col.isdigit() and 0 < int(val_col) <= 100 and d_info["life_left"] is None:
                        d_info["life_left"] = int(val_col); d_info["used"] = max(0, 100 - d_info["life_left"])
                elif "percentage_used" in al or "endurance" in al:
                    if 0 <= raw_num <= 100 and d_info["used"] is None:
                        d_info["used"] = raw_num; d_info["life_left"] = max(0, 100 - raw_num)
            elif any(k in al for k in ("total_lbas_written","host_writes","total_writes","lifetime_writes")):
                if not d_info["written_str"] and raw_num > 0:
                    if "32mib" in al: gb = raw_num * 32 / 1024.0
                    elif "gib" in al: gb = raw_num * 1.07374
                    elif "lba" in al: gb = raw_num * 512.0 / (1024**3)
                    else: gb = 0.0
                    if gb >= 1024: d_info["written_str"] = f"{gb/1024:.2f} TB"
                    elif gb >= 1: d_info["written_str"] = f"{gb:.1f} GB"
            elif any(k in al for k in ("total_lbas_read","host_reads","total_reads")):
                if not d_info["read_str"] and raw_num > 0:
                    if "32mib" in al: gb = raw_num * 32 / 1024.0
                    elif "gib" in al: gb = raw_num * 1.07374
                    elif "lba" in al: gb = raw_num * 512.0 / (1024**3)
                    else: gb = 0.0
                    if gb >= 1024: d_info["read_str"] = f"{gb/1024:.2f} TB"
                    elif gb >= 1: d_info["read_str"] = f"{gb:.1f} GB"
        d_info["bad_total"] = d_info["realloc"] + d_info["pending"] + d_info["uncorr"]

    if d_info["temp"] is not None:
        raw_temps.append({"kind": "disk", "label": f"Disk {name} ({model[:18]})", "temp": float(d_info["temp"])})
    disks.append(d_info)

# ===== 3. CPU/PSI =====
psi_cpu = parse_psi(wd / "psi_cpu.txt")
psi_mem = parse_psi(wd / "psi_memory.txt")
psi_io = parse_psi(wd / "psi_io.txt")

lscpu_map = {}
for ln in read_txt(wd / "lscpu.txt").splitlines():
    if ":" in ln: k, v = ln.split(":", 1); lscpu_map[k.strip().lower()] = v.strip()

cpu_model = lscpu_map.get("model name", "")
if not cpu_model:
    m_cm = re.search(r"(?m)^model name\s*:\s*(.+)$", read_txt(wd / "cpuinfo.txt"))
    cpu_model = m_cm.group(1).strip() if m_cm else "Không rõ CPU"

sockets = first_int(lscpu_map.get("socket(s)"), 1) or 1
cores_per_socket = first_int(lscpu_map.get("core(s) per socket"), 0)
threads_per_core = first_int(lscpu_map.get("thread(s) per core"), 1) or 1
logical_cpus = first_int(lscpu_map.get("cpu(s)"), os.cpu_count() or 1) or 1
physical_cores = cores_per_socket * sockets if cores_per_socket else max(1, logical_cpus // threads_per_core)
l3_cache = re.sub(r"\s*\(\d+\s+instances?\)", "", lscpu_map.get("l3 cache", "N/A"))
cpu_gov = read_txt(wd / "cpu_gov.txt", "N/A")

max_mhz = 0.0
m_max = re.search(r"([0-9]+(?:\.[0-9]+)?)", lscpu_map.get("cpu max mhz", ""))
if m_max: max_mhz = float(m_max.group(1))

cur_freqs = []
for ln in read_txt(wd / "cpu_curfreq.txt").splitlines():
    try: cur_freqs.append(int(ln.strip()) / 1000.0)
    except ValueError: pass
if not cur_freqs:
    for m_f in re.findall(r"(?m)^cpu MHz\s*:\s*([0-9.]+)", read_txt(wd / "cpuinfo.txt")):
        cur_freqs.append(float(m_f))
cur_avg_mhz = sum(cur_freqs) / len(cur_freqs) if cur_freqs else 0.0

pkg_throttle, core_throttle = 0, 0
for ln in read_txt(wd / "throttle.txt").splitlines():
    if "|" not in ln: continue
    k, v = ln.split("|", 1); cnt = first_int(v)
    if "package_throttle" in k: pkg_throttle = max(pkg_throttle, cnt)
    elif "core_throttle" in k: core_throttle = max(core_throttle, cnt)

def parse_cpu_stat(path):
    p = read_txt(path).split()
    if len(p) >= 6 and p[0] == "cpu":
        f = [int(x) for x in p[1:11] if x.isdigit()]
        while len(f) < 8: f.append(0)
        u, sy, idl, iow, stl = f[0]+f[1], f[2]+f[5]+f[6], f[3], f[4], f[7]
        return u, sy, idl, iow, stl, u+sy+idl+iow+stl
    return 0, 0, 0, 0, 0, 0

u1, s1, id1, io1, st1, t1 = parse_cpu_stat(wd / "cpu_stat1.txt")
u2, s2, id2, io2, st2, t2 = parse_cpu_stat(wd / "cpu_stat2.txt")
dt = t2 - t1
if dt > 0:
    cpu_user_pct = round(max(0.0, (u2-u1)/dt*100.0), 1)
    cpu_sys_pct = round(max(0.0, ((s2-s1)+(st2-st1))/dt*100.0), 1)
    cpu_iow_pct = round(max(0.0, (io2-io1)/dt*100.0), 1)
    cpu_usage = round(min(100.0, cpu_user_pct + cpu_sys_pct), 1)
    cpu_idle_pct = round(max(0.0, 100.0 - cpu_user_pct - cpu_sys_pct - cpu_iow_pct), 1)
else:
    cpu_user_pct = cpu_sys_pct = cpu_iow_pct = cpu_usage = 0.0; cpu_idle_pct = 100.0

load_parts = read_txt(wd / "loadavg.txt").split()
load_str = " / ".join(load_parts[:3]) if len(load_parts) >= 3 else "N/A"
load_1m = float(load_parts[0]) if load_parts else 0.0

top_cpu = []
for ln in read_txt(wd / "top_cpu.txt").splitlines():
    p = ln.split(None, 3)
    if len(p) == 4 and p[3] not in ("ps", "head"):
        top_cpu.append({"cpu": p[0], "mem": p[1], "rss_kb": first_int(p[2]), "cmd": p[3]})
top_cpu = top_cpu[:4]

# ===== 4. RAM =====
meminfo = {}
for ln in read_txt(wd / "meminfo.txt").splitlines():
    if ":" in ln: k, v = ln.split(":", 1); meminfo[k.strip()] = first_int(v)

ram_total_kb = meminfo.get("MemTotal", 0)
ram_avail_kb = meminfo.get("MemAvailable", 0)
ram_free_kb = meminfo.get("MemFree", 0)
ram_cache_kb = meminfo.get("Buffers", 0) + meminfo.get("Cached", 0) + meminfo.get("SReclaimable", 0)
ram_slab_kb = meminfo.get("Slab", 0)
ram_used_kb = max(0, ram_total_kb - ram_avail_kb)
ram_reclaim_kb = max(0, ram_avail_kb - ram_free_kb) if ram_avail_kb >= ram_free_kb else 0

ram_total_mb = round(ram_total_kb / 1024); ram_used_mb = round(ram_used_kb / 1024)
ram_avail_mb = round(ram_avail_kb / 1024); ram_cache_mb = round(ram_cache_kb / 1024)
ram_slab_mb = round(ram_slab_kb / 1024)
ram_pct = round(ram_used_kb / ram_total_kb * 100.0, 1) if ram_total_kb else 0.0
ram_reclaim_pct = round(ram_reclaim_kb / ram_total_kb * 100.0, 1) if ram_total_kb else 0.0
ram_total_gb = round(ram_total_kb / (1024**2), 1)

swap_total_mb = round(meminfo.get("SwapTotal", 0) / 1024)
swap_free_mb = round(meminfo.get("SwapFree", 0) / 1024)
swap_used_mb = max(0, swap_total_mb - swap_free_mb)
swap_pct = round(swap_used_mb / swap_total_mb * 100.0, 1) if swap_total_mb else 0.0

swap_devs = []
for ln in read_txt(wd / "swapon.txt").splitlines():
    p = ln.split()
    if len(p) >= 4:
        swap_devs.append({"name": p[0], "type": p[1], "size_b": first_int(p[2]), "used_b": first_int(p[3])})

dmi_txt = read_txt(wd / "dmidecode.txt")
ram_slots_total = sum(int(x) for x in re.findall(r"Number Of Devices:\s*(\d+)", dmi_txt))
ram_sticks = []
for sec in re.split(r"(?m)^Memory Device\s*$", dmi_txt)[1:]:
    body = sec.split("\nHandle ")[0]
    kv = {}
    for ln in body.splitlines():
        if ":" in ln: k, v = ln.split(":", 1); kv[k.strip()] = v.strip()
    sz = kv.get("Size", "")
    if not sz or "no module" in sz.lower() or "unknown" in sz.lower() or sz.startswith("0 "): continue
    mtype = kv.get("Type", "RAM")
    if mtype.lower() in ("unknown", "other"): mtype = "RAM"
    speed = kv.get("Configured Memory Speed", "")
    if not speed or "unknown" in speed.lower(): speed = kv.get("Speed", "")
    if "unknown" in speed.lower(): speed = "N/A"
    mfr = kv.get("Manufacturer", "")
    if mfr.lower() in ("unknown","not specified","0000","no dimm"): mfr = ""
    part = kv.get("Part Number", "")
    if part.lower() in ("unknown","not specified","no dimm"): part = ""
    ram_sticks.append({"locator": kv.get("Locator", kv.get("Bank Locator", "DIMM")), "size": sz,
                       "type": mtype, "speed": speed or "N/A", "mfr": mfr or "Không rõ", "part": part or "N/A"})
if ram_slots_total < len(ram_sticks): ram_slots_total = len(ram_sticks)
if ram_sticks:
    ts = sorted({s["type"] for s in ram_sticks if s["type"]})
    sp = sorted({s["speed"] for s in ram_sticks if s["speed"] != "N/A"})
    ram_hw_short = f"{len(ram_sticks)}/{ram_slots_total} khe • {'/'.join(ts)}"
    if sp: ram_hw_short += f" @ {'/'.join(sp)}"
else: ram_hw_short = "Không đọc được DMI"

top_ram = []
for ln in read_txt(wd / "top_ram.txt").splitlines():
    p = ln.split(None, 3)
    if len(p) == 4 and p[3] not in ("ps", "head"):
        top_ram.append({"mem": p[0], "rss_kb": first_int(p[1]), "cpu": p[2], "cmd": p[3]})
top_ram = top_ram[:4]

max_temp = max((t["temp"] for t in raw_temps), default=0.0)
max_temp_src = max(raw_temps, key=lambda x: x["temp"])["label"] if raw_temps else "N/A"

# ===== 5. LOG ANALYSIS =====
PATTERNS = {
    "kernel": re.compile(r"Machine Check Exception|mce:\s*\[Hardware Error\]|Kernel panic|BUG:\s*soft lockup|BUG:\s*hard LOCKUP|Watchdog detected hard LOCKUP|Oops:|INFO:\s*task\s+.+\s+blocked for more than|blocked for more than \d+ seconds", re.I),
    "disk": re.compile(r"EXT4-fs error|BTRFS.*error|XFS.*error|FAT-fs.*error|Buffer I/O error|I/O error,\s*dev|nvme.*(?:timeout|reset|abort)|ata\d+.*(?:failed command|hard resetting|exception|SRST failed|COMRESET failed)|READ FPDMA QUEUED|blk_update_request:\s*I/O error|medium error|unrecovered read error|Remounting filesystem read-only", re.I),
    "ram": re.compile(r"Out of memory|oom-kill|invoked oom-killer|Killed process \d+", re.I),
    "gpu": re.compile(r"GPU HANG|amdgpu.*ring.*timeout|i915.*GPU HANG|nouveau.*failed|NVRM:\s*Xid|drm:.*ERROR|gpu reset|wedged", re.I),
    "throttle": re.compile(r"cpu clock throttled|Package temperature above threshold|Core temperature above threshold", re.I),
    "crash": re.compile(r"dumped core|segfault at", re.I),
    "bus": re.compile(r"PCIe Bus Error|AER:.*(?:Uncorrected|Corrected).*error|device descriptor read/64, error|device not accepting address", re.I),
}
META = {
    "disk": ("Ổ cứng / I/O", "#ef4444"), "kernel": ("Treo Kernel / MCE / Hung", "#f97316"),
    "ram": ("RAM / OOM Killer", "#a855f7"), "gpu": ("GPU / Đồ họa", "#ec4899"),
    "throttle": ("Hạ xung nhiệt CPU", "#fb7185"), "crash": ("Crash / Segfault", "#eab308"),
    "shutdown": ("Tắt nóng bất thường", "#f59e0b"), "bus": ("PCIe / USB Bus", "#14b8a6"),
    "other": ("Log lỗi khác", "#64748b"),
}
UNIT_COLORS = ["#38bdf8", "#818cf8", "#2dd4bf", "#a855f7", "#eab308", "#94a3b8"]
SYSLOG_RE = re.compile(r"^(?:\d{4}-\d{2}-\d{2}T\S+|[A-Za-z]{3}\s+\d+\s+\d{2}:\d{2}:\d{2})\s+\S+\s+([^:\[\n]+?)(?:\[\d+\])?:\s*(.*)$")
TS_START_RE = re.compile(r"^(?:\d{4}-\d{2}-\d{2}T|[A-Za-z]{3}\s+\d+\s+\d{2}:)")

counts_prev, counts_curr = collections.Counter(), collections.Counter()
other_prev, other_curr = collections.Counter(), collections.Counter()
sample_logs, seen_sample_keys, counted_keys = [], set(), set()
crash_procs = collections.Counter(); oom_killed_line = ""; abnormal_shutdown = False
last_crit_line = {}

def push_sample(src, cat, line):
    key = (src, cat, line[:140])
    if key in seen_sample_keys: return
    if sum(1 for x in sample_logs if x["cat"] == cat) >= 15 or len(sample_logs) >= 110: return
    seen_sample_keys.add(key)
    sample_logs.append({"src": src, "cat": cat, "line": line[:260]})

def scan_lines(lines, src_tag, counter, other_counter, is_err_feed=False):
    global oom_killed_line
    last_unit = "khác"
    for raw_ln in lines:
        ln = raw_ln.strip()
        if not ln or ln.startswith("-- ") or "dev sr0" in ln: continue
        dedup_key = (src_tag, ln[:160])
        already_counted = dedup_key in counted_keys
        matched_cat = None
        for cat_id in ("kernel","disk","ram","gpu","throttle","crash","bus"):
            if PATTERNS[cat_id].search(ln): matched_cat = cat_id; break
        if matched_cat:
            if not already_counted:
                counted_keys.add(dedup_key); counter[matched_cat] += 1
                last_crit_line[matched_cat] = ln[:180]
                if matched_cat == "ram" and "Killed process" in ln: oom_killed_line = ln
                if matched_cat == "crash":
                    mc = re.search(r"Process\s+\d+\s+\(([^)]+)\).*?dumped core", ln)
                    if mc: crash_procs[mc.group(1)] += 1
                    else:
                        ms = re.search(r"\b([a-zA-Z0-9_.\-]+)\[\d+\]:\s*segfault at", ln)
                        if ms: crash_procs[ms.group(1)] += 1
            push_sample(src_tag, matched_cat, ln)
        elif is_err_feed and not already_counted:
            if "pam_systemd" in ln or "Failed to open /dev/null" in ln: continue
            counted_keys.add(dedup_key)
            mu = SYSLOG_RE.match(ln)
            if mu:
                unit = mu.group(1).strip()
                if unit.startswith("(") and unit.endswith(")"): unit = unit[1:-1]
                last_unit = unit
            elif raw_ln[:1].isspace() or not TS_START_RE.match(ln): unit = last_unit
            else: unit = "khác"; last_unit = "khác"
            other_counter[unit] += 1
            push_sample(src_tag, f"u:{unit}", ln)

prev_all = (wd / "prev_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
prev_err = (wd / "prev_err.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_all = (wd / "curr_all.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_kern = (wd / "curr_kern.log").read_text(encoding="utf-8", errors="replace").splitlines()
curr_err = (wd / "curr_err.log").read_text(encoding="utf-8", errors="replace").splitlines()

if has_prev:
    tail_txt = "\n".join(prev_all[-500:])
    if not re.search(r"Reached target (?:Shutdown|Reboot|shutdown\.target|reboot\.target|poweroff\.target)|systemd-shutdown|Power down\.|Rebooting\.|System is shutting down", tail_txt, re.I):
        abnormal_shutdown = True; counts_prev["shutdown"] += 1
    scan_lines(prev_all, "-b -1", counts_prev, other_prev, is_err_feed=False)
    scan_lines(prev_err, "-b -1", counts_prev, other_prev, is_err_feed=True)

scan_lines(curr_all, "-b 0", counts_curr, other_curr, is_err_feed=False)
scan_lines(curr_kern, "-b 0", counts_curr, other_curr, is_err_feed=False)
scan_lines(curr_err, "-b 0", counts_curr, other_curr, is_err_feed=True)

other_total_by_unit = other_prev + other_curr
top_other_units = [u for u, _ in other_total_by_unit.most_common(5)]
other_misc_prev = sum(v for u, v in other_prev.items() if u not in top_other_units)
other_misc_curr = sum(v for u, v in other_curr.items() if u not in top_other_units)

# ===== 6. ISSUES & SCORING =====
issues = []; score = 100; has_crit_disk = False

def add_issue(cat, sev, tag, title, evidence, impact, action, cmd=""):
    issues.append({"cat": cat, "sev": sev, "tag": tag, "title": title,
                   "evidence": evidence, "impact": impact, "action": action, "cmd": cmd})

for d in disks:
    dev, model = d["dev"], d["model"]; st = "ok"
    if d["health_status"] == "fail":
        st = "crit"; has_crit_disk = True; score -= 45; d["disk_score"] = 10
        add_issue("disk", "crit", "Ổ cứng / SMART",
                  f"Ổ cứng {dev} ({model}) báo S.M.A.R.T lỗi ({d['health_label']})",
                  f"SMART overall-health = {d['health_label']}, Bad={d['bad_total']}",
                  "Nguy cơ cao gây treo máy khi đọc trúng vùng hỏng và mất dữ liệu đột ngột.",
                  f"Sao lưu ngay dữ liệu quan trọng trên {dev} sang ổ khác và chuẩn bị thay ổ mới.",
                  f"sudo smartctl -x {dev} | less")
    elif d["health_status"] == "unknown":
        if st == "ok": st = "warn"
        score -= 5; d["disk_score"] = 78
        add_issue("disk", "info", "Ổ cứng / SMART",
                  f"Không đọc được S.M.A.R.T trên {dev} ({model})",
                  "Có thể do hộp chuyển USB/RAID controller chưa hỗ trợ truyền lệnh SMART.",
                  "Chưa đủ dữ liệu đánh giá bad sector vật lý của ổ này.",
                  f"Nếu là ổ gắn qua box USB, thử đọc lại với cờ -d sat hoặc -d sntjmicron/usbjmicron.",
                  f"sudo smartctl -d sat -H -A {dev}")
    if d["is_nvme"]:
        if d["bad_total"] > 0:
            st = "crit"; has_crit_disk = True; score -= min(40, 22 + d["bad_total"])
            d["disk_score"] = max(5, d["disk_score"] - min(60, 38 + d["bad_total"]))
            add_issue("disk", "crit", "Ổ cứng NVMe",
                      f"Ổ NVMe {dev} phát sinh {d['bad_total']:,} lỗi toàn vẹn dữ liệu (Media Errors)",
                      f"Media and Data Integrity Errors={d['bad_total']:,}, Error Log={d['err_log']:,}",
                      "Có thể gây lỗi đọc file, đứng hình tạm thời hoặc hỏng hệ thống tệp.",
                      f"Sao lưu dữ liệu trên {dev} và theo dõi nếu số Media Errors tiếp tục tăng thì thay ổ.",
                      f"sudo smartctl -A {dev}")
        if d["spare"] is not None:
            if d["spare"] <= d["spare_thresh"]:
                st = "crit"; score -= 20; d["disk_score"] = max(10, d["disk_score"] - 35)
                add_issue("disk", "crit", "Ổ cứng NVMe",
                          f"Vùng dự phòng (Available Spare) của {dev} xuống mức nguy hiểm ({d['spare']}%)",
                          f"Spare={d['spare']}% (ngưỡng cảnh báo={d['spare_thresh']}%)",
                          "SSD gần hết block dự phòng thay thế, rủi ro chuyển sang read-only hoặc lỗi ổ.",
                          f"Lên kế hoạch sao lưu và thay thế ổ NVMe {dev} sớm.")
            elif d["spare"] < 25:
                if st == "ok": st = "warn"
                score -= 8; d["disk_score"] = max(20, d["disk_score"] - 15)
                add_issue("disk", "warn", "Ổ cứng NVMe",
                          f"Vùng dự phòng NVMe {dev} đang giảm còn {d['spare']}%",
                          f"Available Spare={d['spare']}%, Used={d['used']}%",
                          "Chưa hỏng ngay nhưng cho thấy ổ đã hao mòn đáng kể.",
                          "Theo dõi định kỳ hàng tháng và duy trì bản sao lưu.")
        if d["used"] is not None and d["used"] >= 85:
            if st == "ok": st = "warn"
            score -= 12; d["disk_score"] = max(15, d["disk_score"] - 25)
            add_issue("disk", "warn", "Ổ cứng NVMe",
                      f"Ổ NVMe {dev} đã hao mòn {d['used']}% tuổi thọ thiết kế",
                      f"Percentage Used={d['used']}%, Đã ghi={d['written_str'] or 'N/A'}",
                      "Độ bền ghi NAND đã dùng gần hết.",
                      "Chủ động sao lưu và tính phương án thay ổ mới.")
    else:
        if d["bad_total"] > 0:
            st = "crit"; has_crit_disk = True; score -= min(40, 22 + d["bad_total"])
            d["disk_score"] = max(5, d["disk_score"] - min(65, 38 + d["bad_total"]))
            add_issue("disk", "crit", "Bad Sector",
                      f"Ổ {dev} phát hiện {d['bad_total']:,} bad sector vật lý",
                      f"Reallocated={d['realloc']}, Pending={d['pending']}, Uncorrectable={d['uncorr']}",
                      "Nguyên nhân trực tiếp thường gặp khiến máy đứng cứng, đọc file cực chậm hoặc văng vào initramfs.",
                      f"Sao lưu dữ liệu trên {dev} ngay và thay ổ mới; không nên tiếp tục dùng cho hệ điều hành.",
                      f"sudo smartctl -A {dev} | grep -iE 'reallocated|pending|uncorrect|crc'")
        if d["reported_uncorr"] > 0:
            if st == "ok": st = "warn"
            score -= 8; d["disk_score"] = max(10, d["disk_score"] - 14)
            add_issue("disk", "warn", "Ổ cứng / SMART",
                      f"Ổ {dev} ghi nhận {d['reported_uncorr']:,} lỗi đọc không sửa được (Reported_Uncorrect)",
                      f"ID 187 Reported_Uncorrect = {d['reported_uncorr']:,}",
                      "Báo hiệu đã có lần đọc dữ liệu thất bại ở mức phần cứng.",
                      "Theo dõi xem chỉ số này có tăng thêm không và kiểm tra lại bằng short/long self-test.",
                      f"sudo smartctl -t short {dev}")
        if d["crc"] > 0:
            if st == "ok": st = "warn"
            score -= 8; d["disk_score"] = max(20, d["disk_score"] - 15)
            add_issue("disk", "warn", "Cáp / Cổng SATA",
                      f"Ổ {dev} có {d['crc']:,} lỗi truyền tải UDMA CRC",
                      f"ID 199 UDMA_CRC_Error_Count = {d['crc']:,}",
                      "Thường do cáp SATA lỏng/hỏng hoặc tiếp xúc cổng kém, có thể làm đứt kết nối ổ và đứng máy.",
                      f"Thay cáp SATA mới hoặc vệ sinh/đổi cổng cắm trên mainboard cho {dev}, rồi theo dõi chỉ số có tăng nữa không.")
        if d["life_left"] is not None and d["life_left"] <= 20:
            if st == "ok": st = "warn"
            score -= 10; d["disk_score"] = max(15, d["disk_score"] - 22)
            add_issue("disk", "warn", "Tuổi thọ SSD",
                      f"Tuổi thọ SSD {dev} chỉ còn khoảng {d['life_left']}%",
                      f"Đã dùng ~{d['used']}%, Đã ghi={d['written_str'] or 'N/A'}",
                      "SSD gần cuối chu kỳ bền ghi, dễ phát sinh lỗi ngẫu nhiên về sau.",
                      "Chuẩn bị sao lưu định kỳ và thay SSD mới.")
    if d["temp"] is not None:
        hot = (d["is_hdd"] and d["temp"] >= 55) or (not d["is_hdd"] and not d["is_nvme"] and d["temp"] >= 65) or (d["is_nvme"] and d["temp"] >= 75)
        if hot:
            if st == "ok": st = "warn"
            score -= 5; d["disk_score"] = max(20, d["disk_score"] - 10)
            add_issue("disk", "warn", "Nhiệt độ ổ cứng",
                      f"Nhiệt độ ổ {dev} khá cao ({d['temp']}°C)",
                      f"{model} đang hoạt động ở {d['temp']}°C",
                      "Nhiệt cao kéo dài dễ làm ổ SSD giảm tốc độ đột ngột (thermal throttle) hoặc giảm tuổi thọ.",
                      "Kiểm tra luồng gió trong vỏ máy, kê thoáng máy hoặc thêm tản nhiệt cho SSD.")
    for pt in d["parts"]:
        if pt["used_pct"] >= 95:
            st = "crit" if pt["used_pct"] >= 98 else ("warn" if st == "ok" else st)
            score -= 8
            add_issue("disk", "crit" if pt["used_pct"] >= 98 else "warn", "Đầy ổ đĩa",
                      f"Phân vùng {pt['mount']} gần hết dung lượng ({pt['used_pct']:.1f}%)",
                      f"{pt['fs']} ({pt['fstype']}): {fmt_bytes(pt['used_b'])} / {fmt_bytes(pt['total_b'])}",
                      "Đầy phân vùng gốc (/) có thể khiến giao diện đăng nhập lặp vô hạn hoặc ứng dụng treo.",
                      f"Dọn cache APT, log cũ và file rác trên {pt['mount']}.",
                      "sudo apt clean && sudo journalctl --vacuum-time=7d")
        elif pt["used_pct"] >= 90:
            if st == "ok": st = "warn"
            score -= 4
            add_issue("disk", "warn", "Dung lượng ổ đĩa",
                      f"Phân vùng {pt['mount']} đã dùng {pt['used_pct']:.1f}%",
                      f"{pt['fs']}: còn trống {fmt_bytes(pt['avail_b'])}",
                      "Ít dung lượng trống làm SSD ghi chậm hơn.",
                      f"Chủ động dọn bớt file lớn không dùng trong {pt['mount']}.",
                      f"sudo du -xhd1 {pt['mount']} | sort -h")
    d["disk_status"] = st

disk_log_err = counts_prev["disk"] + counts_curr["disk"]
if disk_log_err > 0:
    has_crit_disk = True; score -= 20
    add_issue("disk", "crit", "Lỗi I/O / Filesystem",
              f"Nhật ký ghi nhận {disk_log_err:,} dòng lỗi đọc/ghi ổ cứng hoặc hệ thống tệp",
              last_crit_line.get("disk", "EXT4/NVMe/ATA timeout"),
              "Lỗi I/O hoặc reset link SATA/NVMe là một trong những nguyên nhân trực tiếp gây đứng máy cứng 5–30 giây hoặc treo hẳn.",
              "Kiểm tra lại cáp/cổng ổ đĩa, sao lưu dữ liệu và kiểm tra phân vùng bằng fsck từ Live USB. Nếu dùng NVMe, thử thêm nvme_core.default_ps_max_latency_us=0 vào GRUB.",
              "sudo journalctl -k -b -1 -b 0 --no-pager | grep -iE 'EXT4-fs|I/O error|nvme.*timeout|ata.*reset' | tail -n 20")

if psi_io["ok"] and psi_io["some10"] >= 15.0:
    score -= 8
    add_issue("disk", "warn", "Nghẽn I/O ổ đĩa",
              f"Hệ thống đang bị chờ đọc/ghi ổ đĩa cao (PSI I/O {psi_io['some10']:.1f}%)",
              f"iowait CPU={cpu_iow_pct:.1f}%, PSI I/O some avg10={psi_io['some10']:.1f}% / avg60={psi_io['some60']:.1f}%",
              "Ứng dụng có thể khựng/not responding khi ổ đĩa xử lý không kịp.",
              "Kiểm tra tiến trình đang đọc/ghi mạnh (iotop hoặc dstat) và tình trạng đầy/bad sector ổ.",
              "sudo iotop -aoP -n 3 || ps -eo stat,pid,comm | awk '$1 ~ /D/'")

if not disks: disk_overall_status, disk_overall_label = "warn", "CHƯA RÕ"
elif any(d["disk_status"] == "crit" for d in disks) or disk_log_err > 0: disk_overall_status, disk_overall_label = "crit", "CÓ LỖI"
elif any(d["disk_status"] == "warn" for d in disks) or (psi_io["ok"] and psi_io["some10"] >= 15.0): disk_overall_status, disk_overall_label = "warn", "LƯU Ý"
else: disk_overall_status, disk_overall_label = "ok", "TỐT"

# RAM
oom_total = counts_prev["ram"] + counts_curr["ram"]
if ram_pct >= 90 or oom_total > 0 or psi_mem["some10"] >= 15.0 or psi_mem["full10"] >= 5.0:
    ram_status, ram_verdict = "crit", "QUÁ TẢI"
elif ram_pct >= 75 or (swap_total_mb >= 512 and swap_pct >= 50) or psi_mem["some10"] >= 5.0:
    ram_status, ram_verdict = "warn", "HƠI CAO"
else: ram_status, ram_verdict = "ok", "ỔN"

if oom_total > 0:
    score -= 20
    extra = f" ({oom_killed_line.split('Killed process', 1)[-1].strip()[:90]})" if oom_killed_line else ""
    add_issue("ram", "crit", "Tràn RAM / OOM",
              f"Phát hiện {oom_total:,} sự kiện tràn RAM (OOM Killer kích hoạt)",
              f"RAM hiện tại: {ram_pct:.1f}%{extra}",
              "Khi RAM cạn, Linux khựng nặng/cứng chuột rồi tự kill ứng dụng để thoát treo.",
              "Đóng bớt ứng dụng nặng, tăng /swapfile lên 4GB–8GB và cài earlyoom để xử lý sớm trước khi treo giao diện.",
              "sudo apt install earlyoom -y && sudo systemctl enable --now earlyoom")
elif ram_pct >= 85:
    score -= 10
    top_r = f" (lớn nhất: {top_ram[0]['cmd']} {top_ram[0]['mem']}%)" if top_ram else ""
    add_issue("ram", "warn", "RAM cao",
              f"RAM đang sử dụng rất cao ({ram_pct:.1f}%){top_r}",
              f"Đã dùng {ram_used_mb:,} / {ram_total_mb:,} MB, khả dụng {ram_avail_mb:,} MB",
              "Dễ bị giật/đơ khi mở thêm tab trình duyệt hoặc biên dịch code.",
              "Tắt bớt tiến trình chiếm RAM cao và đảm bảo Swap đủ lớn (4GB–8GB).",
              "ps -eo pid,%mem,rss,comm --sort=-rss | head -n 10")

if swap_total_mb == 0:
    score -= 8
    add_issue("ram", "warn", "Thiếu Swap",
              "Hệ thống chưa có Swap (0 MB)", f"RAM tổng: {ram_total_gb} GB, Swap: 0 MB",
              "Nếu đột ngột có tiến trình ngốn hết RAM, máy không có vùng đệm và dễ đứng cứng.",
              "Tạo /swapfile 4GB–8GB để phòng tràn RAM.",
              "sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile")
elif ram_total_mb <= 16384 and swap_total_mb < 4096:
    score -= 5
    add_issue("ram", "warn", "Swap thấp",
              f"Swap khá thấp ({swap_total_mb:,} MB trên máy {ram_total_gb} GB RAM)",
              f"Swap đang dùng: {swap_used_mb:,} / {swap_total_mb:,} MB",
              "Có thể đứng máy khi mở nhiều tab trình duyệt hoặc ứng dụng Electron.",
              "Tăng /swapfile lên 4GB–8GB và cân nhắc cài earlyoom.",
              "sudo apt install earlyoom -y")
elif ram_total_mb > 16384 and swap_total_mb < 1024:
    add_issue("ram", "info", "Swap nhỏ",
              f"Swap hiện chỉ {swap_total_mb:,} MB nhưng RAM thực đang rất dư ({ram_total_gb} GB, dùng {ram_pct:.1f}%)",
              "Không có dấu hiệu OOM/tràn RAM.",
              "Hiếm khi gây đứng máy với tác vụ văn phòng/lập trình thông thường.",
              "Không bắt buộc nâng ngay; chỉ tăng lên 4GB nếu bạn chạy máy ảo, Docker hoặc biên dịch lớn.")

# CPU
hang_err = counts_prev["kernel"]; hang_err_curr = counts_curr["kernel"]; hang_total = hang_err + hang_err_curr
throttle_log = counts_prev["throttle"] + counts_curr["throttle"]
thermald_failed = any("thermald" in fn.lower() for fn in failed_names)

if cpu_usage >= 90 or (logical_cpus and load_1m >= logical_cpus * 1.8) or (cpu_temp or 0) >= 88 or psi_cpu["some10"] >= 30.0 or hang_total > 0:
    cpu_status, cpu_verdict = "crit", "QUÁ TẢI"
elif cpu_usage >= 70 or (logical_cpus and load_1m >= logical_cpus * 1.0) or (cpu_temp or 0) >= 78 or cpu_iow_pct >= 20 or psi_cpu["some10"] >= 12.0 or pkg_throttle > 0 or throttle_log > 0:
    cpu_status, cpu_verdict = "warn", "HƠI CAO"
else: cpu_status, cpu_verdict = "ok", "ỔN"

if hang_total > 0:
    score -= 25
    add_issue("kernel", "crit", "Kernel / Treo cứng",
              f"Phát hiện {hang_total:,} lỗi treo Kernel, Soft/Hard Lockup, Hung Task hoặc lỗi phần cứng MCE",
              last_crit_line.get("kernel", "Kernel panic / MCE / Lockup"),
              "Đây là nhóm lỗi trực tiếp làm đứng cứng màn hình, liệt chuột/bàn phím hoặc tự khởi động lại.",
              "Kiểm tra nhiệt độ, vệ sinh chân RAM, test RAM bằng MemTest86 và thử chuyển bản Kernel ổn định hơn (LTS).",
              "sudo journalctl -k -b -1 -b 0 --no-pager | grep -iE 'mce|lockup|panic|blocked for more than|oops' | tail -n 20")

if cpu_usage >= 90 or (logical_cpus and load_1m >= logical_cpus * 1.8):
    score -= 8
    tc = f" ({top_cpu[0]['cmd']} đang chiếm {top_cpu[0]['cpu']}%)" if top_cpu else ""
    add_issue("kernel", "warn", "CPU tải cao",
              f"CPU đang chịu tải nặng: {cpu_usage:.1f}%, Load Avg {load_str} trên {logical_cpus} luồng{tc}",
              f"User={cpu_user_pct:.1f}%, Sys={cpu_sys_pct:.1f}%, I/O wait={cpu_iow_pct:.1f}%",
              "Làm máy phản hồi chậm, giật khung hình hoặc tưởng như đứng máy.",
              "Kiểm tra và dừng tiến trình bất thường chiếm CPU kéo dài.",
              "ps -eo pid,%cpu,%mem,stat,comm --sort=-%cpu | head -n 10")
elif logical_cpus and load_1m >= max(1.5, logical_cpus * 0.25) and cpu_usage < 20 and cpu_iow_pct < 5:
    add_issue("kernel", "info", "Load Avg cao hơn tải CPU",
              f"CPU hiện rảnh ({cpu_usage:.1f}%) nhưng Load Avg 1p/5p/15p là {load_str}",
              "Thường do máy vừa chạy xong tác vụ nặng hoặc có tiến trình kẹt ở trạng thái D (chờ I/O).",
              "Nếu không thấy tiến trình D-state kéo dài thì thường tự giảm sau vài phút.",
              "Kiểm tra xem có tiến trình nào đang kẹt chờ ổ đĩa/mạng không.",
              "ps -eo stat,pid,comm | awk '$1 ~ /D/'")

if max_temp >= 85:
    score -= 18
    t_note = "Dịch vụ thermald.service đang lỗi (thường giúp điều tiết nhiệt CPU Intel)." if thermald_failed else "Hệ thống tản nhiệt có thể đang bí bụi hoặc keo tản nhiệt khô."
    t_cmd = "sudo systemctl status thermald.service --no-pager && sudo journalctl -u thermald.service -b -n 25 --no-pager" if thermald_failed else "sensors || cat /sys/class/thermal/thermal_zone*/temp"
    add_issue("throttle", "crit", "Quá nhiệt",
              f"Nhiệt độ hệ thống rất cao: {max_temp:.0f}°C tại {max_temp_src}",
              f"CPU hiện tại={cpu_temp_disp}, Bộ đếm throttle={pkg_throttle:,} (log={throttle_log})",
              f"Quá nhiệt thường làm CPU tụt xung đột ngột (lag/đứng máy) hoặc sập nguồn bảo vệ. {t_note}",
              "Vệ sinh khe gió, kiểm tra quạt CPU/keo tản nhiệt và xử lý dịch vụ thermald nếu đang lỗi.",
              t_cmd)
elif max_temp >= 75:
    score -= 7
    is_wifi_hot = "iwlwifi" in max_temp_src.lower()
    if is_wifi_hot:
        add_issue("throttle", "warn", "Nhiệt độ Wi-Fi cao",
                  f"Điểm nóng nhất là card Wi-Fi ({max_temp:.0f}°C tại {max_temp_src}), CPU đang ở {cpu_temp_disp}",
                  f"Nhiệt CPU={cpu_temp_disp}, Nhiệt card Wi-Fi={max_temp:.0f}°C",
                  "Card Wi-Fi nóng thường gây rớt mạng/chậm hơn là treo toàn máy; vẫn nên để ý lưu thông gió trong vỏ máy.",
                  "Kiểm tra khe tản gió máy tính/mini-PC và xem lại thermald.service nếu đang lỗi.",
                  "sudo journalctl -u thermald.service -b --no-pager -n 25" if thermald_failed else "iwconfig 2>/dev/null || ip -br link")
    else:
        add_issue("throttle", "warn", "Nhiệt độ khá cao",
                  f"Nhiệt độ tại {max_temp_src} đang ở {max_temp:.0f}°C",
                  f"CPU={cpu_temp_disp}, Bộ đếm throttle={pkg_throttle:,}",
                  "Nếu tăng tiếp lên trên 85–90°C khi chạy tải nặng sẽ dễ hạ xung hoặc treo máy.",
                  "Theo dõi nhiệt độ khi tải nặng, vệ sinh quạt và kiểm tra thermald.service (nếu dùng Intel).",
                  "sudo journalctl -u thermald.service -b --no-pager -n 25" if thermald_failed else "")

if pkg_throttle > 0 or throttle_log > 0:
    add_issue("throttle", "warn", "CPU bị hạ xung nhiệt",
              f"Ghi nhận CPU từng bị hạ xung do nhiệt (throttle count={pkg_throttle:,}, log={throttle_log})",
              last_crit_line.get("throttle", f"package_throttle_count={pkg_throttle}"),
              "CPU tự giảm tốc khi nóng làm máy giật/khựng rõ rệt dù % tải không cao.",
              "Kiểm tra bụi khe tản nhiệt, tốc độ quạt và keo tản nhiệt.")

if not has_prev:
    add_issue("shutdown", "info", "Thiếu log phiên trước",
              "Không tìm thấy nhật ký lần khởi động trước (-b -1)",
              "Có thể mới bật lưu log bền vững hoặc máy mất nguồn đột ngột trước khi kịp ghi.",
              "Khó đối chiếu chính xác nguyên nhân lần treo máy trước đó.",
              "Bật lưu journalctl bền vững trên ổ đĩa để giữ log sau mỗi lần tắt nóng.",
              "sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald")
elif abnormal_shutdown:
    score -= 15
    add_issue("shutdown", "crit", "Tắt nóng bất thường",
              "Phiên khởi động trước (-b -1) không kết thúc bằng lệnh tắt/reboot sạch",
              "Không thấy target Shutdown/Reboot ở cuối log -b -1.",
              "Thường xảy ra khi máy treo cứng buộc phải giữ nút nguồn hoặc mất điện đột ngột.",
              "Mở tab Log lỗi để xem 20 dòng cuối phiên -b -1 ngay trước thời điểm đứt log.",
              "sudo journalctl -b -1 --no-pager -n 40")

gpu_total = counts_prev["gpu"] + counts_curr["gpu"]
if gpu_total > 0:
    score -= 14
    add_issue("gpu", "warn", "GPU / Đồ họa",
              f"Driver đồ họa báo {gpu_total:,} sự kiện lỗi/treo (GPU HANG/reset)",
              last_crit_line.get("gpu", "i915/amdgpu/nvidia hang"),
              "Thường gây đơ màn hình, chớp đen hoặc treo cứng giao diện trong khi máy vẫn chạy nền.",
              "Thử tắt Hardware Acceleration trên trình duyệt/Zalo và kiểm tra bản Kernel hoặc driver GPU.",
              "sudo journalctl -k -b -1 -b 0 --no-pager | grep -iE 'GPU HANG|i915|amdgpu|Xid|drm:.*error' | tail -n 20")

bus_total = counts_prev["bus"] + counts_curr["bus"]
if bus_total > 0:
    score -= 6
    add_issue("bus", "warn", "PCIe / USB Bus",
              f"Phát hiện {bus_total:,} lỗi giao tiếp PCIe/AER hoặc thiết bị USB",
              last_crit_line.get("bus", "PCIe Bus Error / USB error"),
              "Thiết bị USB/PCIe lỗi nguồn hoặc tiếp xúc đôi khi gây gián đoạn driver hoặc treo khi sleep/wake.",
              "Rút thử thiết bị USB ngoài không cần thiết hoặc thêm tham số pcie_aspm=off nếu lỗi AER lặp liên tục.",
              "sudo journalctl -k -b 0 --no-pager | grep -iE 'AER:|PCIe Bus Error|device not accepting' | tail -n 20")

if crash_procs:
    score -= min(12, 3 * len(crash_procs))
    for proc, cnt in crash_procs.most_common(5):
        if proc == "wpscloudsvr" and has_wps_bin:
            add_issue("crash", "warn", "Crash ứng dụng",
                      f"Tiến trình nền WPS Cloud (wpscloudsvr) bị crash {cnt:,} lần",
                      "dumped core / segfault",
                      "Thường gây lỗi giật khựng hoặc ngốn CPU nền do tự crash lặp lại.",
                      "Nếu không dùng tính năng đám mây WPS, vô hiệu hóa file wpscloudsvr.",
                      "sudo chmod 000 /opt/kingsoft/wps-office/office6/wpscloudsvr")
        else:
            add_issue("crash", "warn", "Crash ứng dụng",
                      f"Tiến trình '{proc}' bị crash/segfault {cnt:,} lần",
                      "Phát hiện trong journalctl (dumped core / segfault at).",
                      "Nếu là tiến trình giao diện/desktop (gnome-shell, kwin, cinnamon...) có thể làm đứng màn hình.",
                      f"Xem chi tiết nguyên nhân crash của '{proc}' để cập nhật hoặc gỡ xung đột.",
                      f"coredumpctl list | tail -n 10 && sudo journalctl -b -1 -b 0 --no-pager | grep -i '{proc}' | tail -n 20")

if failed_names:
    score -= min(8, 3 * len(failed_names))
    if thermald_failed:
        add_issue("other", "warn", "Dịch vụ systemd",
                  "Dịch vụ điều tiết nhiệt thermald.service đang ở trạng thái failed",
                  "systemctl --failed báo thermald.service lỗi.",
                  "Có thể làm CPU Intel không tự tối ưu tản nhiệt/hạ nhiệt kịp thời khi chạy nặng.",
                  "Xem lý do lỗi trong log; một số CPU/BIOS mới chạy DPTF hoặc tắt DPTF khiến thermald báo thoát.",
                  "sudo journalctl -u thermald.service -b --no-pager -n 30")
    if any("fwupd" in fn.lower() for fn in failed_names):
        add_issue("other", "info", "Dịch vụ systemd",
                  "Dịch vụ cập nhật firmware fwupd-refresh.service đang báo failed",
                  "Thường do lỗi mạng, proxy hoặc máy chủ LVFS tạm không phản hồi.",
                  "Hầu như không gây đứng máy hay treo máy.",
                  "Có thể kiểm tra log hoặc bỏ qua nếu không cần tự cập nhật firmware nền.",
                  "sudo journalctl -u fwupd-refresh.service -b --no-pager -n 20")
    other_failed = [fn for fn in failed_names if "thermald" not in fn.lower() and "fwupd" not in fn.lower()]
    if other_failed:
        add_issue("other", "warn", "Dịch vụ systemd",
                  f"Có {len(other_failed)} dịch vụ systemd khác đang lỗi: {', '.join(other_failed[:5])}",
                  "Lấy từ lệnh systemctl --failed.",
                  "Tùy dịch vụ có thể làm lỗi mạng, âm thanh hoặc khởi động chậm.",
                  f"Mở log của dịch vụ đầu tiên ({other_failed[0]}) để xác định nguyên nhân.",
                  f"sudo journalctl -u {other_failed[0]} -b --no-pager -n 30")

if not journal_persist:
    add_issue("other", "info", "Lưu log",
              "Hệ thống chưa bật lưu nhật ký bền vững (/var/log/journal)",
              "Không thấy thư mục /var/log/journal.",
              "Khi máy treo phải tắt nóng, có thể mất log lần trước khiến khó truy vết lỗi.",
              "Tạo thư mục lưu log bền vững trên ổ đĩa.",
              "sudo mkdir -p /var/log/journal && sudo systemctl restart systemd-journald")

err_items = []
for cat_id in ("disk","kernel","ram","gpu","throttle","crash","shutdown","bus"):
    p_cnt, c_cnt = counts_prev[cat_id], counts_curr[cat_id]
    if p_cnt + c_cnt > 0:
        label, color = META[cat_id]
        err_items.append({"id": cat_id, "name": label, "prev": p_cnt, "curr": c_cnt, "y": p_cnt + c_cnt, "color": color})

bad_hw_total = sum(d["bad_total"] for d in disks)
if bad_hw_total > 0 and not any(x["id"] == "disk" for x in err_items):
    label, color = META["disk"]
    err_items.append({"id": "disk", "name": label, "prev": bad_hw_total, "curr": 0, "y": bad_hw_total, "color": color})

for i, u in enumerate(top_other_units):
    p_cnt, c_cnt = other_prev[u], other_curr[u]
    if p_cnt + c_cnt > 0:
        err_items.append({"id": f"u:{u}", "name": f"Log: {u}", "prev": p_cnt, "curr": c_cnt,
                          "y": p_cnt + c_cnt, "color": UNIT_COLORS[i % len(UNIT_COLORS)]})

if other_misc_prev + other_misc_curr > 0:
    err_items.append({"id": "other", "name": "Log khác (nhỏ lẻ)", "prev": other_misc_prev,
                      "curr": other_misc_curr, "y": other_misc_prev + other_misc_curr, "color": "#475569"})

err_items.sort(key=lambda x: x["y"], reverse=True)
total_err_events = sum(x["y"] for x in err_items)
for x in err_items:
    x["pct"] = round(x["y"] / total_err_events * 100.0, 2) if total_err_events else 0.0

sev_rank = {"crit": 0, "warn": 1, "info": 2}
issues.sort(key=lambda x: sev_rank.get(x["sev"], 9))
cnt_crit = sum(1 for x in issues if x["sev"] == "crit")
cnt_warn = sum(1 for x in issues if x["sev"] == "warn")
cnt_info = sum(1 for x in issues if x["sev"] == "info")

score = max(0, min(100, score))
if score >= 85 and not has_crit_disk and cnt_crit == 0: overall_status, overall_verdict = "ok", "ỔN ĐỊNH"
elif score >= 60 and not has_crit_disk: overall_status, overall_verdict = "warn", "CẦN LƯU Ý"
else: overall_status, overall_verdict = "crit", "NGUY HIỂM"
overall_col = color_for(overall_status)

# ===== TERMINAL OUTPUT =====
print("")
print("=" * 70)
print(f"  KẾT LUẬN: {overall_verdict} ({score}/100) | Ổ cứng: {disk_overall_label} | RAM: {ram_verdict} | CPU: {cpu_verdict}")
print("=" * 70)
print("\033[1;36m[1] Ổ CỨNG:\033[0m")
for d in disks:
    col = "\033[1;32m" if d["disk_status"] == "ok" else ("\033[1;33m" if d["disk_status"] == "warn" else "\033[1;31m")
    t_s = f"{d['temp']}°C" if d["temp"] is not None else "N/A"
    print(f" • {d['dev']} ({d['model']} - {d['size']} - {d['kind']}): {col}{d['health_label']}\033[0m | Bad={d['bad_total']} | POH={fmt_hours(d['poh'])} | Temp={t_s}")
print(f"\033[1;36m[2] RAM:\033[0m {ram_verdict} | {ram_used_mb:,}/{ram_total_mb:,} MB ({ram_pct:.1f}%) | Swap: {swap_used_mb:,}/{swap_total_mb:,} MB | {ram_hw_short} | earlyoom: {'Bật' if earlyoom_active else 'Tắt'}")
print(f"\033[1;36m[3] CPU:\033[0m {cpu_verdict} | {cpu_model} ({physical_cores}C/{logical_cpus}T) | {cpu_usage:.1f}% (iowait {cpu_iow_pct:.1f}%) | Load: {load_str} | Temp: {cpu_temp_disp} | Max: {max_temp:.0f}°C ({max_temp_src})")
print(f"\033[1;36m[4] LỖI ĐỘNG & TREO MÁY ({len(issues)} mục, {total_err_events:,} dòng log lỗi):\033[0m")
if not issues:
    print("  \033[1;32m✔ Chưa phát hiện bad sector, quá tải hay lỗi gây treo máy.\033[0m")
for idx, it in enumerate(issues, 1):
    scol = "\033[1;31m" if it["sev"] == "crit" else ("\033[1;33m" if it["sev"] == "warn" else "\033[1;36m")
    print(f"  {idx}. {scol}[{it['tag']}]\033[0m {it['title']}")
    print(f"     -> Nên làm: {it['action']}")

# ===== HTML =====
disk_cards_html = []
for d in disks:
    col = color_for(d["disk_status"])
    ring = svg_ring(d["disk_score"], col, f"{d['disk_score']}", "điểm", size=54, stroke=6)
    bcls = badge_cls(d["disk_status"])
    cycles_txt = f"{d['cycles']:,}" if d["cycles"] is not None else "N/A"
    temp_txt = f"{d['temp']}°C" if d["temp"] is not None else "N/A"
    life_txt = f"~{d['life_left']}%" if d["life_left"] is not None else "N/A"
    rw_txt = f"{d['written_str'] or 'N/A'} / {d['read_str'] or 'N/A'}"
    if d["is_nvme"]:
        sp_txt = f"{d['spare']}%" if d["spare"] is not None else "N/A"
        us_txt = f"{d['used']}%" if d["used"] is not None else "N/A"
        bad_detail = f"Media Err: {d['bad_total']} • ErrLog: {d['err_log']} • Unsafe: {d['unsafe_shutdowns']}"
        attr_extra_k, attr_extra_v = "Spare / Hao mòn", f"{sp_txt} / {us_txt}"
    else:
        bad_detail = f"Bad: {d['bad_total']} (R:{d['realloc']} P:{d['pending']} U:{d['uncorr']} • Rep:{d['reported_uncorr']} • CRC:{d['crc']})"
        attr_extra_k, attr_extra_v = "Tuổi thọ SSD", life_txt
    part_bars = []
    for pt in d["parts"][:4]:
        pcol = "#ef4444" if pt["used_pct"] >= 95 else ("#eab308" if pt["used_pct"] >= 85 else "#38bdf8")
        part_bars.append(
            f'<div class="mini-bar-wrap">'
            f'<div class="mini-bar-lbl"><code>{html.escape(pt["mount"])}</code> '
            f'<span class="muted">({html.escape(pt["fstype"])})</span>'
            f'<span class="right">{fmt_bytes(pt["used_b"])} / {fmt_bytes(pt["total_b"])} (<b>{pt["used_pct"]:.0f}%</b>)</span></div>'
            f'<div class="bar-track thin"><div class="bar-fill" style="width:{min(100, pt["used_pct"]):.1f}%;background:{pcol}"></div></div>'
            f'</div>')
    disk_cards_html.append(
        f'<div class="disk-item">'
        f'<div class="disk-top">{ring}<div class="disk-head-info">'
        f'<div class="disk-title-row"><b>{html.escape(d["dev"])}</b> '
        f'<span class="muted">{html.escape(d["size"])} • {html.escape(d["kind"])}</span>'
        f'<span class="badge {bcls} ml-auto">{html.escape(d["health_label"])}</span></div>'
        f'<div class="disk-model">{html.escape(d["model"])}</div>'
        f'<div class="bad-line">{html.escape(bad_detail)}</div>'
        f'</div></div>'
        f'<div class="kv-grid cols4">'
        f'<div><span>Giờ chạy / Bật</span><b>{html.escape(fmt_hours(d["poh"]))} / {cycles_txt}</b></div>'
        f'<div><span>Nhiệt độ</span><b>{temp_txt}</b></div>'
        f'<div><span>{html.escape(attr_extra_k)}</span><b>{html.escape(attr_extra_v)}</b></div>'
        f'<div><span>Ghi / Đọc</span><b>{html.escape(rw_txt)}</b></div>'
        f'<div><span>Serial</span><b>{html.escape(d["serial"])}</b></div>'
        f'<div><span>Firmware</span><b>{html.escape(d["firmware"])}</b></div>'
        f'<div><span>Giao tiếp</span><b>{html.escape(d["iface"])}</b></div>'
        f'<div><span>Self-test</span><b>{html.escape(d["selftest"])}</b></div>'
        f'</div>{"".join(part_bars)}</div>')
disk_card_body = "".join(disk_cards_html) or '<div class="empty-msg">Không tìm thấy ổ đĩa vật lý.</div>'

ram_col = color_for(ram_status)
ram_ring = svg_ring(ram_pct, ram_col, f"{ram_pct:.0f}%", "dùng", size=66, stroke=7)
ram_bar = (
    f'<div class="bar-track">'
    f'<div class="bar-seg" style="width:{ram_pct:.1f}%;background:{ram_col}" title="Đang dùng: {ram_used_mb:,} MB ({ram_pct:.1f}%)"></div>'
    f'<div class="bar-seg" style="width:{ram_reclaim_pct:.1f}%;background:#818cf8" title="Cache/Buffer thu hồi: {fmt_bytes(ram_reclaim_kb*1024)}"></div>'
    f'</div>'
    f'<div class="bar-legend">'
    f'<span><i style="background:{ram_col}"></i>Dùng {ram_used_mb:,} MB</span>'
    f'<span><i style="background:#818cf8"></i>Cache {ram_cache_mb:,} MB</span>'
    f'<span><i style="background:rgba(255,255,255,0.18)"></i>Khả dụng {ram_avail_mb:,} MB</span>'
    f'</div>')
psi_mem_str = f"{psi_mem['some10']:.1f}% / {psi_mem['full10']:.1f}%" if psi_mem["ok"] else "N/A"
ram_grid = (
    f'<div class="kv-grid cols2">'
    f'<div><span>Tổng / Slab</span><b>{ram_total_mb:,} MB ({ram_total_gb}G) • {ram_slab_mb:,} MB</b></div>'
    f'<div><span>Cấu hình khe</span><b>{html.escape(ram_hw_short)}</b></div>'
    f'<div><span>Swap / earlyoom</span><b>{swap_used_mb:,}/{swap_total_mb:,} MB • {"Bật" if earlyoom_active else "Tắt"}</b></div>'
    f'<div><span>PSI Mem (10s) / OOM</span><b>{psi_mem_str} • {oom_total}</b></div>'
    f'</div>')
if ram_sticks:
    ram_sticks_html = "".join(
        f'<div class="chip-line"><b>{html.escape(s["locator"])}</b> {html.escape(s["size"])} {html.escape(s["type"])} @ {html.escape(s["speed"])} <span class="muted">({html.escape(s["mfr"])})</span></div>'
        for s in ram_sticks[:4])
else:
    ram_sticks_html = '<div class="muted xs">Không đọc được chi tiết thanh RAM qua DMI.</div>'

top_ram_html = "".join(
    f'<li><code>{html.escape(p["cmd"])}</code><span>{fmt_bytes(p["rss_kb"]*1024)} ({p["mem"]}%)</span></li>'
    for p in top_ram) or '<li class="muted">N/A</li>'

cpu_col = color_for(cpu_status)
cpu_ring = svg_ring(cpu_usage, cpu_col, f"{cpu_usage:.0f}%", "CPU", size=66, stroke=7)
cpu_bar = (
    f'<div class="bar-track">'
    f'<div class="bar-seg" style="width:{cpu_user_pct:.1f}%;background:#00d4b8" title="User: {cpu_user_pct:.1f}%"></div>'
    f'<div class="bar-seg" style="width:{cpu_sys_pct:.1f}%;background:#a855f7" title="System/IRQ: {cpu_sys_pct:.1f}%"></div>'
    f'<div class="bar-seg" style="width:{cpu_iow_pct:.1f}%;background:#f97316" title="I/O Wait: {cpu_iow_pct:.1f}%"></div>'
    f'</div>'
    f'<div class="bar-legend">'
    f'<span><i style="background:#00d4b8"></i>User {cpu_user_pct:.1f}%</span>'
    f'<span><i style="background:#a855f7"></i>Sys {cpu_sys_pct:.1f}%</span>'
    f'<span><i style="background:#f97316"></i>IOwait {cpu_iow_pct:.1f}%</span>'
    f'<span><i style="background:rgba(255,255,255,0.18)"></i>Idle {cpu_idle_pct:.1f}%</span>'
    f'</div>')
psi_cpu_str = f"CPU {psi_cpu['some10']:.1f}% • IO {psi_io['some10']:.1f}%" if (psi_cpu["ok"] or psi_io["ok"]) else "N/A"
cpu_temp_cls = "crit-txt" if (cpu_temp or 0) >= 85 else ("warn-txt" if (cpu_temp or 0) >= 75 else "ok-txt")
max_temp_cls = "crit-txt" if max_temp >= 85 else ("warn-txt" if max_temp >= 75 else "ok-txt")
throttle_str = f"{pkg_throttle:,}" if pkg_throttle > 0 else ("Log " + str(throttle_log) if throttle_log > 0 else "0")
freq_disp = f"{cur_avg_mhz/1000:.2f}" + (f" / {max_mhz/1000:.2f} GHz" if max_mhz else " GHz")

cpu_grid = (
    f'<div class="cpu-name">{html.escape(cpu_model)}</div>'
    f'<div class="kv-grid cols2">'
    f'<div><span>Nhân / Luồng / L3</span><b>{physical_cores}C / {logical_cpus}T • {html.escape(l3_cache)}</b></div>'
    f'<div><span>Load Avg (1/5/15)</span><b>{html.escape(load_str)}</b></div>'
    f'<div><span>Xung TB / Max / Gov</span><b>{html.escape(freq_disp)} • {html.escape(cpu_gov)}</b></div>'
    f'<div><span>Temp CPU / Max</span><b class="{cpu_temp_cls}">{cpu_temp_disp}</b> / <b class="{max_temp_cls}">{max_temp:.0f}°C</b> <span class="muted">({html.escape(max_temp_src)})</span></div>'
    f'<div><span>PSI (10s)</span><b>{html.escape(psi_cpu_str)}</b></div>'
    f'<div><span>Hạ xung nhiệt</span><b>{html.escape(throttle_str)}</b></div>'
    f'</div>')
top_cpu_html = "".join(
    f'<li><code>{html.escape(p["cmd"])}</code><span>{p["cpu"]}%</span></li>'
    for p in top_cpu) or '<li class="muted">N/A</li>'

sev_label_map = {"crit": "NGUY HIỂM", "warn": "CẢNH BÁO", "info": "THÔNG TIN"}
issue_cards = []
for it in issues:
    sev = it["sev"]
    cmd_html = ""
    if it["cmd"]:
        cmd_html = (f'<div class="cmd-row"><code>{html.escape(it["cmd"])}</code>'
                    f'<button type="button" class="mini-copy" data-cmd="{html.escape(it["cmd"], quote=True)}">Chép</button></div>')
    issue_cards.append(
        f'<div class="issue-card {sev}" data-sev="{sev}" data-cat="{html.escape(it["cat"])}">'
        f'<div class="issue-top">'
        f'<span class="badge {badge_cls("crit" if sev=="crit" else ("warn" if sev=="warn" else "info"))}">{sev_label_map[sev]}</span>'
        f'<span class="issue-tag">{html.escape(it["tag"])}</span></div>'
        f'<div class="issue-title">{html.escape(it["title"])}</div>'
        f'<div class="issue-line"><b>Bằng chứng:</b> {html.escape(it["evidence"])}</div>'
        f'<div class="issue-line"><b>Ảnh hưởng:</b> {html.escape(it["impact"])}</div>'
        f'<div class="issue-line adv"><b>Nên làm:</b> {html.escape(it["action"])}</div>'
        f'{cmd_html}</div>')
if not issue_cards:
    issue_cards.append('<div class="ok-banner">✔ Chưa phát hiện bad sector, quá tải RAM/CPU hay lỗi nghiêm trọng gây treo máy trong các nhật ký đã quét.</div>')

if err_items:
    err_stack_bar = "".join(
        f'<div class="bar-seg err-link" data-filter-cat="{html.escape(x["id"])}" '
        f'style="width:{max(x["pct"], 1.5):.2f}%;background:{x["color"]}" '
        f'title="{html.escape(x["name"])}: {x["y"]:,} ({fmt_pct(x["pct"])})"></div>'
        for x in err_items)
    max_err_y = max(x["y"] for x in err_items) or 1
    err_rows_2d = []
    for x in err_items:
        w_pct = max(3.0, x["y"] / max_err_y * 100.0)
        err_rows_2d.append(
            f'<div class="err-bar-row err-link" data-filter-cat="{html.escape(x["id"])}" title="Bấm để lọc log của mục này">'
            f'<div class="eb-meta"><span class="eb-name"><i class="dot" style="background:{x["color"]}"></i>{html.escape(x["name"])}</span>'
            f'<span class="eb-cnt"><b>{x["y"]:,}</b> <span class="muted">(-1: {x["prev"]} | 0: {x["curr"]})</span> <span class="pct-txt">{fmt_pct(x["pct"])}</span></span></div>'
            f'<div class="bar-track thin"><div class="bar-fill" style="width:{w_pct:.1f}%;background:{x["color"]}"></div></div>'
            f'</div>')
    err_rows_html = "".join(err_rows_2d)
else:
    err_stack_bar = '<div class="bar-seg" style="width:100%;background:#22c55e" title="0 sự kiện lỗi"></div>'
    err_rows_html = '<div class="empty-msg ok-txt">Không ghi nhận dòng lỗi nghiêm trọng nào.</div>'

boot_state_txt = "Không có log" if not has_prev else ("Tắt nóng!" if abnormal_shutdown else "Tắt sạch")
boot_state_cls = "crit-txt" if abnormal_shutdown else ("warn-txt" if not has_prev else "ok-txt")
fail_txt = ", ".join(failed_names[:3]) + (f" (+{len(failed_names)-3})" if len(failed_names) > 3 else "") if failed_names else "0 lỗi"
boot_chips = (
    f'<div class="mini-chip"><span>Phiên trước (-b -1)</span><b class="{boot_state_cls}">{boot_state_txt}</b></div>'
    f'<div class="mini-chip"><span>Dịch vụ systemd lỗi</span><b class="{"warn-txt" if failed_names else "ok-txt"}">{html.escape(fail_txt)}</b></div>'
    f'<div class="mini-chip"><span>Lưu log bền vững</span><b class="{"ok-txt" if journal_persist else "warn-txt"}">{"Có" if journal_persist else "Chưa bật"}</b></div>')

crash_section = ""
if crash_procs:
    c_rows = "".join(f'<tr><td><code>{html.escape(p)}</code></td><td class="num pct-txt">{c:,}</td></tr>' for p, c in crash_procs.most_common(8))
    crash_section = ('<div class="sub-box"><div class="sub-title">Tiến trình crash / segfault</div>'
                     f'<table class="compact-tbl"><thead><tr><th>Tiến trình</th><th class="num">Số lần</th></tr></thead><tbody>{c_rows}</tbody></table></div>')

color_map = {x["id"]: x["color"] for x in err_items}
log_filter_btns = ['<button type="button" class="pill-btn active" data-logcat="all">Tất cả</button>']
for x in err_items[:7]:
    short_nm = x["name"].replace("Log: ", "").replace(" (nhỏ lẻ)", "")[:14]
    log_filter_btns.append(f'<button type="button" class="pill-btn" data-logcat="{html.escape(x["id"])}">{html.escape(short_nm)}</button>')

log_lines_html = []
for sl in sample_logs:
    col = color_map.get(sl["cat"], META.get(sl["cat"], ("", "#38bdf8"))[1])
    log_lines_html.append(
        f'<div class="log-ln" data-logcat="{html.escape(sl["cat"])}">'
        f'<span class="log-tag" style="border-color:{col};color:{col}">{html.escape(sl["src"])}</span>'
        f'{html.escape(sl["line"])}</div>')

sensor_rows = []
for t in sorted(raw_temps, key=lambda x: x["temp"], reverse=True):
    tc = "#ef4444" if t["temp"] >= 85 else ("#eab308" if t["temp"] >= 75 else "#22c55e")
    w = max(5.0, min(100.0, t["temp"]))
    sensor_rows.append(
        f'<tr><td>{html.escape(t["label"])}</td>'
        f'<td style="width:90px"><div class="bar-track thin"><div class="bar-fill" style="width:{w:.0f}%;background:{tc}"></div></div></td>'
        f'<td class="num" style="color:{tc};font-weight:700">{t["temp"]:.1f}°C</td></tr>')
part_rows_all = [
    f'<tr><td><code>{html.escape(pt["mount"])}</code> <span class="muted">{html.escape(pt["fs"])}</span></td>'
    f'<td class="num">{fmt_bytes(pt["used_b"])} / {fmt_bytes(pt["total_b"])}</td>'
    f'<td class="num {"crit-txt" if pt["used_pct"]>=95 else ("warn-txt" if pt["used_pct"]>=85 else "ok-txt")}">{pt["used_pct"]:.1f}%</td></tr>'
    for pt in partitions]
swap_rows_all = [
    f'<tr><td><code>{html.escape(sw["name"])}</code></td><td>{html.escape(sw["type"])}</td>'
    f'<td class="num">{fmt_bytes(sw["used_b"])} / {fmt_bytes(sw["size_b"])}</td></tr>'
    for sw in swap_devs]

html_template = r"""<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>SysDiag 2D - __HOST__</title>
<style>
  :root { --bg0:#0b101a; --bg1:#111827; --card:#151d2e; --card2:#111827; --border:rgba(255,255,255,0.09); --text:#e6edf3; --muted:#8b949e; --accent:#00d4b8; }
  * { box-sizing: border-box; }
  html, body { margin:0; padding:0; height:100vh; overflow:hidden; font-family:'Segoe UI', system-ui, -apple-system, sans-serif; background:linear-gradient(160deg, var(--bg1), var(--bg0)); color:var(--text); font-size:12px; }
  .wrap { display:flex; flex-direction:column; width:100%; height:100vh; padding:9px 11px; gap:8px; }
  .header { display:flex; justify-content:space-between; align-items:center; gap:10px; padding:7px 12px; background:var(--card); border:1px solid var(--border); border-radius:11px; flex-shrink:0; }
  .brand { min-width:0; }
  .brand-top { display:flex; align-items:center; gap:8px; }
  .brand h1 { margin:0; font-size:15px; font-weight:800; color:#f8fafc; letter-spacing:0.4px; }
  .brand .sub-meta { margin-top:2px; font-size:11px; color:var(--muted); font-family:ui-monospace, SFMono-Regular, monospace; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .hdr-right { display:flex; align-items:center; gap:7px; flex-shrink:0; }
  .kpi { padding:4px 9px; border-radius:8px; border:1px solid var(--border); background:rgba(255,255,255,0.03); text-align:center; min-width:68px; }
  .kpi span { display:block; font-size:9px; color:var(--muted); text-transform:uppercase; letter-spacing:0.35px; }
  .kpi b { font-size:12.5px; font-weight:800; }
  .kpi.ok b { color:#4ade80; } .kpi.warn b { color:#facc15; } .kpi.crit b { color:#f87171; }
  .btn { border:1px solid rgba(0,212,184,0.45); background:rgba(0,212,184,0.12); color:#00d4b8; border-radius:8px; padding:6px 10px; font-size:11.5px; font-weight:600; cursor:pointer; white-space:nowrap; }
  .btn:hover { background:rgba(0,212,184,0.22); }
  .btn.ghost { border-color:var(--border); background:rgba(255,255,255,0.04); color:#cbd5e1; }
  .btn.ghost:hover { background:rgba(255,255,255,0.1); }
  .hw-row { display:grid; gap:8px; flex-shrink:0; max-height:41vh; grid-template-columns:minmax(360px,1.38fr) minmax(260px,0.92fr) minmax(280px,1fr); }
  .card { display:flex; flex-direction:column; min-height:0; overflow:hidden; background:var(--card); border:1px solid var(--border); border-radius:12px; padding:9px 11px; }
  .card-scroll { flex:1; min-height:0; overflow-y:auto; display:flex; flex-direction:column; gap:7px; padding-right:2px; }
  .card-head { display:flex; justify-content:space-between; align-items:center; gap:6px; flex-shrink:0; margin-bottom:6px; padding-bottom:5px; border-bottom:1px solid rgba(255,255,255,0.06); }
  .card-head h2 { margin:0; font-size:12.5px; font-weight:700; color:#f1f5f9; }
  .badge { display:inline-block; padding:1.5px 7px; border-radius:999px; font-size:9.8px; font-weight:800; letter-spacing:0.25px; white-space:nowrap; }
  .badge.ok { background:rgba(34,197,94,0.16); color:#4ade80; border:1px solid rgba(34,197,94,0.35); }
  .badge.warn { background:rgba(234,179,8,0.16); color:#facc15; border:1px solid rgba(234,179,8,0.38); }
  .badge.crit { background:rgba(239,68,68,0.18); color:#f87171; border:1px solid rgba(239,68,68,0.42); }
  .badge.info { background:rgba(56,189,248,0.16); color:#38bdf8; border:1px solid rgba(56,189,248,0.35); }
  .disk-item { background:rgba(255,255,255,0.025); border:1px solid rgba(255,255,255,0.07); border-radius:9px; padding:7px 9px; display:flex; flex-direction:column; gap:6px; }
  .disk-top { display:flex; align-items:center; gap:9px; }
  .disk-head-info { flex:1; min-width:0; }
  .disk-title-row { display:flex; align-items:center; gap:6px; font-size:12px; }
  .ml-auto { margin-left:auto; }
  .disk-model { font-size:11px; color:#cbd5e1; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; margin-top:1px; }
  .bad-line { font-size:10.5px; color:#93c5fd; font-family:ui-monospace, SFMono-Regular, monospace; margin-top:2px; }
  .ring-row { display:flex; align-items:center; gap:10px; }
  .ring-svg { flex-shrink:0; }
  .ring-side { flex:1; min-width:0; display:flex; flex-direction:column; gap:4px; }
  .bar-track { display:flex; width:100%; height:9px; border-radius:999px; overflow:hidden; background:rgba(255,255,255,0.08); }
  .bar-track.thin { height:6px; }
  .bar-seg, .bar-fill { height:100%; transition:width 0.2s ease; }
  .bar-legend { display:flex; flex-wrap:wrap; gap:3px 8px; font-size:9.8px; color:#94a3b8; }
  .bar-legend i { display:inline-block; width:7px; height:7px; border-radius:2px; margin-right:4px; vertical-align:middle; }
  .mini-bar-wrap { display:flex; flex-direction:column; gap:2px; }
  .mini-bar-lbl { display:flex; align-items:center; gap:5px; font-size:10.2px; }
  .mini-bar-lbl .right { margin-left:auto; color:#cbd5e1; font-variant-numeric:tabular-nums; }
  .kv-grid { display:grid; gap:4px 8px; font-size:10.5px; }
  .kv-grid.cols4 { grid-template-columns:repeat(4, minmax(0, 1fr)); }
  .kv-grid.cols2 { grid-template-columns:repeat(2, minmax(0, 1fr)); }
  .kv-grid span { display:block; color:var(--muted); font-size:9.3px; }
  .kv-grid b { color:#e2e8f0; font-weight:600; word-break:break-word; }
  .cpu-name { font-size:11px; font-weight:700; color:#f1f5f9; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .chip-line { font-size:10px; color:#cbd5e1; background:rgba(255,255,255,0.03); padding:2px 6px; border-radius:5px; }
  .top-list { list-style:none; margin:0; padding:0; display:flex; flex-direction:column; gap:2px; }
  .top-list li { display:flex; justify-content:space-between; align-items:center; gap:6px; font-size:10.2px; padding:2px 5px; border-radius:5px; background:rgba(255,255,255,0.025); }
  .top-list li code { color:#a5f3fc; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
  .top-list li span { color:#e2e8f0; font-variant-numeric:tabular-nums; white-space:nowrap; }
  .sub-lbl { font-size:9.5px; color:var(--muted); text-transform:uppercase; font-weight:700; letter-spacing:0.35px; margin-top:2px; }
  .diag-row { flex:1; min-height:0; display:grid; gap:8px; grid-template-columns:minmax(420px,1.32fr) minmax(320px,0.92fr); }
  .pill-group { display:flex; gap:4px; flex-wrap:wrap; align-items:center; }
  .pill-btn { border:1px solid rgba(255,255,255,0.09); background:rgba(255,255,255,0.03); color:#94a3b8; font-size:10.2px; font-weight:600; padding:2.5px 8px; border-radius:999px; cursor:pointer; }
  .pill-btn.active { background:#00d4b8; color:#051319; border-color:#00d4b8; }
  .issue-card { background:rgba(255,255,255,0.025); border:1px solid rgba(255,255,255,0.07); border-left:3px solid #38bdf8; border-radius:8px; padding:7px 9px; display:flex; flex-direction:column; gap:3px; }
  .issue-card.crit { border-left-color:#ef4444; background:rgba(239,68,68,0.045); }
  .issue-card.warn { border-left-color:#eab308; background:rgba(234,179,8,0.04); }
  .issue-card.info { border-left-color:#38bdf8; }
  .issue-top { display:flex; align-items:center; gap:6px; }
  .issue-tag { font-size:10.2px; color:#94a3b8; font-weight:600; }
  .issue-title { font-size:12px; font-weight:700; color:#f8fafc; line-height:1.3; }
  .issue-line { font-size:10.8px; color:#cbd5e1; line-height:1.35; }
  .issue-line b { color:#94a3b8; font-weight:600; }
  .issue-line.adv { color:#fde68a; }
  .issue-line.adv b { color:#facc15; }
  .cmd-row { display:flex; align-items:center; gap:6px; margin-top:2px; background:#0a0f19; border:1px solid rgba(255,255,255,0.08); border-radius:6px; padding:3.5px 6px; }
  .cmd-row code { flex:1; font-size:10.2px; color:#67e8f9; font-family:ui-monospace, SFMono-Regular, monospace; word-break:break-all; }
  .mini-copy { border:1px solid rgba(0,212,184,0.4); background:rgba(0,212,184,0.1); color:#00d4b8; border-radius:5px; padding:2px 7px; font-size:9.8px; font-weight:700; cursor:pointer; flex-shrink:0; }
  .mini-copy:hover { background:rgba(0,212,184,0.22); }
  .ok-banner { padding:12px; border-radius:9px; text-align:center; background:rgba(34,197,94,0.1); border:1px solid rgba(34,197,94,0.3); color:#4ade80; font-weight:600; }
  .tab-pane { display:none; flex:1; min-height:0; flex-direction:column; overflow-y:auto; gap:8px; padding-right:2px; }
  .tab-pane.active { display:flex; }
  .err-bar-row { display:flex; flex-direction:column; gap:3px; cursor:pointer; padding:3px 4px; border-radius:6px; }
  .err-bar-row:hover { background:rgba(255,255,255,0.05); }
  .eb-meta { display:flex; justify-content:space-between; align-items:center; font-size:11px; gap:8px; }
  .eb-name { display:inline-flex; align-items:center; gap:6px; color:#e2e8f0; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
  .eb-cnt { white-space:nowrap; font-variant-numeric:tabular-nums; }
  .dot { display:inline-block; width:8px; height:8px; border-radius:2px; flex-shrink:0; }
  .err-link { cursor:pointer; }
  .chip-row3 { display:grid; grid-template-columns:repeat(3, 1fr); gap:6px; }
  .mini-chip { background:rgba(255,255,255,0.03); border:1px solid rgba(255,255,255,0.07); border-radius:8px; padding:5px 8px; }
  .mini-chip span { display:block; font-size:9.3px; color:var(--muted); }
  .mini-chip b { display:block; font-size:11px; margin-top:1px; word-break:break-word; }
  .sub-box { display:flex; flex-direction:column; gap:4px; }
  .sub-title { font-size:10px; text-transform:uppercase; letter-spacing:0.4px; color:var(--muted); font-weight:700; }
  table.compact-tbl { width:100%; border-collapse:collapse; font-size:10.8px; }
  table.compact-tbl th { text-align:left; color:var(--muted); font-weight:600; font-size:10px; padding:4px 6px; border-bottom:1px solid rgba(255,255,255,0.09); background:rgba(0,0,0,0.2); }
  table.compact-tbl td { padding:4px 6px; border-bottom:1px solid rgba(255,255,255,0.05); }
  .num { text-align:right; font-variant-numeric:tabular-nums; }
  .muted { color:var(--muted); } .xs { font-size:10px; } .right { margin-left:auto; }
  .ok-txt { color:#4ade80; } .warn-txt { color:#facc15; } .crit-txt { color:#f87171; }
  .pct-txt { color:#7dd3fc; font-weight:700; }
  .log-list { display:flex; flex-direction:column; gap:3px; font-family:ui-monospace, SFMono-Regular, monospace; font-size:10.2px; }
  .log-ln { display:flex; gap:6px; padding:3px 5px; background:rgba(255,255,255,0.025); border-radius:5px; color:#cbd5e1; word-break:break-word; }
  .log-ln.hidden { display:none; }
  .log-tag { font-weight:700; border:1px solid; border-radius:4px; padding:0 4px; font-size:9.2px; flex-shrink:0; }
  .empty-msg { padding:8px; color:var(--muted); text-align:center; font-size:11px; }
  .tab-bar { display:flex; gap:4px; margin-bottom:6px; }
  .tab-bar .pill-btn { border-radius:6px; padding:4px 10px; }
  .footer { text-align:center; font-size:10px; color:var(--muted); flex-shrink:0; }
  .modal-bg { display:none; position:fixed; inset:0; background:rgba(0,0,0,0.7); z-index:99; align-items:center; justify-content:center; }
  .modal-bg.show { display:flex; }
  .modal { background:var(--card); border:1px solid var(--border); border-radius:12px; padding:14px; max-width:90vw; max-height:80vh; overflow-y:auto; }
  .modal textarea { width:60vw; height:50vh; background:#0a0f19; color:#e6edf3; border:1px solid var(--border); border-radius:8px; padding:8px; font-family:ui-monospace, monospace; font-size:11px; }
  .toast { position:fixed; bottom:20px; right:20px; background:#00d4b8; color:#051319; padding:8px 14px; border-radius:8px; font-weight:700; font-size:12px; opacity:0; transition:opacity 0.3s; pointer-events:none; }
  .toast.show { opacity:1; }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="brand">
      <div class="brand-top">
        <h1>⚙️ SysDiag 2D</h1>
        <span class="badge __OVERALL_CLS__">__OVERALL_VERDICT__</span>
      </div>
      <div class="sub-meta">__HOST__ · __OS__ · Kernel __KERNEL__ (__ARCH__) · Uptime __UPTIME__ · __NOW__</div>
    </div>
    <div class="hdr-right">
      <div class="kpi __OVERALL_CLS__"><span>Điểm</span><b>__SCORE__/100</b></div>
      <div class="kpi __DISK_CLS__"><span>Ổ cứng</span><b>__DISK_LABEL__</b></div>
      <div class="kpi __RAM_CLS__"><span>RAM</span><b>__RAM_VERDICT__</b></div>
      <div class="kpi __CPU_CLS__"><span>CPU</span><b>__CPU_VERDICT__</b></div>
      <button class="btn" onclick="copyReport()">📋 Copy</button>
      <button class="btn ghost" onclick="showReport()">📄 Text</button>
    </div>
  </div>

  <div class="hw-row">
    <div class="card">
      <div class="card-head"><h2>💾 Ổ cứng & S.M.A.R.T</h2><span class="badge __DISK_CLS__">__DISK_LABEL__</span></div>
      <div class="card-scroll">__DISK_BODY__</div>
    </div>
    <div class="card">
      <div class="card-head"><h2>🧠 RAM & Swap</h2><span class="badge __RAM_CLS__">__RAM_VERDICT__</span></div>
      <div class="card-scroll">
        <div class="ring-row">__RAM_RING__<div class="ring-side">__RAM_BAR__</div></div>
        __RAM_GRID__
        <div class="sub-lbl">Thanh RAM</div>__RAM_STICKS__
        <div class="sub-lbl">Top RAM</div><ul class="top-list">__TOP_RAM__</ul>
      </div>
    </div>
    <div class="card">
      <div class="card-head"><h2>🔥 CPU & Nhiệt độ</h2><span class="badge __CPU_CLS__">__CPU_VERDICT__</span></div>
      <div class="card-scroll">
        <div class="ring-row">__CPU_RING__<div class="ring-side">__CPU_BAR__</div></div>
        __CPU_GRID__
        <div class="sub-lbl">Top CPU</div><ul class="top-list">__TOP_CPU__</ul>
      </div>
    </div>
  </div>

  <div class="diag-row">
    <div class="card">
      <div class="card-head"><h2>🚨 Chẩn đoán lỗi (__ISSUE_COUNT__ mục)</h2></div>
      <div class="card-scroll">__ISSUE_CARDS__</div>
    </div>
    <div class="card">
      <div class="tab-bar">
        <button class="pill-btn active" data-tab="errs">Biểu đồ lỗi</button>
        <button class="pill-btn" data-tab="logs">Log mẫu</button>
        <button class="pill-btn" data-tab="sensors">Sensors</button>
        <button class="pill-btn" data-tab="parts">Phân vùng</button>
      </div>
      <div class="tab-pane active" data-pane="errs">
        <div class="bar-track" style="height:14px">__ERR_STACK_BAR__</div>
        __ERR_ROWS__
        <div class="chip-row3">__BOOT_CHIPS__</div>
        __CRASH_SECTION__
      </div>
      <div class="tab-pane" data-pane="logs">
        <div class="pill-group" id="logFilters">__LOG_FILTERS__</div>
        <div class="log-list" id="logList">__LOG_LINES__</div>
      </div>
      <div class="tab-pane" data-pane="sensors">
        <table class="compact-tbl"><thead><tr><th>Cảm biến</th><th>Mức</th><th class="num">°C</th></tr></thead><tbody>__SENSOR_ROWS__</tbody></table>
      </div>
      <div class="tab-pane" data-pane="parts">
        <table class="compact-tbl"><thead><tr><th>Mount / FS</th><th class="num">Dung lượng</th><th class="num">%</th></tr></thead><tbody>__PART_ROWS__</tbody></table>
        <div class="sub-title">Swap</div>
        <table class="compact-tbl"><thead><tr><th>Thiết bị</th><th>Loại</th><th class="num">Đã dùng</th></tr></thead><tbody>__SWAP_ROWS__</tbody></table>
      </div>
    </div>
  </div>

  <div class="footer">SysDiag 2D · Báo cáo tạo lúc __NOW__ · Lưu tại __REPORT_FILE__</div>
</div>

<div class="modal-bg" id="modalBg" onclick="if(event.target===this)closeReport()">
  <div class="modal">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px">
      <b style="font-size:13px">📄 Báo cáo dạng text</b>
      <button class="btn ghost" onclick="closeReport()">Đóng</button>
    </div>
    <textarea id="reportText" readonly></textarea>
    <div style="text-align:right;margin-top:8px">
      <button class="btn" onclick="copyTextarea()">📋 Chép toàn bộ</button>
    </div>
  </div>
</div>

<div class="toast" id="toast">Đã chép!</div>

<script>
const REPORT_TEXT = __COPY_JSON__;
function showToast(msg) {
  const t = document.getElementById('toast');
  t.textContent = msg || 'Đã chép!';
  t.classList.add('show');
  setTimeout(() => t.classList.remove('show'), 1600);
}
function copyReport() {
  navigator.clipboard.writeText(REPORT_TEXT).then(() => showToast('Đã chép báo cáo!'));
}
function showReport() {
  document.getElementById('reportText').value = REPORT_TEXT;
  document.getElementById('modalBg').classList.add('show');
}
function closeReport() { document.getElementById('modalBg').classList.remove('show'); }
function copyTextarea() {
  const ta = document.getElementById('reportText');
  ta.select(); document.execCommand('copy'); showToast('Đã chép!');
}
document.querySelectorAll('.mini-copy').forEach(btn => {
  btn.addEventListener('click', () => {
    const cmd = btn.getAttribute('data-cmd');
    navigator.clipboard.writeText(cmd).then(() => showToast('Đã chép lệnh!'));
  });
});
document.querySelectorAll('.tab-bar .pill-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    const tab = btn.getAttribute('data-tab');
    document.querySelectorAll('.tab-bar .pill-btn').forEach(b => b.classList.remove('active'));
    btn.classList.add('active');
    document.querySelectorAll('.tab-pane').forEach(p => {
      p.classList.toggle('active', p.getAttribute('data-pane') === tab);
    });
  });
});
const logFilters = document.getElementById('logFilters');
if (logFilters) {
  logFilters.querySelectorAll('.pill-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      const cat = btn.getAttribute('data-logcat');
      logFilters.querySelectorAll('.pill-btn').forEach(b => b.classList.remove('active'));
      btn.classList.add('active');
      document.querySelectorAll('#logList .log-ln').forEach(ln => {
        if (cat === 'all') ln.classList.remove('hidden');
        else ln.classList.toggle('hidden', ln.getAttribute('data-logcat') !== cat);
      });
    });
  });
}
document.querySelectorAll('.err-link').forEach(el => {
  el.addEventListener('click', () => {
    const cat = el.getAttribute('data-filter-cat');
    const tabBtn = document.querySelector('.tab-bar .pill-btn[data-tab="logs"]');
    if (tabBtn) tabBtn.click();
    const filterBtn = document.querySelector(`#logFilters .pill-btn[data-logcat="${CSS.escape(cat)}"]`);
    if (filterBtn) filterBtn.click();
  });
});
</script>
</body>
</html>"""

copy_lines = [
    f"BÁO CÁO SYSDIAG 2D ({now_str})",
    f"Máy: {hostname} | OS: {os_name} | Kernel: {kernel} ({arch}) | Uptime: {uptime_str}",
    f"Tổng thể: {score}/100 ({overall_verdict}) | Ổ cứng: {disk_overall_label} | RAM: {ram_verdict} | CPU: {cpu_verdict}",
    "", "1. Ổ CỨNG & S.M.A.R.T:",
]
for d in disks:
    t_s = f"{d['temp']}°C" if d["temp"] is not None else "N/A"
    extra = f"Spare:{d['spare']}%, Used:{d['used']}%" if d["is_nvme"] else f"R:{d['realloc']} P:{d['pending']} U:{d['uncorr']} CRC:{d['crc']}"
    copy_lines.append(f"- {d['dev']} ({d['model']} - {d['size']} - {d['kind']}): SMART {d['health_label']}, Bad={d['bad_total']} ({extra}), POH={fmt_hours(d['poh'])}, Temp={t_s}")
    for pt in d["parts"]:
        copy_lines.append(f"  + {pt['mount']} ({pt['fs']}, {pt['fstype']}): {fmt_bytes(pt['used_b'])} / {fmt_bytes(pt['total_b'])} ({pt['used_pct']:.1f}%)")
copy_lines += [
    "", f"2. RAM & SWAP — {ram_verdict}:",
    f"- RAM: {ram_used_mb:,} / {ram_total_mb:,} MB ({ram_pct:.1f}%) | Khả dụng: {ram_avail_mb:,} MB | Cache: {ram_cache_mb:,} MB | {ram_hw_short}",
    f"- Swap: {swap_used_mb:,} / {swap_total_mb:,} MB ({swap_pct:.1f}%) | earlyoom: {'Bật' if earlyoom_active else 'Tắt'} | PSI mem10: {psi_mem['some10']:.1f}%",
    "", f"3. CPU & NHIỆT ĐỘ — {cpu_verdict}:",
    f"- {cpu_model} ({physical_cores}C/{logical_cpus}T, L3: {l3_cache})",
    f"- Tải: {cpu_usage:.1f}% (User {cpu_user_pct:.1f}%, Sys {cpu_sys_pct:.1f}%, IOwait {cpu_iow_pct:.1f}%) | Load: {load_str} | Xung: {freq_disp} | Temp CPU: {cpu_temp_disp} | Max: {max_temp:.0f}°C ({max_temp_src})",
    "", f"4. PHÂN TÍCH LỖI ({len(issues)} mục | {total_err_events:,} dòng log lỗi):",
]
for it in issues:
    copy_lines.append(f"- [{it['sev'].upper()} | {it['tag']}] {it['title']}")
    copy_lines.append(f"  Nên làm: {it['action']}")
    if it["cmd"]: copy_lines.append(f"  Lệnh: {it['cmd']}")
copy_text = "\n".join(copy_lines)

repl = {
    "__HOST__": html.escape(hostname), "__OS__": html.escape(os_name), "__KERNEL__": html.escape(kernel),
    "__ARCH__": html.escape(arch), "__UPTIME__": html.escape(uptime_str), "__NOW__": html.escape(now_str),
    "__OVERALL_CLS__": badge_cls(overall_status), "__OVERALL_VERDICT__": html.escape(overall_verdict),
    "__SCORE__": str(score), "__DISK_CLS__": badge_cls(disk_overall_status), "__DISK_LABEL__": html.escape(disk_overall_label),
    "__RAM_CLS__": badge_cls(ram_status), "__RAM_VERDICT__": html.escape(ram_verdict),
    "__CPU_CLS__": badge_cls(cpu_status), "__CPU_VERDICT__": html.escape(cpu_verdict),
    "__DISK_BODY__": disk_card_body, "__RAM_RING__": ram_ring, "__RAM_BAR__": ram_bar,
    "__RAM_GRID__": ram_grid, "__RAM_STICKS__": ram_sticks_html, "__TOP_RAM__": top_ram_html,
    "__CPU_RING__": cpu_ring, "__CPU_BAR__": cpu_bar, "__CPU_GRID__": cpu_grid, "__TOP_CPU__": top_cpu_html,
    "__ISSUE_COUNT__": str(len(issues)), "__ISSUE_CARDS__": "".join(issue_cards),
    "__ERR_STACK_BAR__": err_stack_bar, "__ERR_ROWS__": err_rows_html,
    "__BOOT_CHIPS__": boot_chips, "__CRASH_SECTION__": crash_section,
    "__LOG_FILTERS__": "".join(log_filter_btns), "__LOG_LINES__": "".join(log_lines_html),
    "__SENSOR_ROWS__": "".join(sensor_rows) or '<tr><td colspan="3" class="muted">N/A</td></tr>',
    "__PART_ROWS__": "".join(part_rows_all) or '<tr><td colspan="3" class="muted">N/A</td></tr>',
    "__SWAP_ROWS__": "".join(swap_rows_all) or '<tr><td colspan="3" class="muted">Chưa có swap</td></tr>',
    "__COPY_JSON__": json.dumps(copy_text), "__REPORT_FILE__": html.escape(report_file),
}
out_html = html_template
for k, v in repl.items():
    out_html = out_html.replace(k, v)

with open(report_file, "w", encoding="utf-8") as f:
    f.write(out_html)

print(f"\n\033[1;32m✔ Đã tạo báo cáo HTML:\033[0m {report_file}")
try:
    import subprocess
    subprocess.Popen(["xdg-open", report_file], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
except Exception:
    pass
PYEOF

echo -e "${GREEN}✔ Hoàn tất! Mở báo cáo: ${REPORT_FILE}${NC}"

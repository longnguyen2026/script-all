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

if [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}[!] Cần quyền sudo để đọc S.M.A.R.T, RAM (dmidecode), dpkg và log hệ thống...${NC}"
    sudo -v
fi

# ===== TỰ ĐỘNG KIỂM TRA & CÀI CÔNG CỤ CÒN THIẾU =====
ensure_deps() {
    local missing=()
    command -v python3 >/dev/null 2>&1 || missing+=(python3)
    command -v smartctl >/dev/null 2>&1 || missing+=(smartmontools)
    command -v dmidecode >/dev/null 2>&1 || missing+=(dmidecode)
    command -v sensors >/dev/null 2>&1 || missing+=(lm-sensors)
    command -v lspci >/dev/null 2>&1 || missing+=(pciutils)

    if ((${#missing[@]} > 0)); then
        echo -e "${YELLOW}[!] Thiếu công cụ chẩn đoán: ${missing[*]}${NC}"
        echo -e "${CYAN} -> Đang tự động cài đặt để lấy đầy đủ kết quả...${NC}"
        $SUDO apt-get update -qq || true
        if ! $SUDO apt-get install -y --no-install-recommends "${missing[@]}"; then
            echo -e "${YELLOW}[!] apt-get gặp lỗi, thử xóa cache .bin và cài lại...${NC}"
            $SUDO rm -f /var/cache/apt/pkgcache.bin /var/cache/apt/srcpkgcache.bin
            $SUDO apt-get install -y --no-install-recommends "${missing[@]}" || \
                echo -e "${RED}[!] Không thể cài một số gói (${missing[*]}). Script sẽ bỏ qua phần đó và tiếp tục quét.${NC}"
        fi
    fi
}

ensure_deps

WORK_DIR=$(mktemp -d)
REPORT_FILE="/tmp/sysdiag-3.1-report-${REAL_USER}.html"
REPORT_JSON="/tmp/sysdiag-3.1-report-${REAL_USER}.json"
REPORT_TXT="/tmp/sysdiag-3.1-report-${REAL_USER}.txt"
cleanup() { [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"; }
trap cleanup EXIT

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}   SYSDIAG 3.1 - ADVANCED LINUX DIAGNOSTICS                     ${NC}"
echo -e "${CYAN}================================================================${NC}"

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

# 1. Ổ CỨNG & S.M.A.R.T
echo -e "${CYAN}[1/6] Đang quét ổ cứng, S.M.A.R.T & phân vùng...${NC}"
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
    if ! command -v smartctl >/dev/null 2>&1; then
        I_OUT="smartctl chưa được cài đặt"; H_OUT=""; A_OUT=""; T_OUT=""
    else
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
    fi
    printf '%s\n' "$I_OUT" > "$WORK_DIR/smart/${d}.info"
    printf '%s\n' "$H_OUT" > "$WORK_DIR/smart/${d}.health"
    printf '%s\n' "$A_OUT" > "$WORK_DIR/smart/${d}.attr"
    printf '%s\n' "$T_OUT" > "$WORK_DIR/smart/${d}.selftest"
done

# 2. CPU
echo -e "${CYAN}[2/6] Đang đo CPU, iowait, hạ xung nhiệt & PSI...${NC}"
LC_ALL=C lscpu > "$WORK_DIR/lscpu.txt" 2>/dev/null || true
cat /proc/loadavg > "$WORK_DIR/loadavg.txt" 2>/dev/null || true
cat /proc/cpuinfo > "$WORK_DIR/cpuinfo.txt" 2>/dev/null || true
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor > "$WORK_DIR/cpu_gov.txt" 2>/dev/null || true
for pr in cpu memory io; do
    if [ -r "/proc/pressure/$pr" ]; then cat "/proc/pressure/$pr" > "$WORK_DIR/psi_${pr}.txt" 2>/dev/null || true
    else : > "$WORK_DIR/psi_${pr}.txt"; fi
done
grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat1.txt" 2>/dev/null || true
sleep 2
grep -m1 '^cpu ' /proc/stat > "$WORK_DIR/cpu_stat2.txt" 2>/dev/null || true
{ ps -eo %cpu,%mem,rss,comm --sort=-%cpu --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_cpu.txt" || true

# 3. RAM
echo -e "${CYAN}[3/6] Đang đọc RAM, khe nhớ, Swap & tiến trình...${NC}"
cat /proc/meminfo > "$WORK_DIR/meminfo.txt" 2>/dev/null || true
LC_ALL=C swapon --show=NAME,TYPE,SIZE,USED --noheadings --bytes > "$WORK_DIR/swapon.txt" 2>/dev/null || true
if command -v dmidecode >/dev/null 2>&1; then
    LC_ALL=C $SUDO dmidecode -t memory > "$WORK_DIR/dmidecode.txt" 2>/dev/null || true
else : > "$WORK_DIR/dmidecode.txt"; fi
{ ps -eo %mem,rss,%cpu,comm --sort=-rss --no-headers 2>/dev/null || true; } | head -n 8 > "$WORK_DIR/top_ram.txt" || true
systemctl is-active --quiet earlyoom 2>/dev/null && echo "active" > "$WORK_DIR/earlyoom.txt" || echo "inactive" > "$WORK_DIR/earlyoom.txt"
LC_ALL=C systemctl --failed --no-legend --plain > "$WORK_DIR/failed_units.txt" 2>/dev/null || true

# 4. KIỂM TRA TÍNH TOÀN VẸN DPKG
echo -e "${CYAN}[4/6] Đang kiểm tra tính toàn vẹn cơ sở dữ liệu dpkg...${NC}"
$SUDO dpkg --audit > "$WORK_DIR/dpkg_audit.txt" 2>&1 || true
$SUDO grep -HnEv '^(/|\./|$)' /var/lib/dpkg/info/*.list 2>/dev/null | head -n 20 > "$WORK_DIR/dpkg_corrupt.txt" || true

# 5. NHIỆT ĐỘ
echo -e "${CYAN}[5/6] Đang đọc cảm biến nhiệt độ...${NC}"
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

# 6. LOG
echo -e "${CYAN}[6/6] Đang phân tích lỗi động, SIGSEGV & nhật ký treo/đứng máy...${NC}"
if LC_ALL=C $SUDO journalctl -b -1 -n 1 --no-pager >/dev/null 2>&1; then
    echo "yes" > "$WORK_DIR/has_prev.txt"
    LC_ALL=C $SUDO journalctl -b -1 --no-pager -o short-iso -p 0..3 -n 4000 > "$WORK_DIR/prev_err.log" 2>/dev/null || true
else
    echo "no" > "$WORK_DIR/has_prev.txt"; : > "$WORK_DIR/prev_err.log"
fi
LC_ALL=C $SUDO journalctl -b 0 --no-pager -o short-iso -p 0..3 -n 4000 > "$WORK_DIR/curr_err.log" 2>/dev/null || true
LC_ALL=C $SUDO journalctl -k -b 0 --no-pager -o short-iso -p 0..4 -n 2000 > "$WORK_DIR/curr_kern.log" 2>/dev/null || true

WORK_DIR="$WORK_DIR" REPORT_FILE="$REPORT_FILE" REPORT_JSON="$REPORT_JSON" REPORT_TXT="$REPORT_TXT" python3 - <<'PYEOF'
import collections, datetime, html, json, os, pathlib, re

wd = pathlib.Path(os.environ["WORK_DIR"])
report_file = os.environ["REPORT_FILE"]
report_json = os.environ["REPORT_JSON"]
report_txt = os.environ["REPORT_TXT"]

def read_txt(p, default=""):
    try: return pathlib.Path(p).read_text(encoding="utf-8", errors="replace").strip()
    except Exception: return default

def first_int(text, default=0):
    m = re.search(r"([0-9][0-9,]*)", str(text or ""))
    return int(m.group(1).replace(",", "")) if m else default

def fmt_hours(h):
    if h is None: return "N/A"
    d = h // 24
    return f"{h:,}h (~{d:,} ngày)" if d >= 1 else f"{h:,}h"

hostname = read_txt(wd / "hostname.txt", "unknown")
kernel = read_txt(wd / "kernel.txt", "unknown")
os_name = read_txt(wd / "os.txt", "Linux")
uptime_str = read_txt(wd / "uptime.txt", "N/A")
earlyoom_active = read_txt(wd / "earlyoom.txt") == "active"
failed_names = [re.sub(r"^[●*]\s*", "", ln).split()[0] for ln in read_txt(wd / "failed_units.txt").splitlines() if ln.strip()]
dpkg_audit = read_txt(wd / "dpkg_audit.txt")
dpkg_corrupt = [ln for ln in read_txt(wd / "dpkg_corrupt.txt").splitlines() if ln.strip()]
now_str = datetime.datetime.now().strftime("%d/%m/%Y %H:%M:%S")

# Temps
cpu_temp = None; max_temp = 0.0; max_temp_src = "N/A"
for ln in read_txt(wd / "temps.txt").splitlines():
    parts = ln.split("|", 2)
    if len(parts) != 3: continue
    try: val = int(parts[2])
    except ValueError: continue
    c = val / 1000.0 if 0 < val < 150000 else (float(val) if 0 < val < 150 else 0.0)
    if c > max_temp: max_temp, max_temp_src = round(c, 1), parts[1]
    if any(k in parts[1].lower() for k in ("x86_pkg_temp", "package id", "coretemp", "k10temp", "tctl")):
        if cpu_temp is None or c > cpu_temp: cpu_temp = round(c, 1)

# Disks
disks = []
try: lsblk_data = json.loads(read_txt(wd / "lsblk.json", '{"blockdevices":[]}'))
except Exception: lsblk_data = {"blockdevices": []}

for b in lsblk_data.get("blockdevices", []):
    name = str(b.get("name", ""))
    if b.get("type") != "disk" or re.match(r"^(zram|loop|ram|sr)", name): continue
    model = str(b.get("model") or "Unknown").strip()
    size = str(b.get("size") or "N/A").strip()
    tran = str(b.get("tran") or "").upper()
    rota = str(b.get("rota", "")).lower() in ("true", "1")
    kind = "NVMe" if name.startswith("nvme") else ("HDD" if rota else "SSD")
    if tran and tran not in kind: kind = f"{kind}/{tran}"
    h_txt = read_txt(wd / "smart" / f"{name}.health")
    a_txt = read_txt(wd / "smart" / f"{name}.attr")
    mh = re.search(r"(?:overall-health[^:]*|SMART Health Status)\s*:\s*([^\r\n]+)", h_txt, re.I)
    health = mh.group(1).strip() if mh else "N/A"
    bad = 0; poh = None; temp = None; life = None
    for ln in a_txt.splitlines():
        p = ln.split()
        if len(p) >= 10 and p[0].isdigit():
            aid, al, raw = int(p[0]), p[1].lower(), first_int(" ".join(p[9:]))
            if aid in (5, 197, 198): bad += raw
            elif aid == 9: poh = raw
            elif aid in (194, 190) and temp is None and 0 < raw < 120: temp = raw
            elif aid == 231 and "life" in al and p[3].isdigit(): life = int(p[3])
    disks.append({"dev": f"/dev/{name}", "model": model, "size": size, "kind": kind,
                  "health": health, "bad": bad, "poh": poh, "temp": temp, "life": life})

# CPU
def parse_cpu_stat(p):
    toks = read_txt(p).split()
    if len(toks) >= 6:
        f = [int(x) for x in toks[1:9] if x.isdigit()]
        while len(f) < 8: f.append(0)
        return f[0]+f[1], f[2]+f[5]+f[6], f[3], f[4], sum(f)
    return 0,0,0,0,0
u1,s1,id1,io1,t1 = parse_cpu_stat(wd / "cpu_stat1.txt")
u2,s2,id2,io2,t2 = parse_cpu_stat(wd / "cpu_stat2.txt")
dt = t2 - t1
cpu_pct = round(((u2-u1)+(s2-s1))/dt*100, 1) if dt > 0 else 0.0
iow_pct = round((io2-io1)/dt*100, 1) if dt > 0 else 0.0
load_str = " / ".join(read_txt(wd / "loadavg.txt").split()[:3]) or "N/A"
lscpu_txt = read_txt(wd / "lscpu.txt")
mc = re.search(r"(?im)^Model name:\s*(.+)$", lscpu_txt)
cpu_model = mc.group(1).strip() if mc else "CPU"

# RAM
mem = {ln.split(":",1)[0].strip(): first_int(ln.split(":",1)[1]) for ln in read_txt(wd / "meminfo.txt").splitlines() if ":" in ln}
ram_tot = round(mem.get("MemTotal", 0)/1024)
ram_used = round(max(0, mem.get("MemTotal",0) - mem.get("MemAvailable",0))/1024)
ram_pct = round(ram_used / ram_tot * 100, 1) if ram_tot else 0.0
swap_tot = round(mem.get("SwapTotal", 0)/1024)
swap_used = round(max(0, mem.get("SwapTotal",0) - mem.get("SwapFree",0))/1024)

# Log crash / SIGSEGV
crash_procs = collections.Counter()
for fn in ("prev_err.log", "curr_err.log", "curr_kern.log"):
    for ln in (wd / fn).read_text(encoding="utf-8", errors="replace").splitlines():
        m1 = re.search(r"Process\s+\d+\s+\(([^)]+)\).*?dumped core", ln)
        m2 = re.search(r"\b([a-zA-Z0-9_.\-]+)\[\d+\]:\s*segfault at", ln)
        if m1: crash_procs[m1.group(1)] += 1
        elif m2: crash_procs[m2.group(1)] += 1

# Issues & Score
issues = []; score = 100
for d in disks:
    if "FAIL" in d["health"].upper() or d["bad"] > 0:
        score -= 40; issues.append(("NGUY HIỂM", "Ổ cứng", f"{d['dev']} lỗi SMART/bad sector ({d['bad']}).", "Sao lưu dữ liệu và thay ổ."))
if dpkg_corrupt:
    score -= 25
    issues.append(("NGUY HIỂM", "Hỏng dữ liệu dpkg", f"Phát hiện {len(dpkg_corrupt)} dòng lỗi trong /var/lib/dpkg/info/*.list (nghi lỗi RAM/bit-flip).", "Xem file bị lỗi rồi chạy cài lại gói hoặc kiểm tra RAM bằng Memtest86+."))
if dpkg_audit:
    score -= 10
    issues.append(("CẢNH BÁO", "dpkg dang dở", "dpkg --audit báo có gói chưa cấu hình hoàn tất.", "Kiểm tra lại RAM trước khi sửa gói."))
if crash_procs:
    score -= min(20, 4 * len(crash_procs))
    for p, c in crash_procs.most_common(6):
        issues.append(("CẢNH BÁO", "Crash / SIGSEGV", f"Tiến trình '{p}' bị crash/segfault {c} lần.", "Nếu ≥ 2 tiến trình khác nhau cùng SIGSEGV, ưu tiên chạy Memtest86+ kiểm tra RAM vật lý."))
if failed_names:
    score -= min(8, 3 * len(failed_names))
    issues.append(("CẢNH BÁO", "Systemd failed", f"Dịch vụ lỗi: {', '.join(failed_names[:5])}", f"Chạy: sudo journalctl -u {failed_names[0]} -b -n 25"))
if iow_pct >= 20:
    score -= 10
    issues.append(("CẢNH BÁO", "Nghẽn I/O", f"CPU iowait cao ({iow_pct}%).", "Kiểm tra tiến trình ghi ổ đĩa bằng: sudo iotop -oPa"))

score = max(0, min(100, score))
verdict = "ỔN ĐỊNH" if score >= 85 else ("CẦN LƯU Ý" if score >= 60 else "NGUY HIỂM")

lines = [
    "=" * 68,
    f"  SYSDIAG 3.1 ({now_str}) | {hostname} | {os_name} | Kernel {kernel}",
    f"  KẾT LUẬN: {verdict} ({score}/100)",
    "=" * 68,
    "[1] Ổ CỨNG:",
]
for d in disks:
    lines.append(f" • {d['dev']} ({d['model']} - {d['size']} - {d['kind']}): {d['health']} | Bad={d['bad']} | Life={d['life'] if d['life'] is not None else 'N/A'}% | POH={fmt_hours(d['poh'])} | Temp={d['temp'] if d['temp'] is not None else 'N/A'}°C")
lines += [
    f"[2] RAM: {ram_used:,}/{ram_tot:,} MB ({ram_pct}%) | Swap: {swap_used:,}/{swap_tot:,} MB | earlyoom: {'Bật' if earlyoom_active else 'Tắt'}",
    f"[3] CPU: {cpu_model} | {cpu_pct}% (iowait {iow_pct}%) | Load: {load_str} | Temp: {cpu_temp if cpu_temp is not None else 'N/A'}°C | Max: {max_temp}°C ({max_temp_src})",
    f"[4] LỖI & CẢNH BÁO ({len(issues)} mục):",
]
for i, (sev, tag, msg, act) in enumerate(issues, 1):
    lines.append(f"  {i}. [{sev} | {tag}] {msg}")
    lines.append(f"     -> Nên làm: {act}")
if not issues:
    lines.append("  ✔ Không phát hiện lỗi phần cứng hoặc crash ứng dụng.")

txt_out = "\n".join(lines)
print("\n" + txt_out)
pathlib.Path(report_txt).write_text(txt_out, encoding="utf-8")

json_data = {
    "version": "3.1", "generated_at": now_str, "hostname": hostname, "os": os_name, "kernel": kernel,
    "score": score, "verdict": verdict, "disks": disks,
    "ram": {"used_mb": ram_used, "total_mb": ram_tot, "pct": ram_pct, "swap_used_mb": swap_used, "swap_total_mb": swap_tot, "earlyoom": earlyoom_active},
    "cpu": {"model": cpu_model, "usage_pct": cpu_pct, "iowait_pct": iow_pct, "load": load_str, "temp_c": cpu_temp, "max_temp_c": max_temp},
    "dpkg_corrupt_lines": dpkg_corrupt,
    "crash_procs": dict(crash_procs),
    "failed_services": failed_names,
    "issues": [{"severity": s, "tag": t, "message": m, "action": a} for s, t, m, a in issues],
}
pathlib.Path(report_json).write_text(json.dumps(json_data, ensure_ascii=False, indent=2), encoding="utf-8")

html_out = f"""<!DOCTYPE html><html lang="vi"><head><meta charset="utf-8"><title>SysDiag 3.1 · {html.escape(hostname)}</title>
<style>body{{background:#0b1320;color:#e6edf3;font-family:system-ui,sans-serif;padding:24px}}
pre{{background:#111c2d;border:1px solid #24364d;border-radius:10px;padding:18px;font-size:13px;line-height:1.5;overflow:auto}}</style></head>
<body><h2>SYSDIAG 3.1 — {html.escape(hostname)} ({score}/100 · {verdict})</h2><pre>{html.escape(txt_out)}</pre></body></html>"""
pathlib.Path(report_file).write_text(html_out, encoding="utf-8")
PYEOF

echo -e "\n${GREEN}✔ Hoàn tất!${NC}"
echo -e "  • HTML: ${REPORT_FILE}"
echo -e "  • JSON: ${REPORT_JSON}"
echo -e "  • TXT : ${REPORT_TXT}"

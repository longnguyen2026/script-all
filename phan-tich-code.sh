#!/usr/bin/env bash
set -euo pipefail

TARGET="${1:-.}"
REPORT_FILE="/tmp/codestat-report.html"

if [ ! -e "$TARGET" ]; then
    echo -e "\033[1;31mLỗi: Không tìm thấy '$TARGET'\033[0m"
    exit 1
fi

# Tự cài cloc nếu chưa có
if ! command -v cloc >/dev/null 2>&1; then
    echo -e "\033[1;33mĐang cài đặt cloc...\033[0m"
    sudo apt-get update -qq && sudo apt-get install -y cloc
fi

TMP_DIR=""
CLOC_FILE=$(mktemp)
cleanup() {
    [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ] && rm -rf "$TMP_DIR"
    [ -f "$CLOC_FILE" ] && rm -f "$CLOC_FILE"
}
trap cleanup EXIT

SCAN_DIR="$TARGET"
ELF_LIST=""

# Nếu là file .deb -> giải nén tạm và quét thêm binary ELF
if [ -f "$TARGET" ] && [[ "$TARGET" == *.deb ]]; then
    TMP_DIR=$(mktemp -d)
    echo -e "\033[1;36mĐang giải nén gói .deb:\033[0m $TARGET"
    dpkg-deb -x "$TARGET" "$TMP_DIR"
    SCAN_DIR="$TMP_DIR"

    while IFS= read -r -d '' binfile; do
        if file "$binfile" 2>/dev/null | grep -q "ELF"; then
            rel_path="${binfile#$TMP_DIR}"
            lang_hint=$(strings "$binfile" 2>/dev/null | grep -oE "rustc [0-9.]+|go1\.[0-9.]+|GCC: \([^)]+\)|clang version [0-9.]+|PyInstaller|Electron" | head -n 1 || true)
            ELF_LIST+="${rel_path}|${lang_hint:-C/C++ hoặc Binary đã strip}"$'\n'
        fi
    done < <(find "$TMP_DIR" -type f -executable -print0)
fi

echo -e "\033[1;36mĐang phân tích:\033[0m $TARGET ..."

cloc --timeout=0 --quiet \
    --exclude-dir=target,.git,build-deb,node_modules,dist,build,vendor \
    --exclude-lang="PO File,Markdown,YAML,TOML,XML,JSON,Text,SVG,Properties" \
    --json "$SCAN_DIR" > "$CLOC_FILE" || true

# Xử lý dữ liệu + in Terminal + xuất báo cáo HTML 3D offline khổ ngang
TARGET_NAME="$(realpath "$TARGET" 2>/dev/null || echo "$TARGET")" \
REPORT_FILE="$REPORT_FILE" \
CLOC_FILE="$CLOC_FILE" \
ELF_LIST="$ELF_LIST" \
python3 - <<'PYEOF'
import json, os, html
from datetime import datetime

cloc_file = os.environ["CLOC_FILE"]
target_name = os.environ.get("TARGET_NAME", ".")
report_file = os.environ.get("REPORT_FILE", "/tmp/codestat-report.html")
elf_raw = os.environ.get("ELF_LIST", "").strip()

with open(cloc_file, "r", encoding="utf-8", errors="ignore") as f:
    raw = f.read().strip()

items = []
total_files = 0
total_code = 0

if raw:
    try:
        d = json.loads(raw)
        items = [(k, v["nFiles"], v["code"]) for k, v in d.items() if k not in ("header", "SUM")]
        items.sort(key=lambda x: x[2], reverse=True)
        total_code = sum(x[2] for x in items)
        total_files = d.get("SUM", {}).get("nFiles", sum(x[1] for x in items))
    except json.JSONDecodeError:
        pass

# In bảng màu ra Terminal
print("\n\033[1;36m%-22s %6s %10s %8s\033[0m" % ("Ngon ngu", "Files", "Dong code", "Ty le"))
print("\033[0;90m" + "-" * 50 + "\033[0m")
if items:
    for lang, files, code in items:
        pct = (code / total_code * 100) if total_code else 0
        print("\033[1;37m%-22s\033[0m %6d %10d \033[1;32m%7.2f%%\033[0m" % (lang, files, code, pct))
    print("\033[0;90m" + "-" * 50 + "\033[0m")
    print("\033[1;33m%-22s %6d %10d %7.2f%%\033[0m" % ("TONG", total_files, total_code, 100.0))
else:
    print("Không tìm thấy file mã nguồn dạng text.")

elf_rows = []
if elf_raw:
    print("\n\033[1;35m=== File nhị phân (ELF) trong .deb ===\033[0m")
    for line in elf_raw.splitlines():
        if "|" in line:
            p, hint = line.split("|", 1)
            elf_rows.append((p, hint))
            print(f"  - {p}  =>  \033[1;36m{hint}\033[0m")

palette = [
    "#ff6b35", "#a855f7", "#00f5d4", "#facc15", "#f472b6",
    "#38bdf8", "#4ade80", "#fb7185", "#818cf8", "#fb923c",
    "#2dd4bf", "#c084fc"
]

chart_data = []
bar_segments = []
table_rows = []

for idx, (lang, files, code) in enumerate(items):
    pct = round((code / total_code * 100), 2) if total_code else 0.0
    color = palette[idx % len(palette)]
    chart_data.append({"name": lang, "y": code, "pct": pct, "files": files, "color": color})
    if pct >= 0.15:
        bar_segments.append(
            f'<div class="seg" data-idx="{idx}" style="width:{pct}%;background:{color}" '
            f'title="{html.escape(lang)}: {pct:.2f}% ({code:,} dòng)"></div>'
        )
    table_rows.append(
        f'<tr data-idx="{idx}">'
        f'<td><span class="dot" style="background:{color};color:{color}"></span>'
        f'<span class="lang-name">{html.escape(lang)}</span></td>'
        f'<td class="num">{files:,}</td>'
        f'<td class="num">{code:,}</td>'
        f'<td class="num pct">{pct:.2f}%</td>'
        f'</tr>'
    )

elf_section = ""
if elf_rows:
    rows_html = "".join(
        f'<tr><td class="elf-path"><code>{html.escape(p)}</code></td><td>{html.escape(h)}</td></tr>'
        for p, h in elf_rows
    )
    elf_section = (
        '<div class="elf-box">'
        '<div class="sub-head">Binary / ELF trong .deb '
        f'<span class="badge">{len(elf_rows)}</span></div>'
        '<div class="elf-scroll"><table>'
        '<thead><tr><th>Đường dẫn</th><th>Trình biên dịch</th></tr></thead>'
        f'<tbody>{rows_html}</tbody></table></div></div>'
    )

generated_at = datetime.now().strftime("%d/%m/%Y %H:%M")

html_template = r"""<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>CodeStat 3D - __TITLE__</title>
<style>
  :root {
    --bg0: #090d16;
    --bg1: #131a2e;
    --card: rgba(18, 24, 38, 0.86);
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

  /* Header */
  .header {
    display: flex; justify-content: space-between; align-items: center;
    gap: 16px; flex-shrink: 0;
    padding: 8px 14px;
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 14px;
    box-shadow: 0 8px 24px rgba(0,0,0,0.35);
  }
  .brand { min-width: 0; }
  .brand h1 {
    margin: 0; font-size: 20px; letter-spacing: 0.6px; line-height: 1.15;
    background: linear-gradient(90deg, #00f5d4, #a855f7, #f472b6);
    -webkit-background-clip: text; -webkit-text-fill-color: transparent;
  }
  .meta {
    display: flex; align-items: center; gap: 10px; margin-top: 2px;
    color: var(--muted); font-size: 12px; font-family: ui-monospace, SFMono-Regular, monospace;
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  .stats { display: flex; gap: 10px; flex-shrink: 0; }
  .pill {
    background: rgba(255,255,255,0.045);
    border: 1px solid rgba(255,255,255,0.1);
    padding: 6px 14px; border-radius: 10px; text-align: right;
    min-width: 108px;
  }
  .pill .lbl { font-size: 10px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.5px; }
  .pill .val { font-size: 18px; font-weight: 700; color: var(--accent); font-variant-numeric: tabular-nums; }
  .pill.purple .val { color: #c084fc; }

  /* Stacked Language Bar */
  .lang-bar {
    display: flex; height: 11px; flex-shrink: 0;
    border-radius: 999px; overflow: hidden;
    background: #0d1117;
    border: 1px solid rgba(255,255,255,0.07);
    box-shadow: inset 0 2px 6px rgba(0,0,0,0.75);
  }
  .lang-bar .seg {
    height: 100%; cursor: pointer;
    background-image: linear-gradient(180deg, rgba(255,255,255,0.28), rgba(0,0,0,0.18));
    transition: filter 0.15s ease;
  }
  .lang-bar .seg:hover, .lang-bar .seg.active { filter: brightness(1.35); }

  /* Main 3-Column Landscape Grid */
  .main-grid {
    flex: 1; min-height: 0;
    display: grid;
    grid-template-columns: minmax(290px, 1.04fr) minmax(320px, 1.18fr) minmax(300px, 0.94fr);
    gap: 12px;
  }
  .card {
    display: flex; flex-direction: column; min-height: 0; overflow: hidden;
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 16px;
    padding: 12px 14px;
    box-shadow: 0 12px 30px rgba(0,0,0,0.42), inset 0 1px 0 rgba(255,255,255,0.06);
  }
  .card-head {
    display: flex; justify-content: space-between; align-items: center;
    gap: 8px; flex-shrink: 0; margin-bottom: 6px;
  }
  .card-head h2 {
    margin: 0; font-size: 14px; font-weight: 650; color: #dbe5f0; letter-spacing: 0.2px;
  }
  .hint { font-size: 11px; color: var(--muted); }
  .toggle-group {
    display: flex; background: rgba(0,0,0,0.35); padding: 2px;
    border-radius: 8px; border: 1px solid rgba(255,255,255,0.09);
  }
  .toggle-btn {
    border: 0; background: transparent; color: var(--muted);
    font-size: 11px; font-weight: 600; padding: 3px 9px; border-radius: 6px;
    cursor: pointer; transition: all 0.15s ease;
  }
  .toggle-btn.active {
    background: linear-gradient(135deg, #00f5d4, #38bdf8);
    color: #06131c;
    box-shadow: 0 0 10px rgba(0,245,212,0.35);
  }

  .chart-box {
    flex: 1; min-height: 0; position: relative; width: 100%;
  }
  canvas { display: block; width: 100%; height: 100%; }
  #pieCanvas { cursor: grab; }
  #pieCanvas:active { cursor: grabbing; }

  .legend {
    display: flex; flex-wrap: wrap; gap: 5px 7px; flex-shrink: 0;
    margin-top: 6px; padding-top: 7px;
    border-top: 1px solid rgba(255,255,255,0.06);
    max-height: 66px; overflow-y: auto;
  }
  .leg-item {
    display: inline-flex; align-items: center; gap: 5px;
    font-size: 11px; color: #c9d1d9; cursor: pointer;
    padding: 2px 7px; border-radius: 999px;
    background: rgba(255,255,255,0.035);
    border: 1px solid rgba(255,255,255,0.06);
    transition: all 0.15s ease;
  }
  .leg-item:hover, .leg-item.active {
    background: rgba(0,245,212,0.14); border-color: rgba(0,245,212,0.45); color: #fff;
  }
  .leg-item b { color: var(--accent); font-variant-numeric: tabular-nums; }

  /* Table Column */
  .table-scroll { flex: 1; min-height: 0; overflow-y: auto; }
  table { width: 100%; border-collapse: collapse; font-size: 12.5px; }
  thead th {
    position: sticky; top: 0; z-index: 2;
    background: #141c2c; color: var(--muted); font-weight: 600;
    padding: 7px 8px; border-bottom: 1px solid rgba(255,255,255,0.1);
    text-align: left; font-size: 11.5px;
  }
  tbody tr {
    border-bottom: 1px solid rgba(255,255,255,0.05);
    transition: background 0.12s ease; cursor: pointer;
  }
  tbody tr:hover, tbody tr.active { background: rgba(0, 245, 212, 0.11); }
  td { padding: 6px 8px; vertical-align: middle; }
  td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
  td.pct { color: var(--accent); font-weight: 700; }
  .lang-name { white-space: nowrap; }
  .dot {
    display: inline-block; width: 9px; height: 9px; border-radius: 50%;
    margin-right: 7px; box-shadow: 0 0 8px currentColor; vertical-align: middle;
  }

  /* ELF section for .deb */
  .elf-box {
    display: flex; flex-direction: column; min-height: 0; max-height: 38%;
    margin-top: 8px; padding-top: 8px;
    border-top: 1px solid rgba(255,255,255,0.1);
  }
  .sub-head {
    font-size: 12.5px; font-weight: 650; color: #f0abfc;
    margin-bottom: 5px; display: flex; align-items: center; gap: 6px;
  }
  .badge {
    font-size: 10px; padding: 1px 6px; border-radius: 999px;
    background: rgba(168,85,247,0.25); color: #e9d5ff;
  }
  .elf-scroll { flex: 1; min-height: 0; overflow-y: auto; }
  .elf-path code { font-size: 11px; color: #a5f3fc; word-break: break-all; }

  /* Scrollbar */
  ::-webkit-scrollbar { width: 6px; height: 6px; }
  ::-webkit-scrollbar-thumb { background: rgba(255,255,255,0.18); border-radius: 999px; }
  ::-webkit-scrollbar-track { background: transparent; }

  /* Floating Tooltip */
  #tooltip {
    position: fixed; pointer-events: none; z-index: 9999; display: none;
    background: rgba(9, 13, 22, 0.96);
    border: 1px solid rgba(0, 245, 212, 0.45);
    border-radius: 10px; padding: 8px 11px;
    box-shadow: 0 10px 28px rgba(0,0,0,0.65);
    font-size: 12px; color: #f0f6fc; line-height: 1.45;
  }
  #tooltip .tt-title { font-weight: 700; display: flex; align-items: center; gap: 6px; margin-bottom: 2px; }
  #tooltip .tt-pct { color: var(--accent); font-weight: 700; }

  /* Fallback for narrow windows */
  @media (max-width: 1050px) {
    html, body { height: auto; overflow: auto; }
    .wrap { height: auto; }
    .main-grid { grid-template-columns: 1fr; }
    .chart-box { height: 320px; }
    .elf-box { max-height: 260px; }
  }
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div class="brand">
      <h1>CODESTAT 3D REPORT</h1>
      <div class="meta">
        <span>__TARGET_PATH__</span>
        <span>•</span>
        <span>__GENERATED_AT__</span>
      </div>
    </div>
    <div class="stats">
      <div class="pill purple"><div class="lbl">Ngôn ngữ</div><div class="val">__LANG_COUNT__</div></div>
      <div class="pill"><div class="lbl">Tổng File</div><div class="val">__TOTAL_FILES__</div></div>
      <div class="pill"><div class="lbl">Tổng Dòng Code</div><div class="val">__TOTAL_CODE__</div></div>
    </div>
  </div>

  <div class="lang-bar">__BAR_SEGMENTS__</div>

  <div class="main-grid">
    <!-- Column 1: 3D Donut -->
    <div class="card">
      <div class="card-head">
        <h2>Tỷ lệ Ngôn ngữ (3D Donut)</h2>
        <span class="hint">Kéo để xoay 3D</span>
      </div>
      <div class="chart-box"><canvas id="pieCanvas"></canvas></div>
      <div class="legend" id="pieLegend"></div>
    </div>

    <!-- Column 2: 3D Columns -->
    <div class="card">
      <div class="card-head">
        <h2>Top Ngôn ngữ (Cột 3D)</h2>
        <div class="toggle-group">
          <button class="toggle-btn active" data-scale="log">Log</button>
          <button class="toggle-btn" data-scale="linear">Tuyến tính</button>
        </div>
      </div>
      <div class="chart-box"><canvas id="barCanvas"></canvas></div>
    </div>

    <!-- Column 3: Details Table -->
    <div class="card">
      <div class="card-head">
        <h2>Chi tiết ngôn ngữ lập trình</h2>
        <span class="hint">Rê chuột để nổi bật</span>
      </div>
      <div class="table-scroll">
        <table id="langTable">
          <thead>
            <tr>
              <th>Ngôn ngữ</th>
              <th class="num">Số File</th>
              <th class="num">Dòng Code</th>
              <th class="num">Tỷ lệ</th>
            </tr>
          </thead>
          <tbody>__TABLE_ROWS__</tbody>
        </table>
      </div>
      __ELF_SECTION__
    </div>
  </div>
</div>

<div id="tooltip"></div>

<script>
(() => {
  const DATA = __DATA_JSON__;
  const TOP8 = DATA.slice(0, 8);
  const TOTAL = DATA.reduce((s, d) => s + d.y, 0);
  const TWO_PI = Math.PI * 2;

  let activeIdx = -1;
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

  const fmtNum = n => Math.round(n).toLocaleString('en-US');
  const fmtShort = n => {
    if (n >= 1e6) return (n / 1e6).toFixed(1) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(n >= 1e4 ? 0 : 1) + 'k';
    return String(Math.round(n));
  };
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

  function drawEmpty(ctx, w, h, msg) {
    ctx.fillStyle = '#8b949e';
    ctx.font = '13px system-ui, sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(msg, w / 2, h / 2);
  }

  // Build Legend
  DATA.slice(0, 8).forEach((d, idx) => {
    const el = document.createElement('span');
    el.className = 'leg-item';
    el.dataset.idx = idx;
    el.innerHTML = `<span class="dot" style="background:${d.color};color:${d.color};margin:0"></span>${d.name} <b>${d.pct.toFixed(1)}%</b>`;
    el.addEventListener('mouseenter', () => setActive(idx));
    el.addEventListener('mouseleave', () => setActive(-1));
    legendEl.appendChild(el);
  });

  function syncActiveDOM() {
    document.querySelectorAll('[data-idx]').forEach(el => {
      const i = Number(el.dataset.idx);
      el.classList.toggle('active', i === activeIdx);
    });
  }

  function setActive(idx) {
    if (activeIdx === idx) return;
    activeIdx = idx;
    syncActiveDOM();
    drawDonut();
    drawBars();
  }

  function showTooltip(e, idx) {
    if (idx < 0 || idx >= DATA.length) {
      tooltip.style.display = 'none';
      return;
    }
    const d = DATA[idx];
    tooltip.innerHTML =
      `<div class="tt-title"><span class="dot" style="background:${d.color};color:${d.color};margin:0"></span>${d.name}</div>` +
      `<div>Tỷ lệ: <span class="tt-pct">${d.pct.toFixed(2)}%</span></div>` +
      `<div>Dòng code: <b>${fmtNum(d.y)}</b></div>` +
      `<div>Số file: <b>${fmtNum(d.files)}</b></div>`;
    tooltip.style.display = 'block';
    const tw = tooltip.offsetWidth;
    const th = tooltip.offsetHeight;
    const x = Math.min(window.innerWidth - tw - 12, e.clientX + 14);
    const y = (e.clientY + th + 18 > window.innerHeight) ? (e.clientY - th - 12) : (e.clientY + 14);
    tooltip.style.left = Math.max(8, x) + 'px';
    tooltip.style.top = Math.max(8, y) + 'px';
  }

  function getSlices() {
    // Đưa nhóm các ngôn ngữ phụ ra mặt trước (quanh góc PI * 0.42) để lộ khối màu 3D ngay khi mở
    const firstRatio = TOTAL ? (DATA[0].y / TOTAL) : 1;
    const nonFirstSpan = (1 - firstRatio) * TWO_PI;
    let cursor = Math.PI * 0.42 + nonFirstSpan / 2 + rotation;
    return DATA.map((d, idx) => {
      const span = TOTAL ? (d.y / TOTAL) * TWO_PI : 0;
      const s = { idx, d, start: cursor, end: cursor + span, span };
      cursor += span;
      return s;
    });
  }

  function drawDonut() {
    const { ctx, w, h } = sizeCanvas(pieCanvas);
    ctx.clearRect(0, 0, w, h);

    if (!DATA.length || !TOTAL) {
      pieGeom = null;
      drawEmpty(ctx, w, h, 'Không có mã nguồn dạng text');
      return;
    }

    const tilt = 0.56;
    const rx = Math.max(46, Math.min(210, (w - 40) / 2, (h - 46) / (2 * tilt + 0.34)));
    const ry = rx * tilt;
    const irx = rx * 0.52;
    const iry = ry * 0.52;
    const depth = Math.max(22, Math.round(rx * 0.28));
    const cx = w / 2;
    const cy = (h - depth) / 2 + 2;

    const slices = getSlices();
    pieGeom = { cx, cy, rx, ry, irx, iry, tilt, depth, slices };

    // Drop shadow
    ctx.save();
    const shGrad = ctx.createRadialGradient(cx, cy + depth + 12, irx * 0.3, cx, cy + depth + 12, rx * 1.16);
    shGrad.addColorStop(0, 'rgba(0,0,0,0.62)');
    shGrad.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = shGrad;
    ctx.beginPath();
    ctx.ellipse(cx, cy + depth + 12, rx * 1.16, ry * 1.12, 0, 0, TWO_PI);
    ctx.fill();
    ctx.restore();

    // Inner back wall (sin < 0: [PI, 2*PI])
    slices.forEach(sl => {
      clipArc(sl.start, sl.end, Math.PI, TWO_PI).forEach(([a1, a2]) => {
        const isAct = sl.idx === activeIdx;
        ctx.fillStyle = shade(sl.d.color, isAct ? -0.22 : -0.48);
        ctx.beginPath();
        ctx.ellipse(cx, cy, irx, iry, 0, a1, a2, false);
        ctx.ellipse(cx, cy + depth, irx, iry, 0, a2, a1, true);
        ctx.closePath();
        ctx.fill();
      });
    });

    // Outer front wall (sin > 0: [0, PI])
    const wallGrad = ctx.createLinearGradient(cx - rx, cy, cx + rx, cy);
    wallGrad.addColorStop(0, 'rgba(255,255,255,0.10)');
    wallGrad.addColorStop(0.35, 'rgba(255,255,255,0.22)');
    wallGrad.addColorStop(0.75, 'rgba(0,0,0,0.12)');
    wallGrad.addColorStop(1, 'rgba(0,0,0,0.34)');

    slices.forEach(sl => {
      clipArc(sl.start, sl.end, 0, Math.PI).forEach(([a1, a2]) => {
        const isAct = sl.idx === activeIdx;
        const rOut = isAct ? rx + 5 : rx;
        const rOutY = rOut * tilt;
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

    // Top ring face
    slices.forEach(sl => {
      const isAct = sl.idx === activeIdx;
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

      if (DATA.length > 1) {
        ctx.strokeStyle = isAct ? '#ffffff' : 'rgba(9,13,22,0.55)';
        ctx.lineWidth = isAct ? 1.8 : 1;
        ctx.stroke();
      }
    });

    // Rim specular highlight
    ctx.beginPath();
    ctx.ellipse(cx, cy, rx - 1, ry - 0.6, 0, Math.PI * 1.05, Math.PI * 1.95);
    ctx.strokeStyle = 'rgba(255,255,255,0.28)';
    ctx.lineWidth = 1.4;
    ctx.stroke();

    // Inner rim shadow ring
    ctx.beginPath();
    ctx.ellipse(cx, cy, irx, iry, 0, 0, TWO_PI);
    ctx.strokeStyle = 'rgba(255,255,255,0.16)';
    ctx.lineWidth = 1;
    ctx.stroke();

    // Center readout
    const focus = (activeIdx >= 0 && activeIdx < DATA.length) ? DATA[activeIdx] : DATA[0];
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillStyle = '#e6edf3';
    ctx.font = `700 ${Math.max(18, Math.round(rx * 0.17))}px system-ui, sans-serif`;
    ctx.fillText(focus.pct.toFixed(1) + '%', cx, cy - 8);
    ctx.fillStyle = focus.color;
    ctx.font = `600 ${Math.max(11, Math.round(rx * 0.085))}px system-ui, sans-serif`;
    ctx.fillText(focus.name, cx, cy + Math.max(12, Math.round(rx * 0.1)));
    ctx.fillStyle = '#8b949e';
    ctx.font = `500 ${Math.max(10, Math.round(rx * 0.068))}px system-ui, sans-serif`;
    ctx.fillText(fmtShort(focus.y) + ' dòng', cx, cy + Math.max(25, Math.round(rx * 0.2)));
  }

  function drawBars() {
    const { ctx, w, h } = sizeCanvas(barCanvas);
    ctx.clearRect(0, 0, w, h);
    barHitBoxes = [];

    if (!TOP8.length || !TOTAL) {
      drawEmpty(ctx, w, h, 'Không có mã nguồn dạng text');
      return;
    }

    const n = TOP8.length;
    const maxVal = Math.max(...TOP8.map(d => d.y), 1);
    const padL = 52;
    const padB = 56;
    const approxSlot = Math.max(30, (w - padL - 28) / n);
    const barW = Math.max(14, Math.min(48, approxSlot * 0.56));
    const dx = Math.round(barW * 0.34);
    const dy = -Math.round(barW * 0.24);
    const padR = Math.max(22, dx + 14);
    const padT = Math.max(40, Math.abs(dy) + 28);
    const plotW = Math.max(60, w - padL - padR);
    const plotH = Math.max(80, h - padT - padB);
    const baseY = padT + plotH;
    const slotW = plotW / n;

    // 3D Floor plate
    ctx.fillStyle = 'rgba(255,255,255,0.03)';
    ctx.beginPath();
    ctx.moveTo(padL, baseY);
    ctx.lineTo(padL + dx, baseY + dy);
    ctx.lineTo(padL + plotW + dx, baseY + dy);
    ctx.lineTo(padL + plotW, baseY);
    ctx.closePath();
    ctx.fill();

    // Horizontal gridlines & Y ticks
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
        tickVal = scaleMode === 'log'
          ? Math.pow(maxVal + 1, t) - 1
          : maxVal * t;
      }
      ctx.fillStyle = '#8b949e';
      ctx.fillText(fmtShort(tickVal), padL - 7, y);
    }

    // Bars
    TOP8.forEach((d, idx) => {
      const isAct = idx === activeIdx;
      const ratio = scaleMode === 'log'
        ? Math.log10(d.y + 1) / Math.log10(maxVal + 1)
        : d.y / maxVal;
      const barH = Math.max(d.y > 0 ? 5 : 0, ratio * plotH);
      const x = padL + idx * slotW + (slotW - barW) / 2 - dx * 0.25;
      const topY = baseY - barH;

      barHitBoxes.push({ idx, x: x - 4, y: topY + dy - 16, w: barW + dx + 8, h: (baseY - topY) - dy + 22 });

      // Floor reflection glow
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

      // Front face
      const fg = ctx.createLinearGradient(x, topY, x, baseY);
      fg.addColorStop(0, shade(d.color, isAct ? 0.30 : 0.14));
      fg.addColorStop(0.55, d.color);
      fg.addColorStop(1, shade(d.color, -0.35));
      ctx.fillStyle = fg;
      ctx.fillRect(x, topY, barW, barH);

      // Specular left edge
      ctx.fillStyle = 'rgba(255,255,255,0.22)';
      ctx.fillRect(x, topY, 2, barH);

      // Right 3D side face
      ctx.fillStyle = shade(d.color, isAct ? -0.18 : -0.40);
      ctx.beginPath();
      ctx.moveTo(x + barW, topY);
      ctx.lineTo(x + barW + dx, topY + dy);
      ctx.lineTo(x + barW + dx, baseY + dy);
      ctx.lineTo(x + barW, baseY);
      ctx.closePath();
      ctx.fill();

      // Top 3D face
      ctx.fillStyle = shade(d.color, isAct ? 0.48 : 0.32);
      ctx.beginPath();
      ctx.moveTo(x, topY);
      ctx.lineTo(x + dx, topY + dy);
      ctx.lineTo(x + barW + dx, topY + dy);
      ctx.lineTo(x + barW, topY);
      ctx.closePath();
      ctx.fill();

      if (isAct) ctx.restore();

      // Value label on top
      ctx.textAlign = 'center';
      ctx.textBaseline = 'bottom';
      ctx.fillStyle = isAct ? '#ffffff' : '#dbe5f0';
      ctx.font = `${isAct ? '700' : '600'} 10.5px system-ui, sans-serif`;
      ctx.fillText(fmtShort(d.y), x + (barW + dx) / 2, topY + dy - 4);

      // X-axis language label (tilted cleanly)
      let shortName = d.name;
      if (shortName.length > 11) shortName = shortName.replace('Bourne Again Shell', 'Bash').replace('Bourne Shell', 'Shell').slice(0, 11);
      ctx.save();
      ctx.translate(x + barW / 2, baseY + 11);
      ctx.rotate(-0.36);
      ctx.textAlign = 'right';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = isAct ? '#00f5d4' : '#c9d1d9';
      ctx.font = `${isAct ? '700' : '500'} 11px system-ui, sans-serif`;
      ctx.fillText(shortName, 4, 4);
      ctx.restore();
    });
  }

  // Pie mouse interactions (drag rotate + hover hit test)
  function hitPie(clientX, clientY) {
    if (!pieGeom) return -1;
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
          if (normAngle(ang - sl.start) <= sl.span + 0.0001) return sl.idx;
        }
      }
      return -1;
    };

    let hit = testRing(cy);
    if (hit === -1 && my >= cy && my <= cy + depth + rx * tilt) {
      hit = testRing(cy + depth * 0.55);
      if (hit !== -1) {
        const dyCheck = (my - (cy + depth * 0.55)) / tilt;
        if (dyCheck < 0) hit = -1;
      }
    }
    return hit;
  }

  pieCanvas.addEventListener('mousedown', e => {
    dragging = true;
    lastX = e.clientX;
  });
  window.addEventListener('mouseup', () => { dragging = false; });
  pieCanvas.addEventListener('mousemove', e => {
    if (dragging) {
      rotation = normAngle(rotation + (e.clientX - lastX) * 0.012);
      lastX = e.clientX;
      drawDonut();
      tooltip.style.display = 'none';
      return;
    }
    const idx = hitPie(e.clientX, e.clientY);
    setActive(idx);
    showTooltip(e, idx);
  });
  pieCanvas.addEventListener('mouseleave', () => {
    setActive(-1);
    tooltip.style.display = 'none';
  });

  // Bar hover interaction
  barCanvas.addEventListener('mousemove', e => {
    const rect = barCanvas.getBoundingClientRect();
    const mx = e.clientX - rect.left;
    const my = e.clientY - rect.top;
    let found = -1;
    for (const hb of barHitBoxes) {
      if (mx >= hb.x && mx <= hb.x + hb.w && my >= hb.y && my <= hb.y + hb.h) {
        found = hb.idx;
        break;
      }
    }
    setActive(found);
    showTooltip(e, found);
  });
  barCanvas.addEventListener('mouseleave', () => {
    setActive(-1);
    tooltip.style.display = 'none';
  });

  // Table & stacked bar hover sync
  document.querySelectorAll('#langTable tbody tr, .lang-bar .seg').forEach(el => {
    el.addEventListener('mouseenter', e => {
      const idx = Number(el.dataset.idx);
      setActive(idx);
      showTooltip(e, idx);
    });
    el.addEventListener('mousemove', e => showTooltip(e, Number(el.dataset.idx)));
    el.addEventListener('mouseleave', () => {
      setActive(-1);
      tooltip.style.display = 'none';
    });
  });

  // Log / Linear toggle
  document.querySelectorAll('.toggle-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      scaleMode = btn.dataset.scale;
      document.querySelectorAll('.toggle-btn').forEach(b => b.classList.toggle('active', b === btn));
      drawBars();
    });
  });

  function renderAll() {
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

html_content = (
    html_template
    .replace("__TITLE__", html.escape(os.path.basename(target_name)))
    .replace("__TARGET_PATH__", html.escape(target_name))
    .replace("__GENERATED_AT__", generated_at)
    .replace("__LANG_COUNT__", f"{len(items):,}")
    .replace("__TOTAL_FILES__", f"{total_files:,}")
    .replace("__TOTAL_CODE__", f"{total_code:,}")
    .replace("__BAR_SEGMENTS__", "".join(bar_segments))
    .replace("__TABLE_ROWS__", "".join(table_rows) or '<tr><td colspan="4">Không có mã nguồn dạng text</td></tr>')
    .replace("__ELF_SECTION__", elf_section)
    .replace("__DATA_JSON__", json.dumps(chart_data, ensure_ascii=False).replace("</", "<\\/"))
)

with open(report_file, "w", encoding="utf-8") as f:
    f.write(html_content)

print(f"\n\033[1;32mĐã xuất báo cáo 3D (offline):\033[0m {report_file}")
PYEOF

# Mở thành cửa sổ đồ họa độc lập phóng tối đa khổ ngang
if [ -f "$REPORT_FILE" ]; then
    if command -v google-chrome >/dev/null 2>&1; then
        google-chrome --app="file://$REPORT_FILE" --start-maximized >/dev/null 2>&1 &
    elif command -v chromium >/dev/null 2>&1; then
        chromium --app="file://$REPORT_FILE" --start-maximized >/dev/null 2>&1 &
    elif command -v brave-browser >/dev/null 2>&1; then
        brave-browser --app="file://$REPORT_FILE" --start-maximized >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$REPORT_FILE" >/dev/null 2>&1 &
    fi
fi

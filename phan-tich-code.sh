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
        if file "$binfile" | grep -q "ELF"; then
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

# Xử lý dữ liệu + in Terminal + xuất báo cáo HTML 3D
TARGET_NAME="$(realpath "$TARGET" 2>/dev/null || echo "$TARGET")" \
REPORT_FILE="$REPORT_FILE" \
CLOC_FILE="$CLOC_FILE" \
ELF_LIST="$ELF_LIST" \
python3 - <<'PYEOF'
import json, os, html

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
    d = json.loads(raw)
    items = [(k, v["nFiles"], v["code"]) for k, v in d.items() if k not in ("header", "SUM")]
    items.sort(key=lambda x: x[2], reverse=True)
    total_code = sum(x[2] for x in items)
    total_files = d.get("SUM", {}).get("nFiles", sum(x[1] for x in items))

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
    "#ff6b35", "#9b5de5", "#00f5d4", "#fee440", "#f15bb5",
    "#00bbf9", "#38b000", "#ff006e", "#8338ec", "#fb5607"
]

chart_data = []
bar_segments = []
table_rows = []
for idx, (lang, files, code) in enumerate(items):
    pct = round((code / total_code * 100), 2) if total_code else 0
    color = palette[idx % len(palette)]
    chart_data.append({"name": lang, "y": code, "pct": pct, "files": files, "color": color})
    if pct >= 0.2:
        bar_segments.append(f'<div style="width:{pct}%;background:{color}" title="{html.escape(lang)}: {pct}%"></div>')
    table_rows.append(f"""
        <tr>
            <td><span class="dot" style="background:{color}"></span>{html.escape(lang)}</td>
            <td class="num">{files:,}</td>
            <td class="num">{code:,}</td>
            <td class="num pct">{pct:.2f}%</td>
        </tr>
    """)

elf_html = ""
if elf_rows:
    rows = "".join(f"<tr><td><code>{html.escape(p)}</code></td><td>{html.escape(h)}</td></tr>" for p, h in elf_rows)
    elf_html = f"""
    <div class="card">
        <h2>Binary / ELF trong gói .deb</h2>
        <table>
            <thead><tr><th>Đường dẫn</th><th>Dấu vết trình biên dịch</th></tr></thead>
            <tbody>{rows}</tbody>
        </table>
    </div>
    """

html_content = f"""<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="UTF-8">
<title>CodeStat 3D - {html.escape(os.path.basename(target_name))}</title>
<script src="https://code.highcharts.com/highcharts.js"></script>
<script src="https://code.highcharts.com/highcharts-3d.js"></script>
<style>
  body {{
    margin: 0; padding: 28px; font-family: 'Segoe UI', system-ui, sans-serif;
    background: radial-gradient(circle at top left, #1a1f36, #0b0e17 65%);
    color: #e6edf3; min-height: 100vh;
  }}
  .wrap {{ max-width: 1200px; margin: 0 auto; }}
  .header {{
    display: flex; justify-content: space-between; align-items: center; flex-wrap: wrap;
    margin-bottom: 22px; padding-bottom: 14px; border-bottom: 1px solid rgba(255,255,255,0.1);
  }}
  .header h1 {{ margin: 0; font-size: 26px; background: linear-gradient(90deg, #00f5d4, #9b5de5, #f15bb5); -webkit-background-clip: text; -webkit-text-fill-color: transparent; }}
  .path {{ color: #8b949e; font-family: monospace; font-size: 13px; margin-top: 6px; }}
  .stats {{ display: flex; gap: 14px; }}
  .pill {{
    background: rgba(255,255,255,0.06); border: 1px solid rgba(255,255,255,0.12);
    padding: 10px 18px; border-radius: 12px; text-align: right;
    box-shadow: 0 8px 24px rgba(0,0,0,0.35);
  }}
  .pill .lbl {{ font-size: 11px; color: #8b949e; text-transform: uppercase; }}
  .pill .val {{ font-size: 20px; font-weight: 700; color: #00f5d4; }}
  .lang-bar {{
    display: flex; height: 14px; border-radius: 999px; overflow: hidden;
    background: #161b22; margin-bottom: 24px; box-shadow: inset 0 2px 6px rgba(0,0,0,0.6);
  }}
  .grid {{ display: grid; grid-template-columns: 1fr 1fr; gap: 22px; margin-bottom: 22px; }}
  @media (max-width: 900px) {{ .grid {{ grid-template-columns: 1fr; }} }}
  .card {{
    background: rgba(22, 27, 34, 0.78); backdrop-filter: blur(12px);
    border: 1px solid rgba(255,255,255,0.1); border-radius: 16px; padding: 20px;
    box-shadow: 0 14px 35px rgba(0,0,0,0.45); margin-bottom: 22px;
  }}
  .card h2 {{ margin: 0 0 14px; font-size: 16px; color: #c9d1d9; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 14px; }}
  th, td {{ padding: 10px 12px; border-bottom: 1px solid rgba(255,255,255,0.07); text-align: left; }}
  th {{ color: #8b949e; font-weight: 600; }}
  td.num, th.num {{ text-align: right; font-variant-numeric: tabular-nums; }}
  td.pct {{ color: #00f5d4; font-weight: 700; }}
  .dot {{ display: inline-block; width: 10px; height: 10px; border-radius: 50%; margin-right: 8px; box-shadow: 0 0 8px currentColor; }}
</style>
</head>
<body>
<div class="wrap">
  <div class="header">
    <div>
      <h1>CODESTAT 3D REPORT</h1>
      <div class="path">{html.escape(target_name)}</div>
    </div>
    <div class="stats">
      <div class="pill"><div class="lbl">Tổng File</div><div class="val">{total_files:,}</div></div>
      <div class="pill"><div class="lbl">Tổng Dòng Code</div><div class="val">{total_code:,}</div></div>
    </div>
  </div>

  <div class="lang-bar">{"".join(bar_segments)}</div>

  <div class="grid">
    <div class="card"><div id="pie3d" style="height:380px"></div></div>
    <div class="card"><div id="bar3d" style="height:380px"></div></div>
  </div>

  <div class="card">
    <h2>Chi tiết ngôn ngữ lập trình</h2>
    <table>
      <thead><tr><th>Ngôn ngữ</th><th class="num">Số File</th><th class="num">Dòng Code</th><th class="num">Tỷ lệ</th></tr></thead>
      <tbody>{"".join(table_rows) or '<tr><td colspan="4">Không có mã nguồn dạng text</td></tr>'}</tbody>
    </table>
  </div>

  {elf_html}
</div>

<script>
const data = {json.dumps(chart_data)};
const top8 = data.slice(0, 8);

Highcharts.chart('pie3d', {{
  chart: {{
    type: 'pie', backgroundColor: 'transparent',
    options3d: {{ enabled: true, alpha: 48, beta: 0 }}
  }},
  title: {{ text: 'Tỷ lệ Ngôn ngữ (3D Donut)', style: {{ color: '#e6edf3', fontSize: '16px' }} }},
  credits: {{ enabled: false }},
  tooltip: {{
    backgroundColor: '#0d1117', borderColor: '#30363d', style: {{ color: '#e6edf3' }},
    pointFormat: '<b>{{point.pct}}%</b> ({{point.y:,.0f}} dòng / {{point.files}} files)'
  }},
  plotOptions: {{
    pie: {{
      innerSize: 90, depth: 45, allowPointSelect: true, cursor: 'pointer',
      dataLabels: {{
        enabled: true, format: '{{point.name}}: {{point.pct}}%',
        style: {{ color: '#e6edf3', textOutline: 'none', fontSize: '12px' }}
      }}
    }}
  }},
  series: [{{ name: 'Code', data: data }}]
}});

Highcharts.chart('bar3d', {{
  chart: {{
    type: 'column', backgroundColor: 'transparent',
    options3d: {{ enabled: true, alpha: 12, beta: 18, depth: 55, viewDistance: 25 }}
  }},
  title: {{ text: 'Top Ngôn ngữ theo Dòng Code (3D)', style: {{ color: '#e6edf3', fontSize: '16px' }} }},
  credits: {{ enabled: false }},
  legend: {{ enabled: false }},
  xAxis: {{
    categories: top8.map(x => x.name),
    labels: {{ style: {{ color: '#c9d1d9' }} }}, gridLineColor: 'rgba(255,255,255,0.06)'
  }},
  yAxis: {{
    title: {{ text: 'Dòng code', style: {{ color: '#8b949e' }} }},
    labels: {{ style: {{ color: '#8b949e' }} }}, gridLineColor: 'rgba(255,255,255,0.08)'
  }},
  tooltip: {{
    backgroundColor: '#0d1117', borderColor: '#30363d', style: {{ color: '#e6edf3' }},
    pointFormat: '<b>{{point.y:,.0f}}</b> dòng ({{point.pct}}%)'
  }},
  plotOptions: {{ column: {{ depth: 30, colorByPoint: true }} }},
  series: [{{ name: 'Dòng code', data: top8 }}]
}});
</script>
</body>
</html>
"""

with open(report_file, "w", encoding="utf-8") as f:
    f.write(html_content)

print(f"\n\033[1;32mĐã xuất báo cáo 3D:\033[0m {report_file}")
PYEOF

# Mở thành cửa sổ giao diện đồ họa riêng (ưu tiên chế độ App không thanh địa chỉ)
if [ -f "$REPORT_FILE" ]; then
    if command -v google-chrome >/dev/null 2>&1; then
        google-chrome --app="file://$REPORT_FILE" >/dev/null 2>&1 &
    elif command -v chromium >/dev/null 2>&1; then
        chromium --app="file://$REPORT_FILE" >/dev/null 2>&1 &
    elif command -v brave-browser >/dev/null 2>&1; then
        brave-browser --app="file://$REPORT_FILE" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$REPORT_FILE" >/dev/null 2>&1 &
    fi
fi

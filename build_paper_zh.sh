#!/usr/bin/env bash
# Build the Chinese RTA paper: Markdown -> styled HTML -> A4 PDF via headless Chrome.
set -euo pipefail

cd "$(dirname "$0")"

MD="rta-real-time-agent-paper-zh.md"
HTML="rta-real-time-agent-paper-zh.html"
PDF="rta-real-time-agent-paper-zh.pdf"
BODY="$(mktemp -t rta-paper-zh-body.XXXXXX.html)"
trap 'rm -f "$BODY"' EXIT

npx --yes marked -i "$MD" -o "$BODY"

python3 - "$BODY" "$HTML" <<'PYHTML'
import pathlib
import sys

body_path = pathlib.Path(sys.argv[1])
out_path = pathlib.Path(sys.argv[2])
css = pathlib.Path("paper-zh.css").read_text(encoding="utf-8")
body = body_path.read_text(encoding="utf-8")

# Keep short tool identifiers on one line in the local-tools table.
import re
body = re.sub(
    r'(<div class="table-caption"><b>表 8\.</b>.*?</div>\s*<table)',
    r'\1 class="tool-table"',
    body,
    count=1,
    flags=re.S,
)

title = "RTA：面向全双工语音、低延时决策路由与可插拔 Harness 执行的实时 Agent 架构"
page = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="author" content="tobegit3hub@gmail.com">
<meta name="description" content="{title}">
<title>{title}</title>
<style>
{css}
</style>
</head>
<body>
<main>
{body}
</main>
</body>
</html>
"""
out_path.write_text(page, encoding="utf-8")
print(f"wrote {out_path} ({len(page):,} bytes)")
PYHTML

CHROME="${CHROME:-}"
if [[ -z "$CHROME" ]]; then
  if [[ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]]; then
    CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  elif command -v google-chrome >/dev/null 2>&1; then
    CHROME="$(command -v google-chrome)"
  elif command -v chromium >/dev/null 2>&1; then
    CHROME="$(command -v chromium)"
  else
    echo "Chrome/Chromium not found; set CHROME=/path/to/chrome" >&2
    exit 1
  fi
fi

"$CHROME" \
  --headless=new \
  --disable-gpu \
  --no-pdf-header-footer \
  --virtual-time-budget=10000 \
  --print-to-pdf="$PDF" \
  "file://$(pwd)/$HTML"

python3 - "$PDF" <<'PYMETA'
import pathlib
import sys

try:
    import pymupdf
except ImportError:
    print("PyMuPDF not installed; skipping PDF metadata author")
    raise SystemExit(0)

path = pathlib.Path(sys.argv[1])
doc = pymupdf.open(path)
meta = doc.metadata or {}
meta.update({
    "title": "RTA：面向全双工语音、低延时决策路由与可插拔 Harness 执行的实时 Agent 架构",
    "author": "tobegit3hub@gmail.com",
    "subject": "RTA（实时 Agent）系统论文中文版",
    "keywords": "实时 Agent, 全双工语音, 决策路由, 编程 Agent, Harness 执行",
    "creator": "RTA paper build (zh)",
    "producer": "Chrome/Skia + PyMuPDF",
})
doc.set_metadata(meta)
tmp = path.with_suffix(".meta.pdf")
doc.save(tmp, garbage=3, deflate=True)
doc.close()
tmp.replace(path)
print("set PDF metadata: author = tobegit3hub@gmail.com")
PYMETA

echo "wrote $PDF"

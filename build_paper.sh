#!/usr/bin/env bash
# Build the RTA paper: Markdown -> styled HTML -> A4 PDF via headless Chrome.
set -euo pipefail

cd "$(dirname "$0")"

MD="rta-real-time-agent-paper.md"
HTML="rta-real-time-agent-paper.html"
PDF="rta-real-time-agent-paper.pdf"
BODY="$(mktemp -t rta-paper-body.XXXXXX.html)"
trap 'rm -f "$BODY"' EXIT

npx --yes marked -i "$MD" -o "$BODY"

python3 - "$BODY" "$HTML" <<'PY'
import html
import pathlib
import sys

body_path = pathlib.Path(sys.argv[1])
out_path = pathlib.Path(sys.argv[2])
css = pathlib.Path("paper.css").read_text(encoding="utf-8")
body = body_path.read_text(encoding="utf-8")

page = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="author" content="tobegit3hub@gmail.com">
<meta name="description" content="RTA: A Real-Time Agent Architecture for Full-Duplex Voice, Low-Latency Decision Routing, and Pluggable Harness Execution">
<title>RTA: A Real-Time Agent Architecture for Full-Duplex Voice, Low-Latency Decision Routing, and Pluggable Harness Execution</title>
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
PY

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
    "title": "RTA: A Real-Time Agent Architecture for Full-Duplex Voice, Low-Latency Decision Routing, and Pluggable Harness Execution",
    "author": "tobegit3hub@gmail.com",
    "subject": "Real-Time Agent (RTA) system paper",
    "keywords": "real-time agent, full-duplex speech, decision routing, coding agents, harness execution",
    "creator": "RTA paper build",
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

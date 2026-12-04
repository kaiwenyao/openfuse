#!/bin/bash
# Grid card alignment acceptance, without Docker.
#
#   Scripts/run-grid-alignment.sh
#
# Serves a WebDAV root whose folder names mix three short titles with two
# long ones that wrap onto a second title line, opens the browser at that
# root and screenshots the grid. The screenshot is the evidence: in the first
# row, every card's thumbnail top edge, first title line and "文件夹" subtitle
# must sit on the same horizontal lines, and the long names must be shown in
# full on two lines. Before the fix the long card was one line taller, and
# LazyVGrid centred it against its neighbours, lifting its thumbnail and
# pushing its subtitle down.
#
# The server log is the functional assertion: the root must have been listed
# once and the browser must not have reported an error.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/grid-alignment"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
ROOT="$OUT/dav-root"

rm -rf "$OUT"
mkdir -p "$ROOT/Attack on Titan (2013)" \
         "$ROOT/Death Note (2006)" \
         "$ROOT/Fargo (2014)" \
         "$ROOT/Fullmetal Alchemist Brotherhood (2009)" \
         "$ROOT/The Lord of the Rings The Fellowship of the Ring (2001)" \
         "$OUT/support"

Scripts/build-app.sh >/dev/null

python3 Scripts/webdav_fixture.py --root "$ROOT" --port "$PORT" >"$OUT/server.log" 2>&1 &
SERVER_PID=$!
# Fail fast if the fixture could not bind.
sleep 0.5
if ! kill -0 "$SERVER_PID" >/dev/null 2>&1; then
  echo "FAIL: WebDAV fixture did not start:"
  cat "$OUT/server.log"
  exit 1
fi
trap 'kill "$SERVER_PID" >/dev/null 2>&1 || true' EXIT

for _ in {1..40}; do
  if curl -sS --max-time 1 -X PROPFIND -H 'Depth: 0' \
      "http://127.0.0.1:$PORT/dav/" >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done

OPENFUSE_SUPPORT_DIR="$OUT/support" \
OPENFUSE_WEBDAV_PASSWORD=test \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test \
  --webdav-browse --webdav-browse-path "" \
  --capture-ui "$OUT/grid.png" --ui-after 4 --quit-after 6 \
  >"$OUT/app.log" 2>&1 || true

if [[ ! -s "$OUT/grid.png" ]]; then
  echo "FAIL: no grid screenshot"
  exit 1
fi
if grep -q "失败\|无法读取\|无法连接" "$OUT/app.log"; then
  echo "FAIL: browser reported an error:"
  grep "失败\|无法读取\|无法连接" "$OUT/app.log" | head -5
  exit 1
fi
if ! grep -q 'PROPFIND /dav/ ' "$OUT/server.log"; then
  echo "FAIL: browser never listed the fixture root:"
  cat "$OUT/server.log"
  exit 1
fi
echo "PASS: grid screenshot at $OUT/grid.png (check the first row by eye)"

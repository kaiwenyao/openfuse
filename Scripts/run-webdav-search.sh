#!/bin/bash
# Recursive WebDAV file-browser search acceptance (macOS), without Docker.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/webdav-search"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
ROOT="$OUT/dav-root"

rm -rf "$OUT"
mkdir -p "$ROOT/Movies/Inception (2010)" "$ROOT/Shows/三体/Season 01" "$ROOT/Shows/三体/Season 02" "$OUT/support-a" "$OUT/support-b"
for file in \
  "$ROOT/Movies/Inception (2010)/Inception.2010.1080p.mkv" \
  "$ROOT/Shows/三体/Season 01/S01E01.mkv" \
  "$ROOT/Shows/三体/Season 02/S01E02.mkv" \
  "$ROOT/Shows/三体/三体纪录片.mp4"; do
  cp Fixtures/mobile/openfuse-mobile.mp4 "$file"
done
printf 'sidecar\n' > "$ROOT/Shows/三体/三体.nfo"

Scripts/build-app.sh >/dev/null
python3 Scripts/webdav_fixture.py --root "$ROOT" --port "$PORT" >"$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" >/dev/null 2>&1 || true' EXIT
sleep 0.8

OPENFUSE_SUPPORT_DIR="$OUT/support-a" OPENFUSE_WEBDAV_PASSWORD=test \
OPENFUSE_BROWSER_SEARCH="三体" \
OPENFUSE_UI_SCRIPT="wait:3;dump:show;shot:$OUT/search-show.png;press:文件夹，三体;wait:2;dump:entered" \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --quit-after 9 >"$OUT/app-a.log" 2>&1 || true

OPENFUSE_SUPPORT_DIR="$OUT/support-b" OPENFUSE_WEBDAV_PASSWORD=test \
OPENFUSE_BROWSER_SEARCH="S01E02" \
OPENFUSE_UI_SCRIPT="wait:3;dump:episode;shot:$OUT/search-episode.png" \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --quit-after 5 >"$OUT/app-b.log" 2>&1 || true

python3 - "$OUT" <<'PY'
import json, os, sys, urllib.parse
out = sys.argv[1]
def load(name):
    path = f"{out}/{name}/Acceptance/ui-script.jsonl"
    return [json.loads(line) for line in open(path)]

steps_a = load("support-a")
steps_b = load("support-b")
dumps_a = {s["step"][5:]: s for s in steps_a if s["step"].startswith("dump:")}
dumps_b = {s["step"][5:]: s for s in steps_b if s["step"].startswith("dump:")}
errors = []

def labels(dump):
    return [b["label"] for b in dump["buttons"]]

show = labels(dumps_a["show"])
if "文件夹，三体" not in show or not any("三体纪录片.mp4" in x for x in show):
    errors.append(f"folder/video search results missing: {show}")
if any("S01E01.mkv" in x for x in show):
    errors.append(f"show query flooded results with unnamed episodes: {show}")
if dumps_a["entered"]["title"] != "三体":
    errors.append(f"pressing result folder did not open it: {dumps_a['entered']['title']}")
episode = labels(dumps_b["episode"])
if not any("S01E02.mkv" in x for x in episode) or any("S01E01.mkv" in x for x in episode):
    errors.append(f"recursive episode search wrong: {episode}")
log = urllib.parse.unquote(open(f"{out}/server.log").read())
if "/dav/Shows/三体/Season 02/" not in log:
    errors.append("search never listed nested Season 02")
for image in ("search-show.png", "search-episode.png"):
    if not os.path.exists(f"{out}/{image}"):
        errors.append(f"missing {image}")
if errors:
    print("FAIL: " + "\n - ".join(errors))
    sys.exit(1)
print("PASS: macOS recursive search finds show folders and nested episodes, and opens a result folder")
PY

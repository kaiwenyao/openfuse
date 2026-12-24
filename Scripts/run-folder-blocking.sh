#!/bin/bash
# Opening a remote folder blocks the page until its listing is there.
#
#   Scripts/run-folder-blocking.sh
#
# Runs the real WebDAV browser against Scripts/webdav_fixture.py with a slow, a
# hanging and a failing directory. OPENFUSE_UI_SCRIPT drives the app through its
# own accessibility tree, so the mouse and the keyboard focus are not touched.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/folder-blocking"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
rm -rf "$OUT"
mkdir -p "$OUT/dav/Broken/Inside" "$OUT/dav/Hang" "$OUT/dav/Shows" "$OUT/dav/Slow/Inner"
Scripts/build-app.sh >/dev/null

SERVER_PID=""
trap 'kill "$SERVER_PID" >/dev/null 2>&1 || true' EXIT
serve() { # log; a new server per run, so the failing directory fails again
  [[ -z "$SERVER_PID" ]] || { kill "$SERVER_PID"; wait "$SERVER_PID" 2>/dev/null || true; }
  python3 Scripts/webdav_fixture.py --root "$OUT/dav" --port "$PORT" \
    --slow-dir Slow=2 --slow-dir Hang=60 --fail-dir Broken=1 >"$OUT/$1" 2>&1 &
  SERVER_PID=$!
  sleep 1
}

run() { # layout script quit-after
  OPENFUSE_SUPPORT_DIR="$OUT/$1" OPENFUSE_CREDENTIAL_MODE=session OPENFUSE_WEBDAV_PASSWORD=test \
  OPENFUSE_UI_SCRIPT="$2" "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
    --webdav-user admin --webdav-pass test --webdav-browse -openfuse.browser.layout "$1" \
    --quit-after "$3" >"$OUT/$1.log" 2>&1 || true
}
STEPS="wait:3;double:Slow;wait:0.01;press:Shows;wait:0.5;dump:busy;shot:$OUT/SHOT.png;wait:2.2;dump:slow"
STEPS+=";press:返回上一级;wait:0.7;press:Hang;wait:0.3;press:取消打开;wait:0.3;dump:cancelled"
STEPS+=";press:Slow;wait:0.2;press:取消打开;wait:0.1;press:Shows;wait:2.6;dump:late"
STEPS+=";press:返回上一级;wait:0.7;press:Broken;wait:0.7;dump:failed;press:重试;wait:0.7;dump:retried"
STEPS+=";press:返回上一级;wait:0.7;press:Hang;wait:0.3;sidebar:1;wait:0.7;dump:home;sidebar:5;wait:0.9;dump:again"
serve server.log
run grid "${STEPS/SHOT/grid}" 23
serve server-list.log
run list "${STEPS/SHOT/list}" 23

python3 - "$OUT" <<'PY'
import json, sys
out = sys.argv[1]
errors = []
FOLDERS = ["Broken", "Hang", "Shows", "Slow"]

def check(layout, ok, text):
    print(("ok   " if ok else "FAIL ") + f"[{layout}] {text}")
    if not ok:
        errors.append(text)

for layout, log in (("grid", "server.log"), ("list", "server-list.log")):
    steps = [json.loads(line) for line in open(f"{out}/{layout}/Acceptance/ui-script.jsonl")]
    dumps = {s["step"][5:]: s for s in steps if s["step"].startswith("dump:")}

    def folders(name):
        return {b["label"].split("，")[1]: b for b in dumps[name]["buttons"] if b["label"].startswith("文件夹，")}

    def labels(name):
        return [b["label"].strip() for b in dumps[name]["buttons"] if b["enabled"]]

    busy = folders("busy")
    check(layout, sorted(busy) == FOLDERS and not any(b["enabled"] for b in busy.values()), "every folder is disabled while one opens")
    check(layout, [n for n, b in busy.items() if b["value"] == "正在打开"] == ["Slow"], "only the clicked folder reports progress")
    check(layout, dumps["busy"]["title"] == "Fixture" and "取消打开" in labels("busy"), "the page stays and Back is a cancel button")
    gap = next(s for s in steps if s["step"] == "press:Shows")
    check(layout, not gap["performed"], "a click right after a double click is refused")
    check(layout, dumps["slow"]["title"] == "Slow" and list(folders("slow")) == ["Inner"], "the slow folder opened")
    check(layout, sorted(n for n, b in folders("cancelled").items() if b["enabled"]) == FOLDERS, "cancelling a hanging folder unblocks the page")
    check(layout, dumps["late"]["title"] == "Shows" and not folders("late"), "the late answer of a cancelled folder is ignored")
    check(layout, dumps["failed"]["title"] == "Broken" and {"重试", "返回上一级"} <= set(labels("failed")), "a failure offers retry and back")
    check(layout, list(folders("retried")) == ["Inside"], "retry opens the folder")
    check(layout, not folders("home") and dumps["home"]["title"] != "Fixture", "the sidebar leaves a hanging folder")
    check(layout, sorted(n for n, b in folders("again").items() if b["enabled"]) == FOLDERS, "the source opens unblocked afterwards")
    # Requests are logged when answered: opened once, then once cancelled.
    count = open(f"{out}/{log}").read().count("/dav/Slow/ ")
    check(layout, count <= 2, f"a double click lists the folder once ({count} answers for 2 opens)")
sys.exit(1 if errors else 0)
PY
echo "captures: $OUT"

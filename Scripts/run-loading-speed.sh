#!/bin/bash
# Loading speed acceptance: the speed in the loading HUD must match the rate a
# throttled WebDAV fixture is configured with, before the file is open and
# after a seek, and a local file must show none.
#
#   Scripts/run-loading-speed.sh        (SKIP_BUILD=1 reuses build/OpenFuse.app)
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/loading-speed"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"
RATE=300000

[[ -f "$FIXTURE" ]] || Scripts/make_fixtures.sh
[[ "${SKIP_BUILD:-0}" == "1" ]] || Scripts/build-app.sh >/dev/null
rm -rf "$OUT"
mkdir -p "$OUT/root/Shows"
cp "$FIXTURE" "$OUT/root/Shows/slow.mkv"
# Constant bitrate above RATE, moov first: opens at once, then seeks and buffers.
ffmpeg -v error -y -i "$FIXTURE" -map 0:v:0 -map 0:a:0 \
  -c:v libx264 -preset ultrafast -b:v 4M -minrate 4M -maxrate 4M -bufsize 4M -x264-params nal-hrd=cbr \
  -c:a aac -b:a 128k -movflags +faststart "$OUT/root/Shows/fast.mp4"

PIDS=()
trap 'kill "${PIDS[@]}" 2>/dev/null || true' EXIT
# serve <first byte delay>: starts a throttled server and sets PORT
serve() {
  PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
  python3 Scripts/webdav_fixture.py --root "$OUT/root" --port "$PORT" --rate-bytes "$RATE" --first-byte-delay "$1" \
    >"$OUT/server-$PORT.log" 2>&1 &
  PIDS+=($!)
  sleep 1
  DAV=(--webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Speed --webdav-user admin --webdav-session-only)
}

# run <name> <seconds until the report> <app arguments…>
run() {
  local name="$1" after="$2"; shift 2
  OPENFUSE_SUPPORT_DIR="$OUT/support-$name" OPENFUSE_WEBDAV_PASSWORD=test "$APP" "$@" \
    --report "$OUT/$name.json" --capture-window "$OUT/$name.png" \
    --ui-after "$((after + 1))" --capture-after "$after" --quit-after "$((after + 2))" >"$OUT/$name.log" 2>&1 || true
}
serve 6
run connecting 3 "${DAV[@]}" --webdav-path Shows/slow.mkv
serve 0
run opening 8 "${DAV[@]}" --webdav-path Shows/slow.mkv
run seeking 10 "${DAV[@]}" --webdav-path Shows/fast.mp4 --seek 40
# Preview captures start right before the seek and must neither hide nor inflate it.
OPENFUSE_THUMB_BENCHMARK=1 run previews 10 "${DAV[@]}" --webdav-path Shows/fast.mp4 --seek 40
run local 3 --open "$FIXTURE"

python3 - "$OUT" "$RATE" <<'PY'
import json, sys
out, rate = sys.argv[1], float(sys.argv[2])
errors = []
def check(name, stage, speed):
    try:
        report = json.load(open(f"{out}/{name}.json"))
    except OSError as error:
        errors.append(f"{name}: {error}")
        return
    got = report.get("loadingBytesPerSecond")
    print(f"{name}: stage={report.get('loadingStage')!r} speed={got} text={report.get('loadingText')!r}")
    if report.get("loadingStage") != stage:
        errors.append(f"{name}: expected stage {stage!r}")
    if speed is None and got is not None:
        errors.append(f"{name}: shows a speed without a measurement")
    if speed is not None and (got is None or abs(got - speed) > speed * 0.2):
        errors.append(f"{name}: speed {got} is not within 20% of {speed}")
check("connecting", "opening", None)
check("opening", "opening", rate)
check("seeking", "seeking", rate)
check("previews", "seeking", rate)
check("local", "", None)
print("FAIL: " + "; ".join(errors) if errors else "PASS: displayed speed matches the throttled server")
sys.exit(bool(errors))
PY

#!/bin/bash
# Dropped stream acceptance: killing the server mid-video must show 连接中断,
# keep the resume position and stay on the item; a retry continues from there;
# a real end still marks the item watched and plays the next one.
#
#   Scripts/run-stream-drop.sh        (SKIP_BUILD=1 reuses build/OpenFuse.app)
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${APP:-build/OpenFuse.app}/Contents/MacOS/OpenFuse"
OUT="$PWD/build/stream-drop"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"

[[ -f "$FIXTURE" ]] || Scripts/make_fixtures.sh
[[ "${SKIP_BUILD:-0}" == "1" ]] || Scripts/build-app.sh >/dev/null
rm -rf "$OUT"
mkdir -p "$OUT/root/Shows"
# Constant bitrate, so the throttled server stays only a little ahead.
ffmpeg -v error -y -i "$FIXTURE" -t 40 -map 0:v:0 -map 0:a:0 \
  -c:v libx264 -preset ultrafast -b:v 4M -minrate 4M -maxrate 4M -bufsize 4M -x264-params nal-hrd=cbr \
  -c:a aac "$OUT/root/Shows/E01.mkv"
ffmpeg -v error -y -i "$OUT/root/Shows/E01.mkv" -c copy "$OUT/root/Shows/E02.mkv"

# run <name> <rate> <kill server after, 0 = never> <restart after, 0 = never> <report after> <app arguments…>
run() (
  name="$1" rate="$2" kill_after="$3" restart_after="$4" after="$5"; shift 5
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
  serve() { exec python3 Scripts/webdav_fixture.py --root "$OUT/root" --port "$port" --rate-bytes "$1" >>"$OUT/server-$name.log" 2>&1; }
  serve "$rate" & pids=($!)
  trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
  sleep 1
  OPENFUSE_SUPPORT_DIR="$OUT/support-$name" OPENFUSE_WEBDAV_PASSWORD=test "$APP" \
    --webdav-url "http://127.0.0.1:$port/dav/" --webdav-name Drop --webdav-user admin --webdav-session-only \
    --webdav-path Shows/E01.mkv --report "$OUT/$name.json" --capture-window "$OUT/$name.png" \
    --ui-after "$after" --capture-after "$after" --quit-after "$((after + 2))" "$@" >"$OUT/$name.log" 2>&1 &
  app=$!
  if [[ "$kill_after" != 0 ]]; then
    sleep "$kill_after"; kill -9 "${pids[0]}"
    if [[ "$restart_after" != 0 ]]; then sleep "$restart_after"; serve 0 & pids+=($!); fi
  fi
  wait "$app" || true
)
run drop 700000 7 0 15 &
run retry 700000 7 5 20 --retry-stream-after 14 &
run retry-offline 700000 7 0 18 --retry-stream-after 13 &
run end 0 0 0 14 --seek 33 &
wait

python3 - "$OUT" <<'PY'
import json, sys
out, errors = sys.argv[1], []
def check(name, title, stage, watched, low=0):
    try:
        report = json.load(open(f"{out}/{name}.json"))
        records = json.load(open(f"{out}/support-{name}/playback.json"))["records"]
        first = next(value for key, value in records.items() if key.endswith("/E01.mkv"))
    except (OSError, StopIteration) as error:
        errors.append(f"{name}: {error!r}")
        return
    print(f"{name}: playing={report.get('title')} stage={report.get('loadingStage')!r} "
          f"E01 watched={first['isFinished']} position={first['position']:.1f}")
    if (report.get("title"), report.get("loadingStage"), first["isFinished"]) != (title, stage, watched) \
            or first["position"] < low:
        errors.append(f"{name}: expected {title}, stage {stage!r}, watched {watched}, position >= {low}")
check("drop", "E01", "stalled", False, 3)
check("retry", "E01", "", False, 7)
check("retry-offline", "E01", "stalled", False, 3)
check("end", "E02", "", True)
print("FAIL: " + "; ".join(errors) if errors else "PASS: only a real end finishes an episode")
sys.exit(bool(errors))
PY

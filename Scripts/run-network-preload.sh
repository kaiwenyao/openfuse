#!/bin/bash
# Verifies network playback pre-caches more than the old 20 seconds and honours
# the cache preference setting. Generates its own short MP4; no Docker.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/network-preload"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')

rm -rf "$OUT"
mkdir -p "$OUT/root/Movies" "$OUT/support"
ffmpeg -v error -y -f lavfi -i "testsrc2=size=1280x720:rate=24" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 90 -c:v libx264 -preset veryfast -b:v 1800k -c:a aac -b:a 128k \
  -movflags +faststart "$OUT/root/Movies/long.mp4"

Scripts/build-app.sh >/dev/null
python3 Scripts/webdav_fixture.py --root "$OUT/root" --port "$PORT" --rate-bytes 900000 >"$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" >/dev/null 2>&1 || true' EXIT
sleep 0.8

OPENFUSE_SUPPORT_DIR="$OUT/support" OPENFUSE_WEBDAV_PASSWORD=test OPENFUSE_FORCE_CONTROLS=1 \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name CacheFixture \
  --webdav-user admin --webdav-pass test --webdav-path "Movies/long.mp4" \
  -openfuse.playbackCachePreference 120 \
  --report "$OUT/report.json" --capture-after 14 --quit-after 16 >"$OUT/app.log" 2>&1 || true

python3 - "$OUT/report.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
position = float(report.get("position", 0))
buffered_end = float(report.get("bufferedEnd", 0))
ahead = buffered_end - position
secs = float(report.get("cacheSecsOption", 0) or 0)
print(f"position={position:.1f}s bufferedEnd={buffered_end:.1f}s forwardCache={ahead:.1f}s cache-secs={secs:.0f}")
if secs != 120:
    raise SystemExit(f"FAIL: expected cache-secs=120, got {secs!r}")
if position < 5 or ahead < 26:
    raise SystemExit(f"FAIL: forward cache did not exceed old 20s cap (position={position}, ahead={ahead})")
print("PASS: network playback caches well beyond 20s and honours manual preference")
PY

#!/bin/bash
# Simulator UI test for #13: long-press 2x playback on AVPlayer (MP4) and MPV (MKV),
# in portrait and landscape, restoring 1x and custom 1.25x speeds on release.
set -euo pipefail
cd "$(dirname "$0")/.."

SIM="${OPENFUSE_IOS_SIM:-F32B15DB-C498-4318-B9B6-48B6A299CE14}"
OUT="$PWD/build/long-press-speed"
WWW="$OUT/www"
DERIVED="$OUT/derived"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
FIXTURE_URL_FILE="/tmp/openfuse-long-press-fixture-url"

rm -rf "$OUT"
mkdir -p "$WWW"
FFMPEG=$(command -v ffmpeg || echo /opt/homebrew/bin/ffmpeg)
"$FFMPEG" -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=size=640x360:rate=24" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 180 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac \
  -movflags +faststart "$WWW/long-press.mp4"
"$FFMPEG" -hide_banner -loglevel error -y -i "$WWW/long-press.mp4" -c copy "$WWW/long-press.mkv"

xcodegen generate --spec project.yml >/dev/null
python3 Scripts/webdav_fixture.py --root "$WWW" --port "$PORT" >"$OUT/server.log" 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" 2>/dev/null || true; rm -f "$FIXTURE_URL_FILE"' EXIT
sleep 1
echo "http://127.0.0.1:$PORT/dav" >"$FIXTURE_URL_FILE"

xcodebuild \
  -project OpenFuseMobile.xcodeproj \
  -scheme OpenFuseMobile \
  -destination "platform=iOS Simulator,id=$SIM" \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:OpenFuseMobileUITests/MobilePlayerUITests/testLongPressSpeedBoostsAVPlayerAndMPVAndRestoresOnRelease \
  -only-testing:OpenFuseMobileUITests/MobilePlayerUITests/testLongPressThumbDriftAndChromeAreaRegression \
  test

echo "PASS: iOS long-press 2x boost and release restore on AVPlayer and MPV"

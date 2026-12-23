#!/bin/bash
# Acceptance for postponing / advancing EMBEDDED subtitles.
#
# mpv only knows the embedded lines it demuxed since the last seek, so
# postponing them after a seek or resume used to show nothing until playback
# caught up. The clip has one two-second line every four seconds ("cue@N"
# starts at N), so the line due at any position is known.
#
#   Scripts/run-subtitle-offset.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$PWD/build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/subtitle-offset"
rm -rf "$OUT"; mkdir -p "$OUT"
Scripts/build-app.sh >/dev/null

python3 - "$OUT/cues.srt" <<'PY'
import sys
stamp = lambda s: "%02d:%02d:%02d,000" % (s // 3600, s // 60 % 60, s % 60)
with open(sys.argv[1], "w") as out:
    for i in range(150):
        out.write(f"{i + 1}\n{stamp(i * 4)} --> {stamp(i * 4 + 2)}\ncue@{i * 4}\n\n")
PY
# High bitrate on purpose: with a small file everything is cached and the
# missing lines never show up.
ffmpeg -v error -y -f lavfi -i testsrc2=s=1280x720:r=24:d=600 -i "$OUT/cues.srt" \
  -map 0 -map 1 -c:v libx264 -preset ultrafast -b:v 20M -minrate 20M -maxrate 20M \
  -bufsize 20M -g 48 -c:s srt -metadata:s:s:0 language=eng "$OUT/clip.mkv"

run() { # name, delay, extra arguments
  local name="$1" delay="$2"; shift 2
  OPENFUSE_SUPPORT_DIR="$OUT/support-$name" "$APP" --open "$OUT/clip.mkv" --seek 300 \
    --sub-delay "$delay" --capture "$OUT/$name.png" --report "$OUT/$name.json" \
    --quit-after 9 "$@" >"$OUT/$name.log" 2>&1
}
run playing-late 8 --capture-after 6.6
run paused-late 7.5 --freeze-at 300.3 --capture-after 6
run paused-early -4 --freeze-at 300.3 --capture-after 6

python3 - "$OUT" <<'PY'
import json, os, sys
failed = False
for name in ("playing-late", "paused-late", "paused-early"):
    r = json.load(open(os.path.join(sys.argv[1], name + ".json")))
    source = r["mpvTimePos"] - r["subDelay"]
    phase = source % 4
    expected = f"cue@{int(source // 4) * 4}" if phase < 2 else ""
    near_edge = min(phase, abs(phase - 2), 4 - phase) < 0.1
    ok = near_edge or r["subText"] == expected
    failed |= not ok
    print("PASS" if ok else "FAIL", name, f"t={r['mpvTimePos']:.3f} delay={r['subDelay']}",
          f"shown={r['subText']!r} expected={expected!r}", "(near an edge, not judged)" if near_edge else "")
sys.exit(failed)
PY
rm -f "$OUT/clip.mkv"

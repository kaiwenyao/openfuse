#!/bin/bash
# Left button on the picture:
#   - a click never changes playback; right click still toggles it,
#   - press-and-move on the picture or the letterbox moves the window,
#     playing or paused, and the panel stays up while the button is held,
#   - scrubber, volume, panel grabber and episode list keep their own drags,
#   - nothing moves in native fullscreen.
#
# Uses real CGEvents: the pointer is taken over for about two minutes. The app
# runs from a copy with its own bundle ID, so no user preference is touched, and
# only processes started here are stopped.
#
#   Scripts/run-window-drag.sh            build, then run
#   SKIP_BUILD=1 Scripts/run-window-drag.sh
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="OFDragTest"
OUT="$PWD/build/window-drag"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"
[[ "${SKIP_BUILD:-0}" == "1" ]] || Scripts/build-app.sh >/dev/null
rm -rf "$OUT"; mkdir -p "$OUT/media"
cp "$FIXTURE" "$OUT/media/第01集.mkv"
cp "$FIXTURE" "$OUT/media/第02集.mkv"
cp -R build/OpenFuse.app "$OUT/$NAME.app"
PLIST="$OUT/$NAME.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.openfuse.app.dragtest" "$PLIST"
for key in CFBundleName CFBundleDisplayName; do
  /usr/libexec/PlistBuddy -c "Set :$key $NAME" "$PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$key string $NAME" "$PLIST"
done
codesign --force --sign - --timestamp=none "$OUT/$NAME.app" >/dev/null 2>&1
APP="$OUT/$NAME.app/Contents/MacOS/OpenFuse"
for tool in click_event drag_event window_capture window_focus; do
  swiftc -O "Tools/$tool.swift" -o "$OUT/$tool" 2>/dev/null
done

# Without the Accessibility grant posted events are dropped silently and every
# "does not move" check below would pass for the wrong reason.
read -r px py <<<"$("$OUT/click_event" location)"
"$OUT/click_event" move $((px > 40 ? px - 20 : px + 20)) "$py"; sleep 0.2
if [[ "$("$OUT/click_event" location)" == "$px $py" ]]; then
  echo "SKIP: this terminal may not post input events (System Settings > Privacy & Security > Accessibility)"
  exit 3
fi

# The panel is laid out below the 32 pt title bar.
TOP=32
FAIL=0
pid=""
trap '[[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; defaults delete com.openfuse.app.dragtest >/dev/null 2>&1 || true' EXIT
check() {
  if [[ "$1" == "$2" ]]; then echo "ok   $3: $1"; else echo "FAIL $3: expected $2, got $1"; FAIL=1; fi
}
field() { python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]))" "$dir/report.json" "$1"; }
# x y w h of the player window (the largest one of the test app), top-left origin.
frame() {
  "$OUT/window_capture" list "$NAME" | python3 -c "
import sys
best = max((list(map(int, l.rstrip().split('\t')[-1].split(','))) for l in sys.stdin), key=lambda r: r[2]*r[3], default=[0,0,0,0])
print(*best)"
}
start() { # case, extra app arguments
  dir="$OUT/$1"; mkdir -p "$dir"; shift
  OPENFUSE_SUPPORT_DIR="$dir/support" OPENFUSE_DEBUG_TIMELINE=1 "$APP" --open "$OUT/media/第01集.mkv" \
    --report "$dir/report.json" --capture-after "${AFTER:-7}" --quit-after "$((${AFTER:-7} + 1))" "$@" >"$dir/app.log" 2>&1 &
  pid=$!
  sleep "${SETTLE:-2.5}"
  "$OUT/window_focus" activate "$pid" || true
  sleep 0.6
  local front; front=$("$OUT/window_focus" frontmost)
  if [[ "$front" != "$pid" ]]; then echo "FAIL test app is not frontmost (pid $front is)"; exit 1; fi
  read -r X Y W H <<<"$(frame)"
  if (( W == 0 )); then echo "FAIL no window on screen"; exit 1; fi
}
finish() { wait "$pid" || true; pid=""; }
moved() { read -r nx ny nw nh <<<"$(frame)"; echo "$((nx - X)),$((ny - Y))"; }
# The window follows the pointer; allow for the pointer sampling at both ends.
near() { python3 -c "
import sys
a, b = (list(map(int, s.split(','))) for s in sys.argv[1:3])
print('moved' if all(abs(p - q) <= 6 for p, q in zip(a, b)) else 'off by %s vs %s' % (a, b))" "$1" "$2"; }

start left-click
"$OUT/click_event" left $((X + W / 2)) $((Y + H * 60 / 100)); sleep 0.4
"$OUT/click_event" left $((X + W / 2)) $((Y + H * 60 / 100)); sleep 0.3
"$OUT/click_event" left $((X + W / 2)) $((Y + H * 60 / 100)); sleep 0.3
check "$(moved)" "0,0" "click does not move the window"
finish
check "$(field paused)" "False" "left clicks do not pause"

# Leaves room for the 1.5 s idle hide after a 2.5 s drag.
AFTER=11
start drag-picture
"$OUT/drag_event" $((X + W / 2)) $((Y + H * 60 / 100)) $((X + W / 2 - 70)) $((Y + H * 60 / 100 + 50)) 125 20
sleep 0.3
check "$(near "$(moved)" "-70,50")" "moved" "dragging the picture moves the window"
finish
check "$(field paused)" "False" "dragging does not pause"
check "$(field showControls)" "False" "panel hides again after the drag"
python3 - "$dir/app.log" <<'PY' && echo "ok   panel stays up while the button is held" || { echo "FAIL panel during the drag"; FAIL=1; }
import re, sys
ev = [(int(m[1]) / 1e9, m[2]) for m in re.finditer(r'\[timeline\] (\d+) controls (shown|hidden)', open(sys.argv[1], errors='replace').read())]
print('     timeline:', ', '.join('%s@%.2f' % (k, t - ev[0][0]) for t, k in ev))
# Opening flash hides once, the 2.5 s drag must add exactly one hide after it.
sys.exit(0 if sum(k == 'hidden' for _, k in ev) == 2 else 1)
PY

AFTER=7
start drag-letterbox
"$OUT/drag_event" $((X + W / 2)) $((Y + H - 14)) $((X + W / 2 + 60)) $((Y + H - 54)) 30 16
sleep 0.3
check "$(near "$(moved)" "60,-40")" "moved" "dragging the bottom edge area moves the window"
finish
check "$(field paused)" "False" "letterbox drag does not pause"

start right-click-then-drag
"$OUT/click_event" right $((X + W / 2)) $((Y + H * 60 / 100)); sleep 0.4
"$OUT/drag_event" $((X + W / 2)) $((Y + H * 60 / 100)) $((X + W / 2 + 50)) $((Y + H * 60 / 100 + 40)) 30 16
sleep 0.3
check "$(near "$(moved)" "50,40")" "moved" "paused window can be dragged"
finish
check "$(field paused)" "True" "right click pauses and dragging does not resume"

export OPENFUSE_FORCE_CONTROLS=1
start scrubber
"$OUT/drag_event" $((X + W / 2 - 60)) $((Y + TOP + 138)) $((X + W / 2 + 120)) $((Y + TOP + 138)) 30 16; sleep 0.3
check "$(moved)" "0,0" "scrubbing does not move the window"
finish
check "$(python3 -c "print($(field position) > 20)")" "True" "scrubber drag seeks"

start volume
"$OUT/drag_event" $((X + W / 2 - 200)) $((Y + TOP + 96)) $((X + W / 2 - 235)) $((Y + TOP + 96)) 20 16; sleep 0.3
check "$(moved)" "0,0" "volume drag does not move the window"
finish
check "$(python3 -c "print($(field volume) < 100)")" "True" "volume drag changes the volume"

start grabber
"$OUT/drag_event" $((X + W / 2)) $((Y + TOP + 69)) $((X + W / 2 + 80)) $((Y + TOP + 189)) 30 16; sleep 0.3
check "$(moved)" "0,0" "panel drag does not move the window"
finish
echo "     panel origin: $(field panelOrigin)"
check "$(python3 -c "import re; print(float(re.findall(r'[-\d.]+', '$(field panelOrigin)')[1]) > 150)")" "True" "grabber moves the panel"

start panel-gap
"$OUT/drag_event" $((X + W / 2 - 274)) $((Y + TOP + 118)) $((X + W / 2 - 224)) $((Y + TOP + 218)) 30 16; sleep 0.3
check "$(moved)" "0,0" "blank panel area does not move the window"
finish

# The list button is the third icon from the panel's right edge.
AFTER=9
start list-panel
"$OUT/click_event" left $((X + W / 2 + 280 - 14 - 32 - 34 - 17)) $((Y + TOP + 96)); sleep 0.8
"$OUT/drag_event" $((X + W - 200)) $((Y + H - 60)) $((X + W - 260)) $((Y + H - 100)) 30 16; sleep 0.3
check "$(moved)" "0,0" "dragging in the episode list does not move the window"
"$OUT/drag_event" $((X + 200)) $((Y + H * 60 / 100)) $((X + 250)) $((Y + H * 60 / 100 + 30)) 30 16; sleep 0.3
check "$(near "$(moved)" "50,30")" "moved" "dimmed picture beside the list moves the window"
finish
check "$(field folderShowList)" "True" "list survives both drags"
check "$(field paused)" "False" "list drags do not pause"

start list-dismiss
"$OUT/click_event" left $((X + W / 2 + 280 - 14 - 32 - 34 - 17)) $((Y + TOP + 96)); sleep 0.8
"$OUT/click_event" left $((X + 200)) $((Y + H * 60 / 100)); sleep 0.3
finish
check "$(field folderShowList)" "False" "click on the dimmed picture closes the list"
check "$(field paused)" "False" "closing the list does not pause"

AFTER=11 SETTLE=6
start fullscreen --fullscreen
"$OUT/drag_event" $((X + W / 2)) $((Y + H * 60 / 100)) $((X + W / 2 + 90)) $((Y + H * 60 / 100 + 60)) 30 16; sleep 0.3
check "$(moved)" "0,0" "fullscreen does not move"
finish
check "$(field isFullScreen)" "True" "still fullscreen"
check "$(field paused)" "False" "fullscreen drag does not pause"

if [[ "$FAIL" != "0" ]]; then echo "FAIL: window drag"; exit 1; fi
echo "PASS: left button drags the window and never toggles playback"

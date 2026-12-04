#!/bin/bash
# 0.9.13 acceptance for the floating panel (Infuse-style):
#   - a video opens with a ~1 s flash and the panel hides on its own,
#   - moving the real pointer into the picture brings it back at once and it
#     hides again ~1.5 s after the pointer rests,
#   - moving inside the window never flickers it off,
#   - moving the pointer out of the picture hides it immediately,
#   - pausing no longer pins it (it hides ~1.5 s later too),
#   - hovering the panel still keeps it up (chromeHolds=["panel-hover"]).
#
# Timing comes from the app's own timeline (`OPENFUSE_DEBUG_TIMELINE=1` writes
# `[timeline] <uptime-ns> controls shown|hidden` to stderr); `time.monotonic_ns()`
# in Python reads the same mach_absolute_time clock, so shell-side timestamps
# can be compared with it. Pointer moves / right-clicks are real CGEvents.
#
#   Scripts/run-chrome-auto-hide.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$PWD/build/OpenFuse.app/Contents/MacOS/OpenFuse"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"
OUT="$PWD/build/chrome-auto-hide"
rm -rf "$OUT"
mkdir -p "$OUT"

if [[ ! -f "$FIXTURE" ]]; then
  Scripts/make_fixtures.sh
fi
Scripts/build-app.sh >/dev/null
swift test >/dev/null
swiftc -O Tools/click_event.swift -o "$OUT/click"

FAIL=0
check() {
  if [[ "$1" != "$2" ]]; then
    echo "FAIL $3: expected $2, got $1"
    FAIL=1
  else
    echo "ok   $3: $1"
  fi
}
report_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2]))" "$@"
}
activate_app() {
  osascript -e 'tell application "System Events" to tell process "OpenFuse" to set frontmost to true' >/dev/null 2>&1 || true
}
geometry() {
  local raw
  raw=$(osascript -e 'tell application "System Events" to tell process "OpenFuse" to get {position of window 1, size of window 1}' 2>/dev/null || true)
  printf '%s\n' "$raw" | python3 -c "
import sys
parts = [p.strip() for p in sys.stdin.read().strip().split(',')]
def num(value, fallback):
    try: return int(value)
    except ValueError: return fallback
if len(parts) >= 4 and parts[0] != 'missing value':
    x, y, w, h = (num(p, 0) for p in parts[:4])
else:
    x, y = 0, 0
    w, h = num(parts[-2], 1512), num(parts[-1], 949)
print(x, y, w, h)
"
}
now_ns() { python3 -c 'import time; print(time.monotonic_ns())'; }
# Moves the real pointer and reads the position back: a single CGEvent is
# occasionally dropped, which would silently turn a pointer test into an idle
# test. LAST_MOVE_NS is the timestamp of the last post.
move_to() {
  local tx="$1" ty="$2" lx ly
  for _ in 1 2 3 4 5; do
    LAST_MOVE_NS=$(now_ns)
    "$OUT/click" move "$tx" "$ty"
    sleep 0.08
    read -r lx ly <<<"$("$OUT/click" location 2>/dev/null || echo '0 0')"
    [[ "$lx" == "$tx" && "$ly" == "$ty" ]] && return 0
  done
  echo "warn pointer did not reach $tx,$ty (at $lx $ly)"
  return 0
}
# Park the pointer in the top-left screen corner: outside any OpenFuse window,
# so opening a video does not start with a hover event.
park_cursor() { move_to 2 2; sleep 0.2; }
move_into_video() {
  local x y w h
  read -r x y w h <<<"$(geometry)"
  move_to $((x + w / 2)) $((y + h * 45 / 100))
}
# The panel sits 64 pt below the content top, ~94 pt tall (FloatingPanelMath).
move_onto_panel() {
  local x y w h
  read -r x y w h <<<"$(geometry)"
  move_to $((x + w / 2)) $((y + 139))
}

# timeline <log> <mode> [extra] — asserts on the shown/hidden events.
timeline() {
  local out
  out=$(python3 - "$@" <<'PY'
import re, sys
log, mode = sys.argv[1], sys.argv[2]
extra = sys.argv[3] if len(sys.argv) > 3 else None
ev = []
for line in open(log, errors='replace'):
    m = re.match(r'\[timeline\] (\d+) controls (shown|hidden)', line)
    if m:
        ev.append((int(m.group(1)), m.group(2)))
shown = [t for t, k in ev if k == 'shown']
hidden = [t for t, k in ev if k == 'hidden']
def secs(a, b):
    return (b - a) / 1e9
def fmt():
    return ', '.join('%s@%.2f' % (k, t / 1e9) for t, k in ev) or '(none)'
def fail(msg):
    print('FAIL %s: %s | events: %s' % (mode, msg, fmt()))
def ok(msg):
    print('ok   %s: %s' % (mode, msg))

if mode == 'initial':
    if len(ev) < 2 or ev[0][1] != 'shown':
        fail('expected the opening show'); sys.exit(0)
    if ev[1][1] != 'hidden':
        fail('pointer was inside the window at open (extra show) or the panel never hid'); sys.exit(0)
    d = secs(ev[0][0], ev[1][0])
    if not 0.7 <= d <= 1.3:
        fail('initial flash %.2fs outside 1.0±0.3' % d); sys.exit(0)
    ok('initial flash %.2fs' % d)
    if len(ev) > 2:
        fail('unexpected extra events after the initial hide'); sys.exit(0)
    ok('no further show/hide without pointer activity')
elif mode == 'move':
    if len(ev) < 4 or [k for _, k in ev[:4]] != ['shown', 'hidden', 'shown', 'hidden']:
        fail('expected shown,hidden,shown,hidden'); sys.exit(0)
    d0, d1 = secs(ev[0][0], ev[1][0]), secs(ev[2][0], ev[3][0])
    if not 0.7 <= d0 <= 1.3:
        fail('initial flash %.2fs outside 1.0±0.3' % d0); sys.exit(0)
    if not 1.2 <= d1 <= 1.8:
        fail('idle hide %.2fs outside 1.5±0.3' % d1); sys.exit(0)
    ok('initial flash %.2fs, pointer move re-shows, idle hide %.2fs' % (d0, d1))
elif mode == 'exit':
    leave = int(extra)
    before = [t for t in shown if t <= leave]
    if not before:
        fail('panel was not up before the pointer left'); sys.exit(0)
    if secs(before[-1], leave) > 1.5:
        fail('panel had already idled out before the pointer left'); sys.exit(0)
    after = [t for t in hidden if t >= leave]
    if not after:
        fail('panel did not hide when the pointer left'); sys.exit(0)
    d = secs(leave, after[0])
    if not 0 <= d <= 0.3:
        fail('hide %.2fs after the pointer left (want <= 0.3)' % d); sys.exit(0)
    if [t for t in shown if t > leave]:
        fail('panel came back after the pointer left'); sys.exit(0)
    ok('pointer left the picture: hidden %.2fs later' % d)
elif mode == 'wiggle':
    if len(ev) < 4 or [k for _, k in ev[:2]] != ['shown', 'hidden']:
        fail('expected the initial shown,hidden'); sys.exit(0)
    rest = ev[2:]
    if rest[-1][1] != 'hidden' or [k for _, k in rest[:-1]] != ['shown'] * (len(rest) - 1):
        fail('a hide fired while the pointer was still moving inside'); sys.exit(0)
    if len(rest) < 3:
        fail('expected several shows while moving'); sys.exit(0)
    d = secs(rest[-2][0], rest[-1][0])
    if not 1.2 <= d <= 1.8:
        fail('idle hide %.2fs outside 1.5±0.3' % d); sys.exit(0)
    ok('%d shows while moving, no hide until %.2fs after the last move' % (len(rest) - 1, d))
elif mode == 'paused':
    click = int(extra)
    if not shown or not hidden:
        fail('no show/hide events'); sys.exit(0)
    d = secs(shown[-1], hidden[-1])
    if hidden[-1] < click:
        fail('panel hid before the pause click'); sys.exit(0)
    if not 1.2 <= d <= 1.8:
        fail('idle hide after pause %.2fs outside 1.5±0.3' % d); sys.exit(0)
    ok('paused: shown then hidden %.2fs later' % d)
else:
    fail('unknown mode')
PY
)
  echo "$out"
  if grep -q '^FAIL' <<<"$out"; then FAIL=1; fi
}

launch() {
  local dir="$1"; shift
  pkill -f "OpenFuse.app/Contents/MacOS/OpenFuse" 2>/dev/null || true
  OPENFUSE_SUPPORT_DIR="$dir" OPENFUSE_DEBUG_TIMELINE=1 \
    "$APP" --open "$FIXTURE" "$@" >"$dir/app.log" 2>&1 &
  LAUNCH_PID=$!
}

# --- 1) open: ~1 s flash, then hidden; screenshot while it is up -----------
dir="$OUT/initial"; mkdir -p "$dir"
park_cursor
launch "$dir" --capture-window "$dir/01-open-1.0s.png" --ui-after 1.0 \
  --report-on-quit "$dir/report.json" --quit-after 6
wait "$LAUNCH_PID" || true
timeline "$dir/app.log" initial
check "$(report_field "$dir/report.json" showControls)" "False" "controls hidden at quit"
[[ -s "$dir/01-open-1.0s.png" ]] && echo "ok   screenshot with the panel up" \
  || { echo "FAIL screenshot with the panel up missing"; FAIL=1; }

# --- 1b) same run shape without a screenshot: clean frame after the flash ---
dir="$OUT/hidden"; mkdir -p "$dir"
park_cursor
launch "$dir" --capture-window "$dir/03-hidden.png" --ui-after 3.0 \
  --report-on-quit "$dir/report.json" --quit-after 5
wait "$LAUNCH_PID" || true
[[ -s "$dir/03-hidden.png" ]] && echo "ok   screenshot after the panel hid" \
  || { echo "FAIL screenshot after the panel hid missing"; FAIL=1; }

# --- 2) real pointer move: back at once, hidden ~1.5 s after it rests -------
dir="$OUT/move"; mkdir -p "$dir"
park_cursor
launch "$dir" --capture-window "$dir/02-pointer-back.png" --ui-after 3.9 \
  --report-on-quit "$dir/report.json" --quit-after 8
sleep 3.5
activate_app
move_into_video
sleep 4.0
wait "$LAUNCH_PID" || true
timeline "$dir/app.log" move
check "$(report_field "$dir/report.json" showControls)" "False" "controls hidden again at quit"
[[ -s "$dir/02-pointer-back.png" ]] && echo "ok   screenshot after the pointer moved back in" \
  || { echo "FAIL screenshot after the pointer moved back in missing"; FAIL=1; }

# --- 2b) moving inside the window must not flicker the panel off -----------
dir="$OUT/wiggle"; mkdir -p "$dir"
park_cursor
launch "$dir" --report-on-quit "$dir/report.json" --quit-after 10
sleep 3.0
activate_app
read -r wx wy ww wh <<<"$(geometry)"
for step in 0 1 2 3 4 5; do
  move_to $((wx + ww / 2 + step * 30)) $((wy + wh * 45 / 100 + step * 12))
  sleep 0.45
done
sleep 3.0
wait "$LAUNCH_PID" || true
timeline "$dir/app.log" wiggle
check "$(report_field "$dir/report.json" showControls)" "False" "controls hidden after the wiggle"

# --- 3) pointer leaves the picture: hidden right away ----------------------
dir="$OUT/exit"; mkdir -p "$dir"
park_cursor
launch "$dir" --report-on-quit "$dir/report.json" --quit-after 8
sleep 2.5
activate_app
move_into_video
sleep 0.5
move_to 2 2
leave_ns="$LAST_MOVE_NS"
sleep 1.5
wait "$LAUNCH_PID" || true
timeline "$dir/app.log" exit "$leave_ns"
check "$(report_field "$dir/report.json" showControls)" "False" "controls hidden after the pointer left"

# --- 4) paused: still hides after ~1.5 s ----------------------------------
dir="$OUT/paused"; mkdir -p "$dir"
park_cursor
launch "$dir" --report-on-quit "$dir/report.json" --quit-after 9
sleep 3.0
activate_app
move_into_video
sleep 0.3
read -r px py pw ph <<<"$(geometry)"
click_ns=$(now_ns)
"$OUT/click" right $((px + pw / 2)) $((py + ph * 45 / 100))
sleep 3.0
wait "$LAUNCH_PID" || true
timeline "$dir/app.log" paused "$click_ns"
check "$(report_field "$dir/report.json" paused)" "True" "right click paused playback"
check "$(report_field "$dir/report.json" showControls)" "False" "controls hidden while paused"

# --- 5) hovering the panel still holds it up ------------------------------
dir="$OUT/hold"; mkdir -p "$dir"
park_cursor
launch "$dir" --report "$dir/report.json" --capture-after 8 --quit-after 9
sleep 3.0
activate_app
move_onto_panel
sleep 5.0
wait "$LAUNCH_PID" || true
holds=$(python3 -c "import json,sys; print(','.join(json.load(open(sys.argv[1])).get('chromeHolds') or []))" "$dir/report.json")
check "$(grep -c 'panel-hover' <<<"$holds")" "1" "hovering the panel holds it (chromeHolds=$holds)"
check "$(report_field "$dir/report.json" showControls)" "True" "controls still up 5 s into the hover"

# --- 6) VoiceOver exemption is in the code path ---------------------------
if grep -q 'isVoiceOverEnabled' Sources/OpenFuseApp/AppModel.swift; then
  echo "ok   VoiceOver exemption present in PlayerModel"
else
  echo "FAIL VoiceOver exemption missing in PlayerModel"
  FAIL=1
fi
echo "note cursor hiding and the VoiceOver behaviour need one manual pass (see the plan)"

if [[ "$FAIL" != "0" ]]; then
  echo "FAIL: chrome auto-hide"
  exit 1
fi
echo "PASS: open flash, pointer show, pointer exit, paused hide, hover hold"
echo "logs: $OUT"

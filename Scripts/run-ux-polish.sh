#!/bin/bash
# 0.9.14 acceptance: episode buttons, browser layout memory, hidden sidecars,
# add-source navigation, Esc on the add form, empty states, and hover.
#
#   Scripts/run-ux-polish.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$PWD/build/OpenFuse.app/Contents/MacOS/OpenFuse"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"
OUT="$PWD/build/ux-polish"
rm -rf "$OUT"
mkdir -p "$OUT"

if [[ ! -f "$FIXTURE" ]]; then
  Scripts/make_fixtures.sh
fi
Scripts/build-app.sh >/dev/null
swift test >/dev/null
swiftc -O Tools/click_event.swift -o "$OUT/click"
KEYS_EXTERNAL=0
if osascript -e 'tell application "System Events" to key code 124' >/dev/null 2>&1; then
  KEYS_EXTERNAL=1
else
  echo "warn: System Events cannot post key codes; the app injects the same codes"
fi

FAIL=0
check() {
  if [[ "$1" != "$2" ]]; then
    echo "FAIL $3: expected $2, got $1"
    FAIL=1
  else
    echo "ok   $3: $1"
  fi
}
check_contains() {
  if [[ "$1" != *"$2"* ]]; then
    echo "FAIL $3: expected to contain $2, got $1"
    FAIL=1
  else
    echo "ok   $3"
  fi
}
report_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2]))" "$@"
}
browser_field() {
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2]))" "$@"
}
activate_app() {
  osascript -e 'tell application "OpenFuse" to activate' >/dev/null 2>&1 || true
  osascript -e 'tell application "System Events" to tell process "OpenFuse" to set frontmost to true' >/dev/null 2>&1 || true
  sleep 0.4
}
stop_app() {
  pkill -f "OpenFuse.app/Contents/MacOS/OpenFuse" 2>/dev/null || true
  sleep 0.4
}
free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

SAVED_LAYOUT=$(defaults read com.openfuse.app openfuse.browser.layout 2>/dev/null || true)
SAVED_OTHER=$(defaults read com.openfuse.app openfuse.browser.showOtherFiles 2>/dev/null || true)
restore_browser_defaults() {
  if [[ -n "$SAVED_LAYOUT" ]]; then
    defaults write com.openfuse.app openfuse.browser.layout -string "$SAVED_LAYOUT"
  else
    defaults delete com.openfuse.app openfuse.browser.layout >/dev/null 2>&1 || true
  fi
  if [[ -n "$SAVED_OTHER" ]]; then
    defaults write com.openfuse.app openfuse.browser.showOtherFiles -bool "$SAVED_OTHER"
  else
    defaults delete com.openfuse.app openfuse.browser.showOtherFiles >/dev/null 2>&1 || true
  fi
}
trap restore_browser_defaults EXIT

# --- 1. Transport row and shift-arrow episode changes ---
SHOW="$OUT/show"
mkdir -p "$SHOW"
cp "$FIXTURE" "$SHOW/Show - S01E01.mkv"
cp "$FIXTURE" "$SHOW/Show - S01E02.mkv"
LONE="$OUT/lone"
mkdir -p "$LONE"
cp "$FIXTURE" "$LONE/Only.mkv"

# Background the app in this shell. A command substitution would put the
# process in a subshell that exits immediately, so `wait` could not see it.
run_player() {
  local support="$1"
  shift
  stop_app
  mkdir -p "$support"
  OPENFUSE_SUPPORT_DIR="$support" OPENFUSE_FORCE_CONTROLS=1 \
    "$APP" "$@" >"$support/app.log" 2>&1 &
  APP_PID=$!
}
press_key() {
  local code="$1"
  local flags="${2:-}"
  if [[ -n "$flags" ]]; then
    osascript -e "tell application \"System Events\" to key code $code using $flags" >/dev/null 2>&1 \
      && return 0
  else
    osascript -e "tell application \"System Events\" to key code $code" >/dev/null 2>&1 \
      && return 0
  fi
  # System Events refuses keystrokes when this shell has no Accessibility
  # grant. Post the same virtual key as a CGEvent instead.
  local extra=""
  [[ "$flags" == *shift* ]] && extra="$extra shift"
  [[ "$flags" == *command* ]] && extra="$extra command"
  [[ "$flags" == *option* ]] && extra="$extra option"
  [[ "$flags" == *control* ]] && extra="$extra control"
  # shellcheck disable=SC2086
  "$OUT/click" key "$code" $extra
}

echo "== panel on the first episode =="
run_player "$OUT/support-first" \
  --open "$SHOW/Show - S01E01.mkv" \
  --report-on-quit "$OUT/first.json" \
  --capture-window "$OUT/transport.png" --ui-after 4 \
  --quit-after 6
wait "$APP_PID" || true
check "$(report_field "$OUT/first.json" canPlayNextEpisode)" "True" "first episode can play next"
check "$(report_field "$OUT/first.json" canPlayPreviousEpisode)" "False" "first episode cannot play previous"
[[ -s "$OUT/transport.png" ]] || { echo "FAIL: missing transport screenshot"; FAIL=1; }

echo "== shift-right moves to the next episode =="
if [[ "$KEYS_EXTERNAL" == "1" ]]; then
  run_player "$OUT/support-next" \
    --open "$SHOW/Show - S01E01.mkv" \
    --report-on-quit "$OUT/next.json" \
    --quit-after 9
  sleep 5
  activate_app
  press_key 124 "shift down"
else
  OPENFUSE_SYNTH_KEYS="5.2:124:shift" run_player "$OUT/support-next" \
    --open "$SHOW/Show - S01E01.mkv" \
    --report-on-quit "$OUT/next.json" \
    --quit-after 9
fi
wait "$APP_PID" || true
check_contains "$(report_field "$OUT/next.json" file)" "S01E02.mkv" "shift-right opens the next episode"

echo "== shift-right does nothing when there is no next episode =="
if [[ "$KEYS_EXTERNAL" == "1" ]]; then
  run_player "$OUT/support-lone" \
    --open "$LONE/Only.mkv" \
    --report-on-quit "$OUT/lone.json" \
    --quit-after 9
  sleep 4.5
  activate_app
  press_key 49
  sleep 0.4
  press_key 124 "shift down"
else
  OPENFUSE_SYNTH_KEYS="4.8:49,5.3:124:shift" run_player "$OUT/support-lone" \
    --open "$LONE/Only.mkv" \
    --report-on-quit "$OUT/lone.json" \
    --quit-after 9
fi
wait "$APP_PID" || true
check "$(report_field "$OUT/lone.json" canPlayNextEpisode)" "False" "single file cannot play next"
check_contains "$(report_field "$OUT/lone.json" file)" "Only.mkv" "shift-right stays on the only file"
LONE_POS=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("position") or 0)' "$OUT/lone.json")
python3 -c 'import sys; p=float(sys.argv[1]); sys.exit(0 if p < 12 else 1)' "$LONE_POS" \
  && echo "ok   lone position stayed put: $LONE_POS" \
  || { echo "FAIL lone position jumped: $LONE_POS"; FAIL=1; }

# --- 2. Layout memory and hidden non-media files ---
DAV="$OUT/dav-root"
mkdir -p "$DAV"
cp "$FIXTURE" "$DAV/Show - S01E01.mkv"
cp "$FIXTURE" "$DAV/Show - S01E02.mkv"
printf 'nfo\n' > "$DAV/tvshow.nfo"
printf 'jpg\n' > "$DAV/poster.jpg"
printf 'ass\n' > "$DAV/S01E01.zh.ass"
printf 'jpg\n' > "$DAV/fanart.jpg"
PORT=$(free_port)
python3 Tools/webdav_fixture.py --root "$DAV" --port "$PORT" --user admin --password test \
  --log "$OUT/webdav.log" >"$OUT/webdav-server.log" 2>&1 &
DAV_PID=$!
sleep 0.4
if ! kill -0 "$DAV_PID" >/dev/null 2>&1; then
  echo "FAIL: WebDAV fixture did not start"
  cat "$OUT/webdav-server.log"
  exit 1
fi

defaults delete com.openfuse.app openfuse.browser.layout >/dev/null 2>&1 || true
defaults write com.openfuse.app openfuse.browser.showOtherFiles -bool false
echo "== hidden sidecars =="
stop_app
mkdir -p "$OUT/support-hide"
OPENFUSE_SUPPORT_DIR="$OUT/support-hide" OPENFUSE_DEBUG_BROWSER=1 OPENFUSE_WEBDAV_PASSWORD=test \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --capture-window "$OUT/grid-hidden.png" --ui-after 4 --quit-after 6 \
  >"$OUT/support-hide/app.log" 2>&1 || true
HIDE_JSON="$OUT/support-hide/Acceptance/browser.json"
check "$(browser_field "$HIDE_JSON" visible)" "2" "sidecars hidden"
check "$(browser_field "$HIDE_JSON" total)" "6" "directory lists six entries"
check "$(browser_field "$HIDE_JSON" showOtherFiles)" "False" "show other files off"
check "$(browser_field "$HIDE_JSON" layout)" "grid" "default layout is grid"

defaults write com.openfuse.app openfuse.browser.showOtherFiles -bool true
echo "== show other files =="
stop_app
mkdir -p "$OUT/support-show"
OPENFUSE_SUPPORT_DIR="$OUT/support-show" OPENFUSE_DEBUG_BROWSER=1 OPENFUSE_WEBDAV_PASSWORD=test \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --quit-after 6 >"$OUT/support-show/app.log" 2>&1 || true
SHOW_JSON="$OUT/support-show/Acceptance/browser.json"
check "$(browser_field "$SHOW_JSON" visible)" "6" "sidecars visible"
check "$(browser_field "$SHOW_JSON" showOtherFiles)" "True" "show other files on"

defaults write com.openfuse.app openfuse.browser.layout -string list
defaults write com.openfuse.app openfuse.browser.showOtherFiles -bool false
echo "== remembered list layout =="
stop_app
mkdir -p "$OUT/support-list"
OPENFUSE_SUPPORT_DIR="$OUT/support-list" OPENFUSE_DEBUG_BROWSER=1 OPENFUSE_WEBDAV_PASSWORD=test \
  OPENFUSE_HOVER_CARD="Show - S01E01.mkv" \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --capture-window "$OUT/list-hover.png" --ui-after 4 --quit-after 6 \
  >"$OUT/support-list/app.log" 2>&1 || true
LIST_JSON="$OUT/support-list/Acceptance/browser.json"
check "$(browser_field "$LIST_JSON" layout)" "list" "layout stayed list"
[[ -s "$OUT/list-hover.png" ]] || { echo "FAIL: missing list hover screenshot"; FAIL=1; }

defaults delete com.openfuse.app openfuse.browser.layout >/dev/null 2>&1 || true
defaults write com.openfuse.app openfuse.browser.showOtherFiles -bool false
echo "== grid hover =="
stop_app
mkdir -p "$OUT/support-hover"
OPENFUSE_SUPPORT_DIR="$OUT/support-hover" OPENFUSE_HOVER_CARD="Show - S01E01.mkv" \
  OPENFUSE_WEBDAV_PASSWORD=test \
  "$APP" --webdav-url "http://127.0.0.1:$PORT/dav/" --webdav-name Fixture \
  --webdav-user admin --webdav-pass test --webdav-browse \
  --capture-window "$OUT/grid-hover.png" --ui-after 4 --quit-after 6 \
  >"$OUT/support-hover/app.log" 2>&1 || true
[[ -s "$OUT/grid-hover.png" ]] || { echo "FAIL: missing grid hover screenshot"; FAIL=1; }
kill "$DAV_PID" >/dev/null 2>&1 || true

# --- 3. Adding a source opens its browser ---
PORT=$(free_port)
python3 Tools/webdav_fixture.py --root "$DAV" --port "$PORT" --user admin --password test \
  --log "$OUT/webdav-add.log" >"$OUT/webdav-add-server.log" 2>&1 &
DAV_PID=$!
sleep 0.4
echo "== add WebDAV opens the browser =="
stop_app
mkdir -p "$OUT/support-add"
OPENFUSE_SUPPORT_DIR="$OUT/support-add" OPENFUSE_WEBDAV_PASSWORD=test \
  OPENFUSE_ADD_SOURCE_AUTOFILL="Fixture|http://127.0.0.1:$PORT/dav/|admin|test" \
  "$APP" --show-add-source --route-log "$OUT/add-webdav-route.jsonl" --quit-after 6 \
  >"$OUT/support-add/app.log" 2>&1 || true
if ! grep -q '"route":"browser"' "$OUT/add-webdav-route.jsonl"; then
  echo "FAIL: adding WebDAV did not open the browser"
  cat "$OUT/add-webdav-route.jsonl" || true
  FAIL=1
else
  echo "ok   add WebDAV route=browser"
fi
kill "$DAV_PID" >/dev/null 2>&1 || true

JF_PORT=$(free_port)
python3 Tools/jellyfin_fixture.py --setup --port "$JF_PORT" --root "$OUT/jf-root" \
  --log "$OUT/jellyfin.log" >"$OUT/jellyfin-server.log" 2>&1 &
JF_PID=$!
sleep 0.6
echo "== add Jellyfin opens the browser =="
stop_app
mkdir -p "$OUT/support-jf"
OPENFUSE_SUPPORT_DIR="$OUT/support-jf" \
  OPENFUSE_ADD_JELLYFIN_AUTOFILL="Fixture|http://127.0.0.1:$JF_PORT|test|test" \
  "$APP" --show-add-jellyfin --route-log "$OUT/add-jellyfin-route.jsonl" --quit-after 8 \
  >"$OUT/support-jf/app.log" 2>&1 || true
if ! grep -q '"route":"jellyfinBrowser"' "$OUT/add-jellyfin-route.jsonl"; then
  echo "FAIL: adding Jellyfin did not open the browser"
  cat "$OUT/add-jellyfin-route.jsonl" || true
  tail -40 "$OUT/support-jf/app.log" || true
  FAIL=1
else
  echo "ok   add Jellyfin route=jellyfinBrowser"
fi
kill "$JF_PID" >/dev/null 2>&1 || true

# --- 4. Esc closes the add-source sheet ---
echo "== escape closes the add form =="
stop_app
mkdir -p "$OUT/support-esc"
if [[ "$KEYS_EXTERNAL" == "1" ]]; then
  OPENFUSE_SUPPORT_DIR="$OUT/support-esc" \
    "$APP" --show-add-source --report-on-quit "$OUT/esc.json" --quit-after 4 \
    >"$OUT/support-esc/app.log" 2>&1 &
  APP_PID=$!
  sleep 1.5
  activate_app
  press_key 53
else
  OPENFUSE_SUPPORT_DIR="$OUT/support-esc" OPENFUSE_SYNTH_KEYS="1.8:53" \
    "$APP" --show-add-source --report-on-quit "$OUT/esc.json" --quit-after 4 \
    >"$OUT/support-esc/app.log" 2>&1 &
  APP_PID=$!
fi
wait "$APP_PID" || true
check "$(report_field "$OUT/esc.json" sheet)" "" "escape cleared the sheet"

# --- 5. Empty states and About (screenshots for a person to check) ---
echo "== empty home, empty library, about =="
stop_app
mkdir -p "$OUT/support-home"
OPENFUSE_SUPPORT_DIR="$OUT/support-home" \
  "$APP" --home --capture-window "$OUT/empty-home.png" --ui-after 2 --quit-after 4 \
  >"$OUT/support-home/app.log" 2>&1 || true
stop_app
mkdir -p "$OUT/support-library"
OPENFUSE_SUPPORT_DIR="$OUT/support-library" \
  "$APP" --home --sidebar library --capture-window "$OUT/empty-library.png" --ui-after 2 --quit-after 4 \
  >"$OUT/support-library/app.log" 2>&1 || true
stop_app
mkdir -p "$OUT/support-settings"
OPENFUSE_SUPPORT_DIR="$OUT/support-settings" \
  "$APP" --show-settings --capture-ui "$OUT/about.png" --capture-sheet --ui-after 2.2 --quit-after 4 \
  >"$OUT/support-settings/app.log" 2>&1 || true
[[ -s "$OUT/empty-home.png" ]] || { echo "FAIL: missing empty home screenshot"; FAIL=1; }
[[ -s "$OUT/empty-library.png" ]] || { echo "FAIL: missing empty library screenshot"; FAIL=1; }
[[ -s "$OUT/about.png" ]] || { echo "FAIL: missing about screenshot"; FAIL=1; }

# --- 6. Developer copy is gone from the app sources ---
echo "== source copy =="
HITS=$( (grep -E "ENGINE-DECISION|OPENFUSE_TMDB_API_KEY|AuthenticateByName|Jellyfin Direct|单击" Sources/OpenFuseApp/*.swift || true) | wc -l | tr -d ' ')
check "$HITS" "0" "developer copy removed from the app sources"

if [[ "$FAIL" != "0" ]]; then
  echo "FAIL: ux polish"
  exit 1
fi
echo "PASS: ux polish"
echo "captures: $OUT"

#!/bin/bash
# 0.9.11 episode-thumbnail acceptance.
#
# Drives the WebDAV season page and the home rail through the real app against
# a local WebDAV fixture whose metadata service is offline (no episode stills),
# so every card has to find its own picture. Asserts, per run:
#
#   A  fresh support dir   S01E01 has a Jellyfin-style `S01E01-thumb.jpg`
#                           next to it and shows that (no capture); S01E02 and
#                           S01E03 are captured from the video at 10%; S01E04
#                           is not a video, its capture fails and the card
#                           falls back to the work poster
#   B  same support dir    the two frames are served from the disk cache, no
#                           second capture
#   C  home rail           two WebDAV history records show the same frames
#                           from disk; all cards share one 16:9 height
#
#   Scripts/run-episode-thumbs.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/episode-thumbs-acceptance"
WEBDAV_PORT=8131
BROWSE="Shows/示例剧/Season 01"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"

if [[ ! -f "$FIXTURE" ]]; then Scripts/make_fixtures.sh; fi
Scripts/build-app.sh >/dev/null

rm -rf "$OUT"
mkdir -p "$OUT"
python3 Tools/webdav_fixture.py --root "$OUT/root" --port "$WEBDAV_PORT" >"$OUT/webdav.log" 2>&1 &
WEBDAV_PID=$!
trap 'kill "$WEBDAV_PID" 2>/dev/null || true' EXIT
for _ in {1..60}; do
  if [[ -f "$OUT/root/Shows/示例剧/tvshow.nfo" ]]; then break; fi
  sleep 0.25
done
SEASON_DIR="$OUT/root/Shows/示例剧/Season 01"
cp "$SEASON_DIR/示例剧.S01E01.mkv" "$SEASON_DIR/示例剧.S01E02.mkv"
cp "$SEASON_DIR/示例剧.S01E01.mkv" "$SEASON_DIR/示例剧.S01E03.mkv"
head -c 4096 /dev/urandom > "$SEASON_DIR/示例剧.S01E04.mkv"
# A frame from 30 s in, so the sidecar is visibly not the 10% (6 s) capture.
ffmpeg -v error -y -ss 30 -i "$FIXTURE" -frames:v 1 -vf scale=480:-2 "$SEASON_DIR/示例剧.S01E01-thumb.jpg"
for _ in {1..40}; do
  if curl -sS --max-time 1 -u test:test -X PROPFIND -H 'Depth: 0' "http://127.0.0.1:$WEBDAV_PORT/dav/" >/dev/null 2>&1; then break; fi
  sleep 0.25
done

OFFLINE=("OPENFUSE_PUBLIC_METADATA_OFFLINE=1")

run() {
  local name="$1" support="$2" route="$3"
  mkdir -p "$support"
  rm -f "$support/Acceptance/images.jsonl"
  if [[ "$route" == "home" ]]; then
    launch=(--home --capture-window "$OUT/$name.png")
  else
    launch=(--webdav-url "http://127.0.0.1:$WEBDAV_PORT/dav/" --webdav-user test --webdav-name fixture
            --webdav-browse --webdav-browse-path "$BROWSE" --capture-window "$OUT/$name.png")
  fi
  env "${OFFLINE[@]}" OPENFUSE_SUPPORT_DIR="$support" OPENFUSE_WEBDAV_PASSWORD=test \
    OPENFUSE_DEBUG_IMAGES=1 OPENFUSE_DEBUG_EPISODE_THUMBS=1 \
    "$APP" "${launch[@]}" --ui-after 9 --quit-after 11 >"$OUT/$name.log" 2>&1 || true
  sleep 0.5
  mv "$support/Acceptance/images.jsonl" "$OUT/$name.jsonl" 2>/dev/null || true
}

support_a="$OUT/support-a"
run A "$support_a" season
run B "$support_a" season

# Home rail: one WebDAV record (示例剧 S01E02, its frame already on disk) and
# one local record without any picture. Two episodes of one show would collapse
# into a single card, because the rail keeps the latest episode per series.
support_c="$OUT/support-c"
mkdir -p "$support_c/Acceptance" "$support_c/EpisodeThumbnails"
cp "$support_a/EpisodeThumbnails/"*.jpg "$support_c/EpisodeThumbnails/"
cp "$support_a/sources.json" "$support_c/sources.json"
python3 - "$support_a" "$support_c" "$SEASON_DIR" "$FIXTURE" <<'PY'
import json, os, sys
support_a, support_c, season_dir, fixture = sys.argv[1:5]
sources = json.load(open(os.path.join(support_a, "sources.json"), encoding="utf-8"))
source = sources[0] if isinstance(sources, list) else sources["sources"][0]
path = "Shows/示例剧/Season 01/示例剧.S01E02.mkv"
size = os.path.getsize(os.path.join(season_dir, "示例剧.S01E02.mkv"))
media = f"webdav://{source['id']}/{path}"
records = {
    media: {
        "mediaPath": media, "fileSize": size, "duration": 60, "position": 12,
        "lastPlayedAt": "2026-12-02T10:00:00.000Z", "isFinished": False, "playCount": 0,
        "sourceKind": "webdav", "sourceID": source["id"], "remotePath": path,
        "displayTitle": "S01E02 — 示例剧集",
    },
    fixture: {
        "mediaPath": fixture, "fileSize": os.path.getsize(fixture), "duration": 60, "position": 20,
        "lastPlayedAt": "2026-12-01T10:00:00.000Z", "isFinished": False, "playCount": 0,
        "displayTitle": "openfuse-fixture",
    },
}
json.dump({"version": 1, "records": records},
          open(os.path.join(support_c, "playback.json"), "w", encoding="utf-8"), ensure_ascii=False)
PY
run C "$support_c" home

python3 - "$OUT" <<'PY'
import json, os, re, subprocess, sys

out = sys.argv[1]
errors = []

def log(run):
    return open(os.path.join(out, f"{run}.log"), encoding="utf-8", errors="replace").read()

def events(run):
    return re.findall(r"\[epthumb\] (\S+) key=([0-9a-f]+) ms=(\d+)", log(run))

def images(run):
    path = os.path.join(out, f"{run}.jsonl")
    if not os.path.exists(path):
        return []
    return [json.loads(line) for line in open(path, encoding="utf-8") if line.strip()]

def check(condition, message):
    print(("ok   " if condition else "FAIL ") + message)
    if not condition:
        errors.append(message)

def key(source_id, path, size):
    h = 1469598103934665603
    for byte in f"{source_id}|{path}|{size}".encode():
        h = ((h ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"

sources = json.load(open(os.path.join(out, "support-a", "sources.json"), encoding="utf-8"))
source = sources[0] if isinstance(sources, list) else sources["sources"][0]
size = os.path.getsize(os.path.join(out, "root", "Shows", "示例剧", "Season 01", "示例剧.S01E01.mkv"))
keys = {n: key(source["id"], f"Shows/示例剧/Season 01/示例剧.S01E0{n}.mkv", size if n != 4 else 4096) for n in (1, 2, 3, 4)}

# A: sidecar wins, two captures, one failure.
a = events("A")
check(not any(k == keys[1] for _, k, _ in a), "A: S01E01 with -thumb.jpg is never captured")
check(any(e == "capture" and k == keys[2] for e, k, _ in a), "A: S01E02 frame captured")
check(any(e == "capture" and k == keys[3] for e, k, _ in a), "A: S01E03 frame captured")
check(any(e == "failure" and k == keys[4] for e, k, _ in a), "A: S01E04 (not a video) fails and is remembered")
check(any("S01E01-thumb.jpg" in i["url"] for i in images("A")), "A: the sidecar picture was loaded")
check(os.path.getsize(os.path.join(out, "support-a", "EpisodeThumbnails", keys[2] + ".jpg")) > 0, "A: S01E02 frame on disk")

# B: disk hits only.
b = events("B")
check(sum(1 for e, k, _ in b if e == "disk" and k in (keys[2], keys[3])) == 2, "B: both frames served from disk")
check(not any(e == "capture" and k in (keys[2], keys[3]) for e, k, _ in b), "B: no second capture")

# C: home rail uses the same cache; every card is 16:9.
c = events("C")
check(sum(1 for e, k, _ in c if e == "disk" and k == keys[2]) == 1, "C: home rail served the episode frame from disk")
check(not any(e == "capture" for e, _, _ in c), "C: home rail captured nothing")

def frame_facts(run):
    path = os.path.join(out, f"{run}.png")
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        errors.append(f"{run}: no screenshot")
        return None
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
         "-of", "csv=p=0", path], capture_output=True, text=True, check=True).stdout.strip()
    width, height = (int(v) for v in probe.split(","))
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True, check=True).stdout
    return width, height, raw

def differs(raw, width, x, y, base):
    offset = (y * width + x) * 3
    return any(abs(raw[offset + i] - base[i]) > 6 for i in range(3))

def card_edges(raw, width, column_x, base):
    """First and last row between the rail heading and the card below that
    differs from the page background, at a column through the card's middle:
    the picture may be bright, the gradient at the card's foot never is."""
    rows = [y for y in range(300, 690) if differs(raw, width, column_x, y, base)]
    return (rows[0], rows[-1]) if rows else None

home = frame_facts("C")
if home:
    width, height, raw = home
    base = raw[(300 * width + 2340) * 3:(300 * width + 2340) * 3 + 3]
    # Through the middle of the first and the second rail card (2360 px capture).
    edges = [card_edges(raw, width, x, tuple(base)) for x in (780, 1400)]
    check(all(e is not None for e in edges), f"C: two cards found in the rail ({edges})")
    if all(e is not None for e in edges):
        check(edges[0] == edges[1], f"C: both cards share one top and bottom edge ({edges})")

for run in ("A", "B", "C"):
    if not os.path.exists(os.path.join(out, f"{run}.png")):
        errors.append(f"{run}: no screenshot")

if errors:
    print("FAIL: episode thumbnails")
    for message in errors:
        print("  - " + message)
    sys.exit(1)
print("PASS: episode thumbnails (sidecar, capture, failure, disk cache, home rail)")
print("captures: " + out)
PY

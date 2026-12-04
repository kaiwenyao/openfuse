#!/bin/bash
# 0.9.9 image-loading acceptance.
#
# Drives the WebDAV season page (the page from the bug report) through the real
# app against a local WebDAV fixture with a relative-path NFO poster, plus a
# TMDB fixture that supplies episode stills. Asserts, per run:
#
#   A  fresh support dir, online   poster comes from the NFO's relative
#                                  poster.jpg on WebDAV; stills from TMDB; all
#                                  pictures arrive over the network once
#   B  same support dir again      every picture is served from the disk cache
#   C  fresh support dir, offline  metadata shows networkFailure, nothing is
#                                  written to MetadataCache, the page shows the
#                                  failure note and still has the NFO poster
#   D  C's support dir, online     the same directory resolves again (a failure
#                                  is never the cached answer)
#   E  fresh support dir, poster missing + offline   the 404 poster fails fast
#                                  without retry and the cards fall back to
#                                  episode numbers
#
#   Scripts/run-image-loading.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/image-loading"
WEBDAV_PORT=8121
WEBDAV_BROKEN_PORT=8122
METADATA_PORT=8123
BROWSE="Shows/示例剧/Season 01"

if [[ ! -f Fixtures/generated/openfuse-fixture.mkv ]]; then Scripts/make_fixtures.sh; fi
Scripts/build-app.sh >/dev/null

rm -rf "$OUT"
mkdir -p "$OUT"
python3 Tools/webdav_fixture.py --root "$OUT/root" --port "$WEBDAV_PORT" >"$OUT/webdav.log" 2>&1 &
WEBDAV_PID=$!
# The fixture builds its tree at start-up; wait for it before forking a
# copy whose tvshow.nfo points at a picture that does not exist.
for _ in {1..60}; do
  if [[ -f "$OUT/root/Shows/示例剧/tvshow.nfo" ]]; then break; fi
  sleep 0.25
done
cp "$OUT/root/Shows/示例剧/Season 01/示例剧.S01E01.mkv" "$OUT/root/Shows/示例剧/Season 01/示例剧.S01E02.mkv"
cp -R "$OUT/root" "$OUT/root-broken"
sed -i '' 's#<poster>poster.jpg</poster>#<poster>missing.jpg</poster>#' "$OUT/root-broken/Shows/示例剧/tvshow.nfo"
python3 Tools/webdav_fixture.py --root "$OUT/root-broken" --port "$WEBDAV_BROKEN_PORT" >"$OUT/webdav-broken.log" 2>&1 &
BROKEN_PID=$!
python3 Scripts/metadata_fixture.py --port "$METADATA_PORT" >"$OUT/metadata.out" 2>&1 &
METADATA_PID=$!
trap 'kill "$WEBDAV_PID" "$BROKEN_PID" "$METADATA_PID" 2>/dev/null || true' EXIT

for _ in {1..40}; do
  if curl -sS --max-time 1 -u test:test -X PROPFIND -H 'Depth: 0' "http://127.0.0.1:$WEBDAV_PORT/dav/" >/dev/null 2>&1 \
     && curl -sS --max-time 1 -u test:test -X PROPFIND -H 'Depth: 0' "http://127.0.0.1:$WEBDAV_BROKEN_PORT/dav/" >/dev/null 2>&1 \
     && curl -sS --max-time 1 "http://127.0.0.1:$METADATA_PORT/img/poster-sample.png" -o /dev/null 2>/dev/null; then
    break
  fi
  sleep 0.25
done

ONLINE=(
  "OPENFUSE_TMDB_API_KEY=test-key"
  "OPENFUSE_TMDB_BASE_URL=http://127.0.0.1:$METADATA_PORT/3"
  "OPENFUSE_TMDB_IMAGE_BASE=http://127.0.0.1:$METADATA_PORT/img"
)
OFFLINE=("OPENFUSE_PUBLIC_METADATA_OFFLINE=1")

# run NAME SUPPORT_DIR PORT ENV...
run() {
  local name="$1" support="$2" port="$3"
  shift 3
  mkdir -p "$support"
  env "$@" OPENFUSE_SUPPORT_DIR="$support" OPENFUSE_WEBDAV_PASSWORD=test \
    OPENFUSE_DEBUG_METADATA=1 OPENFUSE_DEBUG_IMAGES=1 \
    "$APP" --webdav-url "http://127.0.0.1:$port/dav/" --webdav-user test --webdav-name fixture \
    --webdav-browse --webdav-browse-path "$BROWSE" \
    --capture-ui "$OUT/$name.png" --ui-after 5 --quit-after 7 >"$OUT/$name.log" 2>&1 || true
  sleep 0.5
  rm -f "$OUT/$name.jsonl" "$OUT/$name-metadata.json"
  mv "$support/Acceptance/images.jsonl" "$OUT/$name.jsonl" 2>/dev/null || true
  cp "$support/Acceptance/metadata.json" "$OUT/$name-metadata.json" 2>/dev/null || true
}

run A "$OUT/support-a" "$WEBDAV_PORT" "${ONLINE[@]}"
run B "$OUT/support-a" "$WEBDAV_PORT" "${ONLINE[@]}"
run C "$OUT/support-c" "$WEBDAV_PORT" "${OFFLINE[@]}"
run D "$OUT/support-c" "$WEBDAV_PORT" "${ONLINE[@]}"
run E "$OUT/support-e" "$WEBDAV_BROKEN_PORT" "${OFFLINE[@]}"

python3 - "$OUT" "$WEBDAV_PORT" "$WEBDAV_BROKEN_PORT" <<'PY'
import glob, json, os, subprocess, sys, urllib.parse

out, webdav_port, broken_port = sys.argv[1], sys.argv[2], sys.argv[3]
errors = []

def metadata(run):
    path = os.path.join(out, f"{run}-metadata.json")
    return json.load(open(path, encoding="utf-8")) if os.path.exists(path) else None

def images(run):
    path = os.path.join(out, f"{run}.jsonl")
    if not os.path.exists(path):
        return []
    return [json.loads(line) for line in open(path, encoding="utf-8") if line.strip()]

def screenshot(run):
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

def changed_bbox(a, b):
    """Bounding box (x0, y0, x1, y1) of pixels that differ, or None."""
    if a is None or b is None or a[:2] != b[:2]:
        return None
    width, height, pa = a
    _, _, pb = b
    stride = width * 3
    x0 = y0 = None
    x1 = y1 = -1
    for y in range(height):
        ra, rb = pa[y * stride:(y + 1) * stride], pb[y * stride:(y + 1) * stride]
        if ra == rb:
            continue
        row_x0 = row_x1 = None
        for x in range(width):
            if ra[x * 3:x * 3 + 3] != rb[x * 3:x * 3 + 3]:
                if row_x0 is None:
                    row_x0 = x
                row_x1 = x
        y0 = y if y0 is None else y0
        y1 = y
        x0 = row_x0 if x0 is None else min(x0, row_x0)
        x1 = max(x1, row_x1)
    if x0 is None:
        return None
    return x0, y0, x1 + 1, y1 + 1

def dominant_share(shot, box):
    """Fraction of pixels in `box` that have the most common colour. A flat
    placeholder is ~1.0 apart from its antialiased corners; a photo is not."""
    width, _, raw = shot
    x0, y0, x1, y1 = box
    stride = width * 3
    counts = {}
    total = 0
    for y in range(y0, y1):
        row = raw[y * stride + x0 * 3:y * stride + x1 * 3]
        for x in range(0, len(row), 3):
            colour = row[x:x + 3]
            counts[colour] = counts.get(colour, 0) + 1
            total += 1
    return max(counts.values()) / max(total, 1)

def dav_poster(url, port):
    return url is not None and url.startswith(f"http://127.0.0.1:{port}/dav/") \
        and urllib.parse.unquote(url).endswith("/示例剧/poster.jpg")

# A: NFO relative poster resolved against WebDAV, stills from TMDB, network once.
meta = metadata("A")
if not meta or meta.get("matchState") != "matched":
    errors.append(f"A: matchState {meta and meta.get('matchState')}")
if not dav_poster((meta or {}).get("work", {}).get("posterURL"), webdav_port):
    errors.append(f"A: posterURL {(meta or {}).get('work', {}).get('posterURL')}")
stills = [e.get("stillURL") for e in (meta or {}).get("episodes", [])]
if len(stills) != 2 or not all(s and "/img/still-sample-" in s for s in stills):
    errors.append(f"A: stills {stills}")
network_a = [i for i in images("A") if i["source"] == "network"]
if len(network_a) < 3:
    errors.append(f"A: expected poster + 2 stills over the network, got {len(network_a)}: {[i['url'] for i in network_a]}")
if not any("/dav/" in urllib.parse.unquote(i["url"]) for i in network_a):
    errors.append("A: the NFO poster was not fetched from WebDAV")
if any(i["source"] == "failure" for i in images("A")):
    errors.append("A: a picture failed")

# B: same support dir, everything from disk/memory, same picture.
b_sources = {i["source"] for i in images("B")}
if not b_sources or not b_sources <= {"disk", "memory"}:
    errors.append(f"B: sources {sorted(b_sources)}")
if "disk" not in b_sources:
    errors.append("B: no disk hits")

# C: offline, failure not persisted, poster still from the NFO.
meta_c = metadata("C")
if not meta_c or meta_c.get("matchState") != "networkFailure":
    errors.append(f"C: matchState {meta_c and meta_c.get('matchState')}")
if not dav_poster((meta_c or {}).get("work", {}).get("posterURL"), webdav_port):
    errors.append(f"C: posterURL {(meta_c or {}).get('work', {}).get('posterURL')}")
cache_dir = os.path.join(out, "support-c", "MetadataCache")
persisted = []
for path in glob.glob(os.path.join(cache_dir, "*.json")):
    value = json.load(open(path, encoding="utf-8")).get("value", {})
    if value.get("matchState") == "networkFailure":
        persisted.append(os.path.basename(path))
if persisted:
    errors.append(f"C: networkFailure persisted: {persisted}")

# D: online again on C's support dir resolves the directory.
meta_d = metadata("D")
if not meta_d or meta_d.get("matchState") != "matched" or len(meta_d.get("episodes", [])) != 2:
    errors.append(f"D: matchState {meta_d and meta_d.get('matchState')} episodes {len((meta_d or {}).get('episodes', []))}")

# E: missing poster fails fast without retry; stills absent.
failures = [i for i in images("E") if i["source"] == "failure" and i.get("url") and "missing.jpg" in urllib.parse.unquote(i["url"])]
if not failures:
    errors.append("E: missing poster did not report a failure")
for item in failures:
    if item.get("retries", 0) != 0:
        errors.append(f"E: 404 was retried {item['retries']} time(s)")
    if item.get("ms", 0) > 15000:
        errors.append(f"E: failure took {item['ms']} ms")
meta_e = metadata("E")
if meta_e and (meta_e.get("episodes") or []):
    errors.append("E: offline run has episode stills")

# Screenshots: the page changes where expected and nowhere else.
shot_a, shot_b, shot_c, shot_e = (screenshot(r) for r in "ABCE")
if shot_a and shot_b:
    box = changed_bbox(shot_a, shot_b)
    if box:
        area = (box[2] - box[0]) * (box[3] - box[1])
        total = shot_a[0] * shot_a[1]
        if area > total * 0.005:
            errors.append(f"B: screenshot differs from A in {box} ({area / total:.1%} of the window)")
if shot_a and shot_c and changed_bbox(shot_a, shot_c) is None:
    errors.append("C: screenshot identical to A; failure note missing")
if shot_a and shot_e:
    box = changed_bbox(shot_a, shot_e)
    if box is None:
        errors.append("E: screenshot identical to A")
    else:
        # The poster sits at the top-left of the changed region: 150×225 pt.
        x0, y0 = box[0], box[1]
        poster_box = (x0, y0, x0 + 300, y0 + 450)
        picture = dominant_share(shot_a, poster_box)
        placeholder = dominant_share(shot_e, poster_box)
        if picture > 0.6:
            errors.append(f"E: A's poster region is {picture:.0%} one colour (not a picture?)")
        if placeholder < 0.85:
            errors.append(f"E: E's poster region is only {placeholder:.0%} one colour (placeholder should be flat)")

if errors:
    print("FAIL")
    for error in errors:
        print(" -", error)
    sys.exit(1)
print("PASS: NFO poster over WebDAV auth, TMDB stills, disk cache on revisit, "
      "offline failure not cached and recoverable, missing poster fails fast")
print(f"captures: {out}")
PY

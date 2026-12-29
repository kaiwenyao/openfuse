#!/bin/bash
# Movie detail page acceptance (WebDAV).
#
# Drives the real app against a local WebDAV tree and the local TMDB/OMDb
# fixture (`Scripts/metadata_fixture.py`), so no external service is needed:
#
#   single   one film, one file → full movie detail page, expanded overview
#   versions two cuts of the same film in one folder → one film page, 2 versions
#   select   OPENFUSE_SELECT_MOVIE_VERSION=2 picks the 2160p cut
#   play     that selected cut is the file the player really opens
#   mixed    Inception + Interstellar in one folder → per-film info page (movies)
#   single also has a Subs/ subfolder, which must not hide the film page
#
# Every assertion reads the app's own acceptance JSON (`movie.json`,
# `metadata.json`), never pixels. The PNGs are only checked for content.
#
#   Scripts/run-movie-detail.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${OPENFUSE_MOVIE_DETAIL_APP:-build/OpenFuse.app/Contents/MacOS/OpenFuse}"
FIXTURE="$PWD/Fixtures/generated/openfuse-fixture.mkv"
OUT="$PWD/build/movie-detail"
ROOT="$OUT/root"

if [[ ! -f "$FIXTURE" ]]; then Scripts/make_fixtures.sh; fi
if [[ "${OPENFUSE_SKIP_BUILD:-0}" != "1" ]]; then Scripts/build-app.sh >/dev/null; fi

rm -rf "$OUT"
mkdir -p "$ROOT/Movies/Inception (2010)/Subs" \
         "$ROOT/Movies/Suzume (2022)" \
         "$ROOT/Movies/Inception Versions" \
         "$ROOT/Movies/Mixed" \
         "$OUT/support"
# clonefile where the volume supports it, plain copy otherwise.
copy_fixture() { cp -c "$FIXTURE" "$1" 2>/dev/null || cp "$FIXTURE" "$1"; }
copy_fixture "$ROOT/Movies/Inception (2010)/Inception.2010.1080p.BluRay.mkv"
printf '1\n00:00:00,000 --> 00:00:01,000\nHello\n' > "$ROOT/Movies/Inception (2010)/Subs/zh.srt"
copy_fixture "$ROOT/Movies/Inception Versions/Inception.2010.1080p.BluRay.mkv"
copy_fixture "$ROOT/Movies/Inception Versions/Inception.2010.2160p.WEB-DL.mkv"
copy_fixture "$ROOT/Movies/Mixed/Inception.2010.1080p.mkv"
copy_fixture "$ROOT/Movies/Mixed/Interstellar.2014.1080p.mkv"
copy_fixture "$ROOT/Movies/Suzume (2022)/Suzume (2022).mkv"

free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()'; }
META_PORT=$(free_port)
DAV_PORT=$(free_port)
while [[ "$DAV_PORT" == "$META_PORT" ]]; do DAV_PORT=$(free_port); done

python3 Scripts/metadata_fixture.py --port "$META_PORT" >"$OUT/metadata-server.log" 2>&1 &
META_PID=$!
python3 Scripts/webdav_fixture.py --root "$ROOT" --port "$DAV_PORT" >"$OUT/webdav-server.log" 2>&1 &
DAV_PID=$!
trap 'kill "$META_PID" "$DAV_PID" >/dev/null 2>&1 || true' EXIT

for _ in {1..40}; do
  if curl -sS --max-time 1 -X PROPFIND -H 'Depth: 0' "http://127.0.0.1:$DAV_PORT/dav/" >/dev/null 2>&1 \
     && curl -sS --max-time 1 -o /dev/null "http://127.0.0.1:$META_PORT/3/movie/27205?api_key=test" 2>/dev/null; then
    break
  fi
  sleep 0.25
done

META_ENV=(OPENFUSE_TMDB_API_KEY=test
  OPENFUSE_TMDB_BASE_URL="http://127.0.0.1:$META_PORT/3"
  OPENFUSE_TMDB_IMAGE_BASE="http://127.0.0.1:$META_PORT/img"
  OPENFUSE_OMDB_API_KEY=test
  OPENFUSE_OMDB_BASE_URL="http://127.0.0.1:$META_PORT/omdb")

# run NAME PATH [EXTRA ENV...]
run() {
  local name="$1" path="$2"; shift 2
  local support="$OUT/support/$name"
  rm -rf "$support"; mkdir -p "$support"
  rm -f "$OUT/$name.report.json"
  env "${META_ENV[@]}" OPENFUSE_SUPPORT_DIR="$support" \
      OPENFUSE_WEBDAV_PASSWORD=test \
      OPENFUSE_DEBUG_METADATA=1 OPENFUSE_DEBUG_MOVIE=1 "$@" \
      "$APP" --webdav-url "http://127.0.0.1:$DAV_PORT/dav/" --webdav-name Fixture \
      --webdav-user test --webdav-pass test \
      -openfuse.metadataLanguage zh-Hans \
      --webdav-browse --webdav-browse-path "$path" \
      --report "$OUT/$name.report.json" --capture-after 9 \
      --capture-window "$OUT/$name.png" --ui-after 7 --quit-after 10 \
      >"$OUT/$name.log" 2>&1 || true
  sleep 0.3
  cp "$support/Acceptance/movie.json" "$OUT/$name.movie.json" 2>/dev/null || true
  cp "$support/Acceptance/metadata.json" "$OUT/$name.metadata.json" 2>/dev/null || true
}

run single-collapsed "Movies/Inception (2010)"
run single "Movies/Inception (2010)" OPENFUSE_EXPAND_OVERVIEW=1
run versions-default "Movies/Inception Versions"
run versions-select2 "Movies/Inception Versions" OPENFUSE_SELECT_MOVIE_VERSION=2
run play "Movies/Inception Versions" OPENFUSE_SELECT_MOVIE_VERSION=2 OPENFUSE_BROWSER_PLAY_FIRST=1
run mixed "Movies/Mixed"
# No TMDB/OMDb key: exercise the Wikipedia/Wikidata non-free poster path.
run wiki-poster "Movies/Suzume (2022)" \
    OPENFUSE_TMDB_API_KEY="" OPENFUSE_OMDB_API_KEY="" \
    OPENFUSE_PUBLIC_METADATA_BASE_URL="http://127.0.0.1:$META_PORT"

python3 - "$OUT" <<'PY'
import json, os, sys

out = sys.argv[1]
errors = []

def load(name, kind, required=True):
    path = os.path.join(out, f"{name}.{kind}.json")
    if not os.path.exists(path):
        if required:
            errors.append(f"{name}: missing {kind} export")
        return {}
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError) as error:
        errors.append(f"{name}: unreadable {kind} export ({error})")
        return {}

def check(condition, message):
    print(("ok   " if condition else "FAIL ") + message)
    if not condition:
        errors.append(message)

def screenshot(name):
    path = os.path.join(out, f"{name}.png")
    check(os.path.exists(path) and os.path.getsize(path) > 1000,
          f"{name}: non-empty window screenshot")

def ratings_text(movie):
    return " | ".join(movie.get("ratings") or [])

# A · one film, one file: the whole page is the film, not a grid or a sheet.
movie = load("single", "movie")
meta = load("single", "metadata")
overview = movie.get("workOverview") or ""
check(movie.get("page") == "movie", f"single: movie detail page is visible ({movie.get('page')!r})")
check((movie.get("path") or "").endswith("Inception (2010)"), f"single: page path ({movie.get('path')!r})")
check(movie.get("workTitle") == "盗梦空间", f"single: work title ({movie.get('workTitle')!r})")
check(movie.get("workYear") == 2010, f"single: work year ({movie.get('workYear')!r})")
check(movie.get("runtimeMinutes") == 148, f"single: TMDB runtime 148 minutes ({movie.get('runtimeMinutes')!r})")
check(movie.get("releaseDate") == "2010-07-16", f"single: release date ({movie.get('releaseDate')!r})")
check({"科幻", "动作"}.issubset(set(movie.get("genres") or [])),
      f"single: Chinese genres 科幻/动作 ({movie.get('genres')!r})")
check(len(overview) > 180, f"single: long overview ({len(overview)} chars)")
check("柯布" in overview, "single: overview content comes from the fixture")
check(movie.get("workOverviewLanguage") == "zh-Hans",
      f"single: overview language ({movie.get('workOverviewLanguage')!r})")
check(movie.get("workOverviewExpanded") is True,
      f"single: OPENFUSE_EXPAND_OVERVIEW expanded the 4-line overview ({movie.get('workOverviewExpanded')!r})")

# Pixel-level check on the real screenshots: the solid poster color block must
# occupy the exact same rectangle before and after expanding the synopsis.
import subprocess
collapsed = load("single-collapsed", "movie")
poster_probe = r'''import AppKit
func box(_ path: String, _ target: (Int, Int, Int)) -> String {
    guard let fileData = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let src = NSBitmapImageRep(data: fileData),
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: src.pixelsWide, pixelsHigh: src.pixelsHigh,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32),
          let data = rep.bitmapData else { return "0,0,0,0,0" }
    let ctx = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    src.draw(in: NSRect(x: 0, y: 0, width: src.pixelsWide, height: src.pixelsHigh))
    NSGraphicsContext.restoreGraphicsState()
    let w = rep.pixelsWide, h = rep.pixelsHigh, bpp = rep.bitsPerPixel / 8
    var minX = w, minY = h, maxX = -1, maxY = -1, count = 0
    for y in 0..<h {
        for x in 0..<w {
            let p = data + y * rep.bytesPerRow + x * bpp
            let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
            if abs(r - target.0) <= 12 && abs(g - target.1) <= 12 && abs(b - target.2) <= 12 {
                minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y); count += 1
            }
        }
    }
    return "\(minX),\(minY),\(maxX),\(maxY),\(count)"
}
print(box(CommandLine.arguments[1], (0x1b, 0x3b, 0x4b)) + " " + box(CommandLine.arguments[2], (0x1b, 0x3b, 0x4b)) + " " + box(CommandLine.arguments[3], (0xc8, 0x5a, 0x8a)))
'''
probe_src = os.path.join(out, "poster-probe.swift")
probe_bin = os.path.join(out, "poster-probe")
with open(probe_src, "w") as fh:
    fh.write(poster_probe)
build = subprocess.run(["swiftc", "-O", probe_src, "-o", probe_bin], capture_output=True, text=True)
if build.returncode != 0:
    check(False, f"poster: failed to compile screenshot pixel probe ({build.stderr[:300]})")
else:
    raw = subprocess.run([probe_bin, os.path.join(out, "single-collapsed.png"),
                          os.path.join(out, "single.png"), os.path.join(out, "wiki-poster.png")],
                         capture_output=True, text=True).stdout.split()
    def rect_and_count(s):
        parts = [int(v) for v in s.split(",")]
        return parts[:4], parts[4]
    collapsed_rect, collapsed_n = rect_and_count(raw[0]) if len(raw) == 3 else ([0]*4, 0)
    expanded_rect, expanded_n = rect_and_count(raw[1]) if len(raw) == 3 else ([0]*4, 0)
    wiki_rect, wiki_n = rect_and_count(raw[2]) if len(raw) == 3 else ([0]*4, 0)
    check(not collapsed.get("workOverviewExpanded"), "poster: collapsed baseline did not auto-expand overview")
    check(collapsed_n > 100000 and collapsed_rect == expanded_rect,
          f"poster: expanding synopsis leaves poster pixels fixed ({collapsed_rect!r} -> {expanded_rect!r}, pixels={collapsed_n})")
    check(wiki_n > 100000, f"wiki-poster: rendered poster pixels visible in screenshot ({wiki_rect!r}, pixels={wiki_n})")
check(bool(movie.get("workPosterURL")),
      f"poster: movie page carries poster URL ({movie.get('workPosterURL')!r})")

# A2 · Wikipedia non-free poster without TMDB: requested and actually downloaded.
wiki_movie = load("wiki-poster", "movie")
wiki_meta = load("wiki-poster", "metadata")
check(wiki_movie.get("page") == "movie" and wiki_movie.get("workTitle") == "铃芽之旅",
      f"wiki-poster: Wikipedia fallback movie page ({wiki_movie.get('workTitle')!r})")
check((wiki_movie.get("workPosterURL") or "").endswith("/img/poster-suzume.png"),
      f"wiki-poster: non-free Wikipedia thumbnail resolved ({wiki_movie.get('workPosterURL')!r})")
check(wiki_meta.get("matchState") == "matched",
      f"wiki-poster: full match once poster is present ({wiki_meta.get('matchState')!r})")
img_cache = os.path.join(out, "support", "wiki-poster", "ImageCache")
cached_images = [os.path.getsize(os.path.join(img_cache, f)) for f in os.listdir(img_cache)
                 if os.path.isfile(os.path.join(img_cache, f))] if os.path.isdir(img_cache) else []
check(any(size > 1000 for size in cached_images),
      f"wiki-poster: poster image downloaded into ImageCache ({cached_images!r})")
screenshot("wiki-poster")
check(movie.get("versionCount") == 1, f"single: one version ({movie.get('versionCount')!r})")
check(movie.get("selectedFile") == "Inception.2010.1080p.BluRay.mkv",
      f"single: selected file ({movie.get('selectedFile')!r})")
check((movie.get("selectedPath") or "").endswith("Inception.2010.1080p.BluRay.mkv"),
      "single: selected path points at the first file")

ratings = ratings_text(movie)
check("TMDB" in ratings, f"single: TMDB rating ({ratings})")
check("IMDb" in ratings, f"single: IMDb rating ({ratings})")
check("烂番茄" in ratings, f"single: Rotten Tomatoes rating in Chinese ({ratings})")

people = movie.get("people") or []
check(len(people) >= 3, f"single: people list is populated ({len(people)})")
check(all(p.get("name") for p in people if isinstance(p, dict)), "single: every person has a name")
directors = [p for p in people if isinstance(p, dict) and p.get("role") == "导演"]
check(any(p.get("name") == "克里斯托弗·诺兰" for p in directors),
      f"single: director role is 导演 ({directors!r})")
cast = [p for p in people if isinstance(p, dict) and p.get("role") not in (None, "", "导演")]
check(len(cast) >= 2 and any(p.get("name") == "莱昂纳多·迪卡普里奥" for p in cast),
      f"single: cast roles use the character names ({cast!r})")

work = meta.get("work") or {}
check(work.get("runtimeMinutes") == 148, f"single: metadata.json carries runtime ({work.get('runtimeMinutes')!r})")
check(work.get("releaseDate") == "2010-07-16", f"single: metadata.json carries release date ({work.get('releaseDate')!r})")
check({"科幻", "动作"}.issubset(set(work.get("genres") or [])),
      f"single: metadata.json carries genres ({work.get('genres')!r})")
meta_people = work.get("people") or []
check(len(meta_people) >= 3, "single: metadata.json carries people")
check(any(p.get("profileURL") for p in meta_people if isinstance(p, dict)),
      "single: metadata.json people carry profile URLs")
screenshot("single")

# B · two cuts of the same film in one folder: one film page with two versions.
movie = load("versions-default", "movie")
check(movie.get("page") == "movie", f"versions: one film detail page, not a folder page ({movie.get('page')!r})")
check(movie.get("workTitle") == "盗梦空间", f"versions: work title ({movie.get('workTitle')!r})")
check(movie.get("versionCount") == 2, f"versions: two versions ({movie.get('versionCount')!r})")
labels = movie.get("versionLabels") or []
check(len(labels) == 2, f"versions: two version labels ({labels!r})")
check(len(labels) == 2 and "1080p" in labels[0] and "2160p" in labels[1],
      f"versions: labels keep the two resolutions ({labels!r})")
check(movie.get("selectedFile") == "Inception.2010.1080p.BluRay.mkv",
      f"versions: first version selected by default ({movie.get('selectedFile')!r})")
check((movie.get("selectedPath") or "").endswith("Inception.2010.1080p.BluRay.mkv"),
      "versions: first version path selected by default")
screenshot("versions-default")

# C · OPENFUSE_SELECT_MOVIE_VERSION=2 switches the selected file.
movie = load("versions-select2", "movie")
check(movie.get("versionCount") == 2, f"select-2: still two versions ({movie.get('versionCount')!r})")
check(movie.get("selectedFile") == "Inception.2010.2160p.WEB-DL.mkv",
      f"select-2: second version file selected ({movie.get('selectedFile')!r})")
check((movie.get("selectedPath") or "").endswith("Inception.2010.2160p.WEB-DL.mkv"),
      f"select-2: second version path selected ({movie.get('selectedPath')!r})")
check(bool(movie.get("selectedVersionTitle")),
      f"select-2: selected version title is filled ({movie.get('selectedVersionTitle')!r})")
labels = movie.get("versionLabels") or []
check(len(labels) == 2 and "2160p" in labels[1],
      f"select-2: second label still describes 2160p ({labels!r})")
screenshot("versions-select2")

# C2 · the selected version is also what really gets played.
report = load("play", "report")
remote = report.get("remotePath") or ""
check(remote.endswith("Inception.2010.2160p.WEB-DL.mkv"),
      f"play: the player opened the selected 2160p version ({remote!r})")
check("1080p" not in remote, f"play: the first version was not the one played ({remote!r})")
check(report.get("sourceKind") == "webdav", f"play: playback came from WebDAV ({report.get('sourceKind')!r})")
check((report.get("duration") or 0) > 0, f"play: the file started loading ({report.get('duration')!r})")

# D · two different films in one folder must not become the single-film page.
movie = load("mixed", "movie")
check(movie.get("page") == "movies",
      f"mixed: two different films get the per-film info page ({movie.get('page')!r})")
meta = load("mixed", "metadata")
works = [w for w in (meta.get("movieWorks") or {}).values() if isinstance(w, dict)]
check(len(works) == 2, f"mixed: metadata keeps one work per file ({len(works)})")
print("     mixed titles: " + ", ".join(sorted(str(w.get("title")) for w in works)))
screenshot("mixed")

if errors:
    print("FAIL: movie detail page")
    for message in errors:
        print("  - " + message)
    sys.exit(1)
print("PASS: movie detail page (single, two versions, selected version plays, mixed folder)")
print("captures: " + out)
PY

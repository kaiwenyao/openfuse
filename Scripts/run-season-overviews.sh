#!/bin/bash
# 0.9.15 season-overview acceptance.
#
# Drives the real app against a local WebDAV tree and a local stand-in for
# TVmaze / Wikipedia / Bangumi (`Tools/public_metadata_fixture.py`, reached
# through `OPENFUSE_PUBLIC_METADATA_BASE_URL`, which only an acceptance run
# sets). Two shows, three seasons, so the merge is checked the same way for
# all of them rather than for the show in the bug report:
#
#   示例剧 S01  3 episodes; zh list gives Chinese titles for all three and
#               Chinese summaries for E01/E02; E03 keeps the English summary
#               (field-by-field fallback) and is recorded as English
#   示例剧 S02  2 episodes, all Chinese: another season of the same show
#   无列表剧 S01  no zh list: TVmaze English throughout, recorded as English
#
# Segments (each asserts on the app's own JSON exports, not on pixels):
#   A  zh-Hans   S01  metadata + selected-episode overview + 展开简介 toggle
#   B  zh-Hans   S02  same path, other season
#   C  zh-Hans   无列表剧  English fallback with the language hint
#   D  en        S01  TVmaze English titles and summaries
#   E  cache     the resolver version is in the cache file; re-entering the
#                 same directory is served from disk (no second TVmaze search)
#   F  zh-Hant   S01  Traditional page text is kept as Traditional
#
#   Scripts/run-season-overviews.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/OpenFuse.app/Contents/MacOS/OpenFuse"
OUT="$PWD/build/season-overviews"
META_PORT=${META_PORT:-8765}
WEBDAV_PORT=${WEBDAV_PORT:-8766}
FIXTURE="Fixtures/generated/openfuse-fixture.mkv"

if [[ ! -f "$FIXTURE" ]]; then Scripts/make_fixtures.sh; fi
Scripts/build-app.sh >/dev/null
swift test --filter "WikipediaEpisodeListTests|EpisodeMetadataMergeTests" >/dev/null

rm -rf "$OUT"
mkdir -p "$OUT/root/Shows/示例剧/Season 01" "$OUT/root/Shows/示例剧/Season 02" \
         "$OUT/root/Shows/无列表剧/Season 01" "$OUT/support"
for f in "示例剧/Season 01/示例剧.S01E01.mkv" "示例剧/Season 01/示例剧.S01E02.mkv" \
         "示例剧/Season 01/示例剧.S01E03.mkv" "示例剧/Season 02/示例剧.S02E01.mkv" \
         "示例剧/Season 02/示例剧.S02E02.mkv" "无列表剧/Season 01/无列表剧.S01E01.mkv" \
         "无列表剧/Season 01/无列表剧.S01E02.mkv"; do
  cp "$FIXTURE" "$OUT/root/Shows/$f"
done

python3 Tools/public_metadata_fixture.py "$META_PORT" >/dev/null 2>"$OUT/meta.log" &
META_PID=$!
python3 Tools/webdav_fixture.py --root "$OUT/root" --port "$WEBDAV_PORT" --log "$OUT/server.log" >"$OUT/server.out" 2>&1 &
WEBDAV_PID=$!
trap 'kill "$WEBDAV_PID" "$META_PID" 2>/dev/null || true' EXIT
for _ in {1..40}; do
  if curl -sS --max-time 1 -X PROPFIND -H 'Depth: 0' "http://127.0.0.1:$WEBDAV_PORT/dav/" >/dev/null 2>&1 \
     && curl -sS --max-time 1 -o /dev/null "http://127.0.0.1:$META_PORT/" 2>/dev/null; then break; fi
  sleep 0.25
done

# run NAME LANGUAGE PATH [EXTRA ENV...]
run() {
  local name="$1" language="$2" path="$3"; shift 3
  rm -f "$OUT/support/Acceptance/metadata.json" "$OUT/support/Acceptance/season.json"
  env OPENFUSE_SUPPORT_DIR="$OUT/support" OPENFUSE_WEBDAV_PASSWORD=test \
      OPENFUSE_PUBLIC_METADATA_BASE_URL="http://127.0.0.1:$META_PORT" \
      OPENFUSE_DEBUG_METADATA=1 OPENFUSE_DEBUG_SEASON=1 "$@" \
      "$APP" --webdav-url "http://127.0.0.1:$WEBDAV_PORT/dav/" --webdav-user test --webdav-name fixture \
      -openfuse.metadataLanguage "$language" \
      --webdav-browse --webdav-browse-path "$path" --capture-window "$OUT/$name.png" \
      --ui-after 5 --quit-after 7 >"$OUT/$name.log" 2>&1 || true
  sleep 0.3
  cp "$OUT/support/Acceptance/metadata.json" "$OUT/$name.metadata.json" 2>/dev/null || true
  cp "$OUT/support/Acceptance/season.json" "$OUT/$name.season.json" 2>/dev/null || true
}

run A-zh-S01 zh-Hans "Shows/示例剧/Season 01" OPENFUSE_SELECT_EPISODE=1 OPENFUSE_EXPAND_OVERVIEW=1
run B-zh-S02 zh-Hans "Shows/示例剧/Season 02" OPENFUSE_SELECT_EPISODE=2
run C-zh-nolist zh-Hans "Shows/无列表剧/Season 01" OPENFUSE_SELECT_EPISODE=2
run D-en-S01 en "Shows/示例剧/Season 01" OPENFUSE_SELECT_EPISODE=3 OPENFUSE_EXPAND_OVERVIEW=1
SEARCHES_AFTER_D=$(grep -c "api.tvmaze.com/search/shows" "$OUT/meta.log" || true)
run E-cache-zh-S01 zh-Hans "Shows/示例剧/Season 01" OPENFUSE_SELECT_EPISODE=2
SEARCHES_AFTER_E=$(grep -c "api.tvmaze.com/search/shows" "$OUT/meta.log" || true)
run F-hant-S01 zh-Hant "Shows/示例剧/Season 01" OPENFUSE_SELECT_EPISODE=1

python3 - "$OUT" "$SEARCHES_AFTER_D" "$SEARCHES_AFTER_E" <<'PY'
import json, os, sys

out, searches_after_d, searches_after_e = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
errors = []

def load(name, kind):
    path = os.path.join(out, f"{name}.{kind}.json")
    if not os.path.exists(path):
        errors.append(f"{name}: missing {kind} export")
        return {}
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)

def check(condition, message):
    print(("ok   " if condition else "FAIL ") + message)
    if not condition:
        errors.append(message)

def episodes(meta):
    return {e["number"]: e for e in meta.get("episodes", [])}

def han(text):
    return any(0x4E00 <= ord(c) <= 0x9FFF for c in text or "")

# A · 示例剧 S01 under zh-Hans
meta = load("A-zh-S01", "metadata"); season = load("A-zh-S01", "season"); eps = episodes(meta)
check(meta.get("work", {}).get("title") == "示例剧", "A: work title")
check(len(eps) == 3, f"A: 3 episodes from TVmaze ({len(eps)})")
check(eps.get(1, {}).get("title") == "开端" and eps[1].get("titleLanguage") == "zh-Hans",
      "A: E01 Chinese title (Traditional page text converted to Hans)")
check(eps.get(1, {}).get("overviewLanguage") == "zh-Hans" and han(eps[1].get("overview")),
      "A: E01 Chinese synopsis")
check(eps.get(2, {}).get("overviewLanguage") == "zh-Hans" and han(eps[2].get("overview")), "A: E02 Chinese synopsis")
check(eps.get(3, {}).get("title") == "审判" and eps[3].get("titleLanguage") == "zh-Hans", "A: E03 Chinese title")
check(eps.get(3, {}).get("overviewLanguage") == "en" and not han(eps[3].get("overview")) and eps[3].get("overview"),
      "A: E03 keeps the English synopsis (no Chinese row summary) and is recorded as en")
check(all(e.get("stillURL") is None for e in eps.values()), "A: TVmaze stills untouched")
check(season.get("selectedFile") == "示例剧.S01E01.mkv", f"A: first card selected ({season.get('selectedFile')})")
check(season.get("episodeTitle") == "开端" and han(season.get("episodeOverview")), "A: 当前选集 shows E01's Chinese synopsis")
check(season.get("episodeOverviewLanguage") == "zh-Hans", "A: selected synopsis language recorded")
check(season.get("workOverviewExpanded") is True, f"A: 展开简介 auto-expanded the long work overview ({season.get('workOverviewExpanded')})")
check(season.get("workOverviewLength", 0) > 200, f"A: work overview is long ({season.get('workOverviewLength')})")

# B · 示例剧 S02: another season through the same path
meta = load("B-zh-S02", "metadata"); season = load("B-zh-S02", "season"); eps = episodes(meta)
check(len(eps) == 2, f"B: 2 episodes ({len(eps)})")
check(eps.get(1, {}).get("title") == "第二季首集" and eps[1].get("overviewLanguage") == "zh-Hans", "B: S02E01 Chinese")
check(eps.get(2, {}).get("title") == "第二季次集" and han(eps[2].get("overview")), "B: S02E02 Chinese, not S01's rows")
check(season.get("selectedFile") == "示例剧.S02E02.mkv" and season.get("episodeTitle") == "第二季次集",
      "B: second card selected and its synopsis follows")
check(season.get("episodeOverviewExpanded") is None, "B: short synopsis → no toggle offered")

# C · 无列表剧: English fallback, recorded as English
meta = load("C-zh-nolist", "metadata"); season = load("C-zh-nolist", "season"); eps = episodes(meta)
check(len(eps) == 2, f"C: 2 episodes ({len(eps)})")
check(eps.get(1, {}).get("title") == "Gamma 1" and eps[1].get("overviewLanguage") == "en", "C: no zh list → English title and synopsis")
check(eps.get(2, {}).get("overviewLanguage") == "en", "C: E02 English")
check(season.get("selectedFile") == "无列表剧.S01E02.mkv" and season.get("episodeOverview", "").startswith("Gamma English synopsis 2"),
      "C: selected E02 shows its English synopsis (the page hint says so)")
check(season.get("workOverviewLanguage") == "zh-Hans", f"C: the zh lead extract still localises the work overview ({season.get('workOverviewLanguage')})")

# D · English
meta = load("D-en-S01", "metadata"); season = load("D-en-S01", "season"); eps = episodes(meta)
check(eps.get(1, {}).get("title") == "Alpha 1" and eps[1].get("overviewLanguage") == "en", "D: en keeps TVmaze titles/synopses")
check(eps.get(3, {}).get("overviewLanguage") == "en", "D: E03 English")
check(season.get("selectedFile") == "示例剧.S01E03.mkv" and season.get("episodeOverview", "").startswith("Alpha English synopsis 3"),
      "D: third card selected, English synopsis")
check(season.get("workOverviewExpanded") is True, "D: the long English overview expands too")

# E · Cache: versioned, and a re-entry is served from disk
cache_dir = os.path.join(out, "support", "MetadataCache")
files = [f for f in os.listdir(cache_dir) if f.endswith(".json")] if os.path.isdir(cache_dir) else []
check(any("zh-Hans-series-示例剧-1" in f for f in files), f"E: cache entries exist ({files})")
check(bool(files) and all(json.load(open(os.path.join(cache_dir, f), encoding="utf-8")).get("resolverVersion") == 2 for f in files),
      "E: every entry carries resolverVersion 2")
check(searches_after_e == searches_after_d, f"E: re-entering S01 hit the disk cache, no new TVmaze search ({searches_after_d} → {searches_after_e})")
meta = load("E-cache-zh-S01", "metadata"); eps = episodes(meta)
check(eps.get(2, {}).get("overviewLanguage") == "zh-Hans", "E: the cached entry still carries the Chinese synopses")

# F · Traditional Chinese keeps the page's Traditional script
meta = load("F-hant-S01", "metadata"); eps = episodes(meta)
check(eps.get(1, {}).get("title") == "開端", f"F: zh-Hant keeps Traditional ({eps.get(1, {}).get('title')})")
check(eps.get(1, {}).get("overviewLanguage") == "zh-Hant", "F: recorded as zh-Hant")

for name in ("A-zh-S01", "B-zh-S02", "C-zh-nolist", "D-en-S01", "E-cache-zh-S01", "F-hant-S01"):
    if not os.path.exists(os.path.join(out, f"{name}.png")) or os.path.getsize(os.path.join(out, f"{name}.png")) == 0:
        errors.append(f"{name}: no screenshot")

if errors:
    print("FAIL: season overviews")
    for message in errors:
        print("  - " + message)
    sys.exit(1)
print("PASS: season overviews (zh merge, per-episode fallback, other season, English fallback, en, cache version, zh-Hant)")
print("captures: " + out)
PY

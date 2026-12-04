#!/usr/bin/env python3
"""Public-metadata fixture for the season-overview acceptance (0.9.15).

Stands in for TVmaze, Wikipedia and Bangumi at once with their real response
shapes. OpenFuse is pointed at it with `OPENFUSE_PUBLIC_METADATA_BASE_URL`,
which keeps each request's path and query and prefixes the original host, so
`/api.tvmaze.com/search/shows?q=...` and `/zh.wikipedia.org/w/api.php?...`
are served from one place. Nothing here is reachable from production code: the
base URL is only read from the environment.

Two shows, so the merge is exercised the same way for both:

  A  "示例剧" (zh list with per-episode summaries, 2 seasons of 3 and 2)
  B  "无列表剧" (no episode list on zh.wikipedia, 1 season of 2) → English fallback
"""
import json
import os
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, unquote

# --- TVmaze -----------------------------------------------------------------

def tvmaze_show(show_id, name, premiered, summary):
    return {
        "id": show_id, "name": name, "type": "Scripted", "language": "English", "genres": ["Drama"],
        "status": "Ended", "runtime": 60, "averageRuntime": 60, "premiered": premiered, "ended": None,
        "officialSite": None, "schedule": {"time": "", "days": []},
        "rating": {"average": 8.1}, "weight": 10, "network": None, "webChannel": None, "dvdCountry": None,
        "externals": {"tvrage": None, "thetvdb": None, "imdb": None},
        "image": {"medium": None, "original": None}, "summary": summary, "updated": 0, "_links": {"self": {"href": ""}},
    }

# A long synopsis so the season header overflows its four collapsed lines and
# the expand toggle has something to reveal.
LONG_SUMMARY_A = "<p>" + "示例剧的总简介。这是一段很长的说明，用来验证展开与收起。" * 14 + "</p>"
SHOW_A = tvmaze_show(9001, "示例剧", "2020-01-01", LONG_SUMMARY_A)
SHOW_B = tvmaze_show(9002, "无列表剧", "2021-01-01", "<p>无列表剧的总简介。</p>")

def episode(ep_id, show_id, season, number, name, summary):
    return {
        "id": ep_id, "url": "", "name": name, "season": season, "number": number, "type": "regular",
        "airdate": "2020-01-01", "airtime": "", "airstamp": "", "runtime": 60, "rating": {"average": 7.5},
        "image": {"medium": None, "original": None}, "summary": f"<p>{summary}</p>",
        "_links": {"self": {"href": ""}, "show": {"href": "", "name": ""}},
    }

SHOW_A_EPISODES = (
    [episode(n, 9001, 1, n, f"Alpha {n}", f"Alpha English synopsis {n}. A long enough sentence.") for n in (1, 2, 3)]
    + [episode(10 + n, 9001, 2, n, f"Beta {n}", f"Beta English synopsis {n}.") for n in (1, 2)]
)
SHOW_B_EPISODES = [episode(20 + n, 9002, 1, n, f"Gamma {n}", f"Gamma English synopsis {n}.") for n in (1, 2)]

# --- zh.wikipedia ------------------------------------------------------------

ZH_LIST_A = """'''示例剧集数列表'''
== 集数 ==
===第一季（2020年）===
{{Episode list
 | EpisodeNumber    = 1
 | EpisodeNumber2   = 1
 | Title            = 開端
 | AltTitle         = Alpha 1
 | ShortSummary     = 第一集的中文简介，芬奇找上里斯合作。<ref>{{cite web|url=http://x|title=T}}</ref>
}}
{{Episode list
 | EpisodeNumber    = 2
 | EpisodeNumber2   = 2
 | Title            = 鬼魂
 | AltTitle         = Alpha 2
 | ShortSummary     = 第二集的中文简介。
}}
{{Episode list
 | EpisodeNumber    = 3
 | EpisodeNumber2   = 3
 | Title            = 審判
 | AltTitle         = Alpha 3
}}
===第二季（2021年）===
{{Episode list
 | EpisodeNumber    = 4
 | EpisodeNumber2   = 1
 | Title            = 第二季首集
 | AltTitle         = Beta 1
 | ShortSummary     = 第二季第一集的中文简介。
}}
{{Episode list
 | EpisodeNumber    = 5
 | EpisodeNumber2   = 2
 | Title            = 第二季次集
 | AltTitle         = Beta 2
 | ShortSummary     = 第二季第二集的中文简介。
}}
== 参考资料 ==
"""

# The zh lead extract is long too, so with a Chinese setting the overview shown
# is Chinese AND overflows; under English the TVmaze text is shown.
ZH_EXTRACT_A = "示例剧是一部关于机器与两位搭档的电视剧，他们一起在犯罪发生之前阻止它。" * 8 + " 以上是示例剧的首段。"
ZH_EXTRACT_B = "无列表剧是一部没有中文分集列表的电视剧。"

def wiki_page(title, wikitext):
    return {"parse": {"title": title, "pageid": 1, "wikitext": {"*": wikitext}}}

def wiki_extract(title, extract):
    # No `missing` key at all: in Swift `page["missing"] == nil` must hold, and a
    # JSON null would arrive as NSNull rather than nil.
    return {"batchcomplete": "", "query": {"normalized": [], "pages": {"1": {
        "pageid": 1, "ns": 0, "title": title, "extract": extract, "thumbnail": {"source": None},
        "pageprops": {"wikibase_item": None},
    }}}}

def wiki_search(results):
    return {"batchcomplete": "", "query": {"searchinfo": {"totalhits": len(results)}, "search": results}}

# --- Bangumi ----------------------------------------------------------------

def bangumi_empty():
    return {"code": 404, "error": "Not Found"}

# --- Server -----------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        sys.stderr.write("FIXTURE %s\n" % (self.path,))
        sys.stderr.flush()

    def send_json(self, payload, status=200):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urlparse(self.path)
        parts = [p for p in parsed.path.split("/") if p]
        query = parse_qs(parsed.query)
        host = parts[0] if parts else ""
        rest = "/".join(parts[1:])

        if host == "api.tvmaze.com":
            if rest.startswith("search/shows"):
                q = (query.get("q") or [""])[0]
                for show in (SHOW_A, SHOW_B):
                    if q and show["name"].lower() in q.lower():
                        return self.send_json([{"score": 1, "show": show}])
                return self.send_json([])
            match = re.match(r"shows/(\d+)/episodes", rest)
            if match:
                return self.send_json({9001: SHOW_A_EPISODES, 9002: SHOW_B_EPISODES}.get(int(match.group(1)), []))

        if host.endswith("wikipedia.org"):
            lang = host.split(".")[0]
            action = (query.get("action") or [""])[0]
            if action == "query" and query.get("list") == ["search"]:
                srsearch = (query.get("srsearch") or [""])[0]
                # The lead-article search (summary) and the episode-list search
                # share this endpoint; a query naming a list finds the list page.
                if lang == "zh" and "示例剧" in srsearch:
                    if any(k in srsearch for k in ("列表", "episodes", "Épisodes")):
                        return self.send_json(wiki_search([{"title": "示例剧集数列表", "pageid": 1}]))
                    return self.send_json(wiki_search([{"title": "示例剧", "pageid": 1}]))
                if lang == "zh" and "无列表剧" in srsearch:
                    return self.send_json(wiki_search([{"title": "无列表剧", "pageid": 2}]))
                return self.send_json(wiki_search([]))
            if action == "parse":
                page = (query.get("page") or [""])[0]
                if page == "示例剧集数列表":
                    return self.send_json(wiki_page(page, ZH_LIST_A))
                return self.send_json(wiki_page(page, "'''" + page + "'''"), 200)
            if action == "query" and "extracts" in (query.get("prop") or [""])[0]:
                titles = (query.get("titles") or [""])[0]
                if titles == "示例剧":
                    return self.send_json(wiki_extract(titles, ZH_EXTRACT_A))
                if titles == "无列表剧":
                    return self.send_json(wiki_extract(titles, ZH_EXTRACT_B))
                return self.send_json({"batchcomplete": "", "query": {"pages": {"-1": {"missing": None}}}})
            return self.send_json({})

        if host == "api.bgm.tv":
            return self.send_json(bangumi_empty(), 404)

        if host == "www.wikidata.org":
            return self.send_json({})

        self.send_json({}, 404)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()

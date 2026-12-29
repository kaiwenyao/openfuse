#!/usr/bin/env python3
"""Local TMDB/OMDb fixture for metadata acceptance. Serves only public IDs and
fixed sample data; no WebDAV paths or credentials are accepted."""
import argparse
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

ROOT = os.path.dirname(os.path.abspath(__file__))
IMG_DIR = os.path.join(ROOT, "..", "build", "metadata-fixture", "img")

def ensure_images():
    os.makedirs(IMG_DIR, exist_ok=True)
    specs = {
        "poster-got.png": "0x23395d", "poster-aot.png": "0x5a2a1a",
        "poster-inception.png": "0x1b3b4b", "poster-suzume.png": "0xc85a8a",
        "still-got-1.png": "0x2f4f6f", "still-got-2.png": "0x405070",
        "still-got-10.png": "0x503060", "still-aot-13.png": "0x704020",
        # Movie detail page acceptance: a second film for the mixed-folder
        # check, and cast portraits for the credits block.
        "poster-interstellar.png": "0x2a3140", "still-interstellar-1.png": "0x3a4450",
        "person-nolan.png": "0x4a3b2a", "person-leo.png": "0x2f3a4a",
        "person-jgl.png": "0x3a2f4a", "person-hardy.png": "0x3a4a2f",
        "person-hathaway.png": "0x4a2f3a",
        # 0.9.9 image-loading acceptance (示例剧 · WebDAV NFO).
        "poster-sample.png": "0x3d6b4f", "still-sample-1.png": "0x6b4f3d",
        "still-sample-2.png": "0x4f3d6b",
    }
    for name, color in specs.items():
        path = os.path.join(IMG_DIR, name)
        if os.path.exists(path):
            continue
        size = "320x480" if name == "poster-suzume.png" else "320x180"
        subprocess.run([
            "ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i",
            f"color=c={color}:s={size}:d=1", "-frames:v", "1", path,
        ], check=False)

def episodes(show, season, items):
    return {
        "episodes": [
            {
                "season_number": season, "episode_number": number,
                "name": title, "overview": overview,
                "still_path": f"/{still}", "runtime": 60,
                "air_date": "2011-04-17", "vote_average": rating,
            }
            for number, title, overview, still, rating in items
        ]
    }

DATA = {
    "tv": {
        1399: {
            "id": 1399, "name": "Game of Thrones", "overview": "七大王国的贵族家族为铁王座展开争斗。",
            "first_air_date": "2011-04-17", "poster_path": "/poster-got.png",
            "backdrop_path": "/still-got-1.png", "vote_average": 8.4, "vote_count": 22000,
            "external_ids": {"imdb_id": "tt0944947"},
            "seasons": [{"season_number": 1, "name": "第 1 季", "episode_count": 10, "poster_path": "/poster-got.png"}],
        },
        9001: {
            "id": 9001, "name": "示例剧 · WebDAV NFO", "overview": "图片加载验收用的示例剧集。",
            "first_air_date": "2025-04-01", "poster_path": "/poster-sample.png",
            "backdrop_path": "/still-sample-1.png", "vote_average": 7.5, "vote_count": 12,
            "external_ids": {"imdb_id": "tt9001001"},
            "seasons": [{"season_number": 1, "name": "第 1 季", "episode_count": 2, "poster_path": "/poster-sample.png"}],
        },
        1429: {
            "id": 1429, "name": "进击的巨人", "overview": "人类与巨人的生存之战。",
            "first_air_date": "2013-04-07", "poster_path": "/poster-aot.png",
            "backdrop_path": "/still-aot-13.png", "vote_average": 8.7, "vote_count": 12000,
            "external_ids": {"imdb_id": "tt2560140"},
            "seasons": [{"season_number": 3, "name": "第 3 季", "episode_count": 22, "poster_path": "/poster-aot.png"}],
        },
    },
    "movie": {
        27205: {
            "id": 27205, "title": "盗梦空间", "original_title": "Inception",
            "overview": "多姆·柯布是一名技艺高超的窃贼，他与同伴潜入目标的梦境，窃取深藏其中的秘密。为了完成最后一次任务，柯布接受了一项几乎不可能的条件：不是窃取想法，而是把一个全新的念头植入目标的潜意识。为此他召集了老搭档亚瑟、伪装者伊姆斯、药剂师尤素福和新成员阿丽雅德妮，一层又一层地深入梦境。越往深处走，梦与现实的边界就越模糊，柯布心中关于妻子梅尔的记忆也不断浮现，威胁着整个行动。时间在每一层梦境中被成倍拉长，重力、天气与建筑都开始失控，团队必须在坠落同步之前回到现实。这是一场关于记忆、愧疚与救赎的冒险，也是一次对意识边界的极限探索。",
            "release_date": "2010-07-16", "runtime": 148,
            "genres": [{"id": 878, "name": "科幻"}, {"id": 28, "name": "动作"},
                       {"id": 9648, "name": "悬疑"}, {"id": 12, "name": "冒险"}],
            "poster_path": "/poster-inception.png",
            "backdrop_path": "/still-got-1.png", "vote_average": 8.4, "vote_count": 35000,
            "external_ids": {"imdb_id": "tt1375666"},
            "credits": {
                "cast": [
                    {"name": "莱昂纳多·迪卡普里奥", "character": "Dom Cobb",
                     "order": 0, "profile_path": "/person-leo.png"},
                    {"name": "约瑟夫·高登-莱维特", "character": "Arthur",
                     "order": 1, "profile_path": "/person-jgl.png"},
                    {"name": "汤姆·哈迪", "character": "Eames",
                     "order": 2, "profile_path": "/person-hardy.png"},
                ],
                "crew": [
                    {"name": "克里斯托弗·诺兰", "job": "Director",
                     "department": "Directing", "profile_path": "/person-nolan.png"},
                ],
            },
            "seasons": [],
        },
        157336: {
            "id": 157336, "title": "星际穿越", "original_title": "Interstellar",
            "overview": "一支探险队穿越虫洞，为人类寻找新的家园。",
            "release_date": "2014-11-05", "runtime": 169,
            "genres": [{"id": 12, "name": "冒险"}, {"id": 18, "name": "剧情"},
                       {"id": 878, "name": "科幻"}],
            "poster_path": "/poster-interstellar.png",
            "backdrop_path": "/still-interstellar-1.png", "vote_average": 8.6, "vote_count": 30000,
            "external_ids": {"imdb_id": "tt0816692"},
            "credits": {
                "cast": [
                    {"name": "马修·麦康纳", "character": "Cooper", "order": 0},
                    {"name": "安妮·海瑟薇", "character": "Brand", "order": 1,
                     "profile_path": "/person-hathaway.png"},
                ],
                "crew": [
                    {"name": "克里斯托弗·诺兰", "job": "Director", "department": "Directing"},
                ],
            },
            "seasons": [],
        },
    },
    "seasons": {
        (1399, 1): episodes("got", 1, [
            (1, "Winter Is Coming", "奈德·史塔克面临来自南方的邀请。", "still-got-1.png", 8.0),
            (2, "The Kingsroad", "奈德带着女儿们南下，琼恩前往长城。", "still-got-2.png", 8.2),
            (10, "Fire and Blood", "龙妈在火中重生，新的时代开始。", "still-got-10.png", 9.0),
        ]),
        (9001, 1): episodes("sample", 1, [
            (1, "示例第 1 集", "第一集简介。", "still-sample-1.png", 7.0),
            (2, "示例第 2 集", "第二集简介。", "still-sample-2.png", 7.1),
        ]),
        (1429, 3): episodes("aot", 3, [
            (13, "地下室", "调查兵团终于抵达地下室。", "still-aot-13.png", 8.9),
        ]),
    },
    "omdb": {
        "tt0944947": {"Title": "Game of Thrones", "imdbRating": "9.2", "Metascore": "86",
                      "Ratings": [{"Source": "Internet Movie Database", "Value": "9.2/10"},
                                  {"Source": "Rotten Tomatoes", "Value": "89%"},
                                  {"Source": "Metacritic", "Value": "86/100"}]},
        "tt2560140": {"Title": "Attack on Titan", "imdbRating": "9.0", "Metascore": "81",
                      "Ratings": [{"Source": "Internet Movie Database", "Value": "9.0/10"},
                                  {"Source": "Rotten Tomatoes", "Value": "95%"},
                                  {"Source": "Metacritic", "Value": "81/100"}]},
        "tt1375666": {"Title": "Inception", "imdbRating": "8.8", "Metascore": "74",
                      "Ratings": [{"Source": "Internet Movie Database", "Value": "8.8/10"},
                                  {"Source": "Rotten Tomatoes", "Value": "87%"},
                                  {"Source": "Metacritic", "Value": "74/100"}]},
        "tt0816692": {"Title": "Interstellar", "imdbRating": "8.7", "Metascore": "74",
                      "Ratings": [{"Source": "Internet Movie Database", "Value": "8.7/10"},
                                  {"Source": "Rotten Tomatoes", "Value": "73%"},
                                  {"Source": "Metacritic", "Value": "74/100"}]},
    },
}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_json(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urlparse(self.path)
        query = parse_qs(parsed.query)
        path = parsed.path
        if path.startswith("/img/"):
            file = os.path.join(IMG_DIR, os.path.basename(path))
            if not os.path.exists(file):
                self.send_error(404); return
            data = open(file, "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers(); self.wfile.write(data); return
        # Public Wikipedia / Wikidata stand-in for the movie-poster fallback.
        # PageImages on MediaWiki omits non-free movie posters unless the client
        # asks for pilicense=any, so this fixture does the same.
        if path == "/zh.wikipedia.org/w/api.php":
            if (query.get("list") or [""])[0] == "search":
                sr = (query.get("srsearch") or [""])[0]
                hits = [{"title": "铃芽之旅"}] if any(k in sr for k in ("Suzume", "铃芽", "鈴芽")) else []
                self.send_json({"query": {"search": hits}}); return
            if "extracts" in (query.get("prop") or [""])[0] and (query.get("titles") or [""])[0] in ("铃芽之旅", "鈴芽之旅"):
                page = {
                    "pageid": 1, "title": "铃芽之旅",
                    "extract": "《铃芽之旅》（日语：すずめの戸締まり）是由新海诚编剧兼执导的日本动画电影，于 2022 年 11 月 11 日在日本上映。讲述少女岩户铃芽追随关门师宗像草太，跨越日本各地关闭灾难之门的故事。",
                    "pageprops": {"wikibase_item": "Q110126272"},
                }
                if (query.get("pilicense") or [""])[0] == "any":
                    port = self.server.server_address[1]
                    page["thumbnail"] = {"source": f"http://127.0.0.1:{port}/img/poster-suzume.png", "width": 320, "height": 480}
                self.send_json({"batchcomplete": "", "query": {"pages": {"1": page}}}); return
            self.send_json({"query": {"pages": {"-1": {"missing": True}}}}); return
        if path == "/www.wikidata.org/wiki/Special:EntityData/Q110126272.json":
            self.send_json({"entities": {"Q110126272": {"claims": {
                "P31": [{"mainsnak": {"datavalue": {"value": {"id": "Q11424"}}}}],
                "P577": [{"mainsnak": {"datavalue": {"value": {"time": "+2022-11-11T00:00:00Z"}}}}],
            }}}})
            return
        if path == "/omdb" or path.startswith("/omdb/"):
            key = (query.get("i") or [""])[0]
            if key in DATA["omdb"]:
                self.send_json(DATA["omdb"][key])
            else:
                self.send_json({"Response": "False", "Error": "not found"}, 404)
            return
        if path.endswith("/search/tv"):
            q = (query.get("query") or [""])[0].lower()
            results = []
            for ident, show in DATA["tv"].items():
                if q in show["name"].lower() or "thrones" in q and ident == 1399 or "巨人" in q and ident == 1429 \
                        or "示例剧" in q and ident == 9001:
                    results.append({"id": ident, "name": show["name"],
                                    "first_air_date": show["first_air_date"],
                                    "overview": show["overview"], "poster_path": show["poster_path"]})
            self.send_json({"results": results}); return
        if path.endswith("/search/movie"):
            q = (query.get("query") or [""])[0].lower()
            results = []
            for ident, movie in DATA["movie"].items():
                names = [movie["title"], movie.get("original_title", "")]
                if any(q in name.lower() for name in names if name):
                    results.append({"id": ident, "title": movie["title"],
                                    "release_date": movie["release_date"],
                                    "overview": movie["overview"], "poster_path": movie["poster_path"]})
            self.send_json({"results": results}); return
        parts = [p for p in path.split("/") if p]
        if len(parts) >= 3 and parts[-2] == "season":
            try:
                tv_id = int(parts[-3]); season = int(parts[-1])
                payload = DATA["seasons"].get((tv_id, season))
            except ValueError:
                payload = None
            if payload:
                self.send_json(payload)
            else:
                self.send_json({"episodes": []})
            return
        # Standard TMDB shape: details with append_to_response=credits puts the
        # block on the detail object, but a separate credits request stays valid.
        if len(parts) >= 3 and parts[-1] == "credits" and parts[-3] in ("tv", "movie"):
            try:
                ident = int(parts[-2])
                payload = DATA[parts[-3]].get(ident, {}).get("credits")
            except ValueError:
                payload = None
            self.send_json(payload or {"cast": [], "crew": []})
            return
        if len(parts) >= 2 and parts[-2] in ("tv", "movie"):
            try:
                ident = int(parts[-1]); kind = parts[-2]
                payload = DATA[kind].get(ident)
            except ValueError:
                payload = None
            if payload:
                self.send_json(payload)
            else:
                self.send_json({}, 404)
            return
        self.send_json({}, 404)

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    ensure_images()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()

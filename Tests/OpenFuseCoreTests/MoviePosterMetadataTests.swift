import XCTest
@testable import OpenFuseData

private final class MoviePosterStubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [URL] = []
    nonisolated(unsafe) static var wikiThumbnail: String? = "https://upload.wikimedia.org/poster.jpg"
    nonisolated(unsafe) static var wikidataYear = "2022"
    nonisolated(unsafe) static var wikiTitle = "鈴芽之旅"
    nonisolated(unsafe) static var wikiExtract = "《铃芽之旅》是一部 2022 年上映的日本动画电影，讲述少女关闭灾难之门的故事。"
    nonisolated(unsafe) static var searchTitles = ["鈴芽之旅"]
    nonisolated(unsafe) static var extraPages: [String: [String: Any]] = [:]
    nonisolated(unsafe) static var sitelinks: [String: [String: String]] = [:]
    nonisolated(unsafe) static var bangumiList: [[String: Any]] = [
        [
            "id": 362577, "name": "すずめの戸締まり", "name_cn": "铃芽之旅",
            "air_date": "2022-11-11", "summary": "动画电影",
            "images": ["large": "http://lain.bgm.tv/pic/cover/l/suzume.jpg"],
        ],
    ]

    static func reset(thumbnail: String?) {
        lock.lock(); defer { lock.unlock() }
        urls = []
        wikiThumbnail = thumbnail
        wikidataYear = "2022"
        wikiTitle = "鈴芽之旅"
        wikiExtract = "《铃芽之旅》是一部 2022 年上映的日本动画电影，讲述少女关闭灾难之门的故事。"
        searchTitles = ["鈴芽之旅"]
        extraPages = [:]
        sitelinks = [:]
        bangumiList = [
            [
                "id": 362577, "name": "すずめの戸締まり", "name_cn": "铃芽之旅",
                "air_date": "2022-11-11", "summary": "动画电影",
                "images": ["large": "http://lain.bgm.tv/pic/cover/l/suzume.jpg"],
            ],
        ]
    }

    static var requested: [URL] {
        lock.lock(); defer { lock.unlock() }
        return urls
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.log(url)
        let payload = Self.response(for: url)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func log(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        urls.append(url)
    }

    private static func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func response(for url: URL) -> Data {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let item = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        if url.path.hasSuffix("/w/api.php"), item("list") == "search" {
            return json(["query": ["search": searchTitles.map { ["title": $0] }]])
        }
        if url.path.hasSuffix("/w/api.php"), item("prop").contains("extracts") {
            let requestedTitle = item("titles")
            if let override = extraPages[requestedTitle] {
                return json(["query": ["pages": ["1": override]]])
            }
            var page: [String: Any] = [
                "pageid": 1, "title": wikiTitle,
                "extract": wikiExtract,
                "pageprops": ["wikibase_item": "Q110126272"],
            ]
            if let thumb = wikiThumbnail { page["thumbnail"] = ["source": thumb] }
            return json(["query": ["pages": ["1": page]]])
        }
        if url.path.contains("Special:EntityData/") {
            var entity: [String: Any] = [
                "claims": [
                    "P31": [["mainsnak": ["datavalue": ["value": ["id": "Q11424"]]]]],
                    "P577": [["mainsnak": ["datavalue": ["value": ["time": "+\(wikidataYear)-01-01T00:00:00Z"]]]]],
                ],
            ]
            if !sitelinks.isEmpty { entity["sitelinks"] = sitelinks }
            return json(["entities": ["Q110126272": entity]])
        }
        if url.path.contains("/search/subject/") {
            return json(["list": bangumiList])
        }
        return Data("{}".utf8)
    }
}

private struct FixedPosterResolver: PublicMetadataProviding {
    var poster: String?
    var failing = false
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? { nil }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? {
        guard !failing else { return nil }
        return DirectoryWorkMetadata(
            kind: .movie, title: "铃芽之旅", year: 2022, overview: "简介",
            posterURL: poster, backdropURL: nil, tmdbRating: nil, tmdbVotes: nil,
            imdbID: nil, externalRatings: [], seasonNumbers: []
        )
    }
    func lastFailure() async -> Bool { failing }
}

final class MoviePosterMetadataTests: XCTestCase {
    private func service() -> PublicMetadataService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MoviePosterStubProtocol.self]
        return PublicMetadataService(
            language: .resolve("zh-Hans"),
            session: URLSession(configuration: config),
            baseURL: URL(string: "https://stub.local")!
        )
    }

    func testWikipediaRequestsAnyLicensePoster() async {
        MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg")

        let work = await service().movie(titleCandidates: ["Suzume", "铃芽之旅"], year: 2022)
        XCTAssertEqual(work?.posterURL, "https://upload.wikimedia.org/poster.jpg")
        let requests = MoviePosterStubProtocol.requested
        let wikiCalls = requests.filter { url in
            guard url.path.hasSuffix("/w/api.php"),
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
            return items.contains { $0.name == "prop" && ($0.value ?? "").contains("pageimages") }
        }
        let pageCall = wikiCalls.last
        let query = pageCall.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        XCTAssertEqual(query.first { $0.name == "pilicense" }?.value, "any")
        // Wikipedia supplied a poster, so Bangumi poster fallback is not needed.
        XCTAssertFalse(requests.contains { $0.path.contains("/search/subject/") })
    }

    func testBangumiCoverFallbackUsesHTTPS() async {
        MoviePosterStubProtocol.reset(thumbnail: nil)
        defer { MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg") }

        let work = await service().movie(titleCandidates: ["铃芽之旅"], year: 2022)
        XCTAssertEqual(work?.posterURL, "https://lain.bgm.tv/pic/cover/l/suzume.jpg")
    }

    func testLegacyMovieCacheWithoutPosterVersionRefreshesOnlineButSurvivesOffline() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("poster-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let path = "Movies/Suzume (2022)"
        let file = RemoteEntry(
            path: "\(path)/Suzume.2022.1080p.mkv", name: "Suzume.2022.1080p.mkv",
            url: URL(string: "http://example.test/suzume.mkv")!, isDirectory: false
        )
        let first = RemoteMetadataService(
            tmdb: nil, omdb: nil, cacheDirectory: cache,
            publicResolver: FixedPosterResolver(poster: "https://img.example/first.jpg")
        )
        _ = await first.metadata(sourceID: "src", directoryPath: path, entries: [file])
        let fileURL = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })

        // Simulate a cache written by 0.12.2 (poster lookup before pilicense=any).
        func stripPosterVersion() throws {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
            var value = try XCTUnwrap(json["value"] as? [String: Any])
            var work = try XCTUnwrap(value["work"] as? [String: Any])
            work.removeValue(forKey: "posterVersion")
            value["work"] = work
            if var works = value["movieWorks"] as? [String: [String: Any]] {
                for key in works.keys { works[key]?.removeValue(forKey: "posterVersion") }
                value["movieWorks"] = works
            }
            json["value"] = value
            try JSONSerialization.data(withJSONObject: json).write(to: fileURL)
        }
        try stripPosterVersion()

        let offline = RemoteMetadataService(
            tmdb: nil, omdb: nil, cacheDirectory: cache,
            publicResolver: FixedPosterResolver(poster: nil, failing: true)
        )
        let offlineResult = await offline.metadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(offlineResult?.work.posterURL, "https://img.example/first.jpg", "offline keeps the old cached work")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "old cache file is not deleted")

        try stripPosterVersion()
        let online = RemoteMetadataService(
            tmdb: nil, omdb: nil, cacheDirectory: cache,
            publicResolver: FixedPosterResolver(poster: "https://img.example/fixed.jpg")
        )
        let refreshed = await online.metadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(refreshed?.work.posterURL, "https://img.example/fixed.jpg")
        XCTAssertEqual(refreshed?.work.posterVersion, 2)
        let freshOnly = await online.freshMetadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(freshOnly?.work.posterURL, "https://img.example/fixed.jpg", "new cache is served from disk again")

        // Caches written by 0.13.x (posterVersion 1, wrong Bangumi covers) must also refresh.
        func setPosterVersion(_ v: Int) throws {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
            var value = try XCTUnwrap(json["value"] as? [String: Any])
            var work = try XCTUnwrap(value["work"] as? [String: Any])
            work["posterVersion"] = v
            value["work"] = work
            json["value"] = value
            try JSONSerialization.data(withJSONObject: json).write(to: fileURL)
        }
        try setPosterVersion(1)
        let offlineV1 = RemoteMetadataService(
            tmdb: nil, omdb: nil, cacheDirectory: cache,
            publicResolver: FixedPosterResolver(poster: nil, failing: true)
        )
        let offlineV1Result = await offlineV1.metadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(offlineV1Result?.work.posterURL, "https://img.example/fixed.jpg", "offline keeps posterVersion 1 cache too")
        try setPosterVersion(1)
        let onlineV2 = RemoteMetadataService(
            tmdb: nil, omdb: nil, cacheDirectory: cache,
            publicResolver: FixedPosterResolver(poster: "https://img.example/v2.jpg")
        )
        let refreshedV2 = await onlineV2.metadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(refreshedV2?.work.posterURL, "https://img.example/v2.jpg")
        XCTAssertEqual(refreshedV2?.work.posterVersion, 2)
    }

    // MARK: - Poster fallback validation

    private let iceMerchants: [String: Any] = [
        "id": 415356, "name": "Ice Merchants", "name_cn": "冰商",
        "air_date": "2022-05-24",
        "images": ["large": "http://lain.bgm.tv/pic/cover/l/93/93/415356_C72E8.jpg"],
    ]

    private func stubRanDongNoWikiThumb() {
        MoviePosterStubProtocol.reset(thumbnail: nil)
        MoviePosterStubProtocol.wikiTitle = "燃冬"
        MoviePosterStubProtocol.wikidataYear = "2023"
        MoviePosterStubProtocol.wikiExtract = "《燃冬》（英语：The Breaking Ice）是一部2023年中国大陆爱情片，由陈哲艺执导，周冬雨、刘昊然和屈楚萧主演。"
        MoviePosterStubProtocol.searchTitles = ["燃冬"]
    }

    func testUnrelatedBangumiCoverIsRejected() async {
        stubRanDongNoWikiThumb()
        MoviePosterStubProtocol.bangumiList = [iceMerchants]
        defer { MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg") }

        let work = await service().movie(titleCandidates: ["The Breaking Ice"], year: 2023)
        XCTAssertEqual(work?.title, "燃冬")
        XCTAssertEqual(work?.year, 2023)
        XCTAssertNil(work?.posterURL, "Ice Merchants cover must never be attached to 燃冬")
        XCTAssertTrue(MoviePosterStubProtocol.requested.contains { $0.path.contains("/search/subject/") }, "Bangumi fallback was reached and rejected by validation")
    }

    func testBangumiCoverPicksMatchingTitleAndYearFromList() async {
        stubRanDongNoWikiThumb()
        let right: [String: Any] = [
            "id": 999, "name": "The Breaking Ice", "name_cn": "燃冬",
            "air_date": "2023-08-22",
            "images": ["large": "http://lain.bgm.tv/pic/cover/right.jpg"],
        ]
        MoviePosterStubProtocol.bangumiList = [iceMerchants, right]
        defer { MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg") }

        let work = await service().movie(titleCandidates: ["The Breaking Ice"], year: 2023)
        XCTAssertEqual(work?.posterURL, "https://lain.bgm.tv/pic/cover/right.jpg")

        // Same title but a year far off must also be rejected.
        MoviePosterStubProtocol.bangumiList = [[
            "id": 998, "name": "燃冬", "name_cn": "燃冬", "air_date": "1999-01-01",
            "images": ["large": "http://lain.bgm.tv/pic/cover/wrong-year.jpg"],
        ]]
        let wrongYear = await PublicMetadataService(
            language: .resolve("zh-Hans"),
            session: URLSession(configuration: {
                let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [MoviePosterStubProtocol.self]; return c
            }()),
            baseURL: URL(string: "https://stub.local")!
        ).movie(titleCandidates: ["The Breaking Ice 燃冬"], year: 2023)
        XCTAssertNotEqual(wrongYear?.posterURL, "https://lain.bgm.tv/pic/cover/wrong-year.jpg")
    }

    func testMoviePosterFallsBackToLinkedWikipediaArticleBeforeBangumi() async {
        stubRanDongNoWikiThumb()
        MoviePosterStubProtocol.sitelinks = ["enwiki": ["title": "The Breaking Ice"]]
        MoviePosterStubProtocol.extraPages = [
            "The Breaking Ice": [
                "pageid": 74742258, "title": "The Breaking Ice",
                "extract": "The Breaking Ice is a 2023 romantic drama film.",
                "pageprops": ["wikibase_item": "Q110126272"],
                "thumbnail": ["source": "https://upload.wikimedia.org/wikipedia/en/b/bf/The_Breaking_Ice.jpg"],
            ],
        ]
        defer { MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg") }

        let work = await service().movie(titleCandidates: ["The Breaking Ice"], year: 2023)
        XCTAssertEqual(work?.title, "燃冬")
        XCTAssertEqual(work?.posterURL, "https://upload.wikimedia.org/wikipedia/en/b/bf/The_Breaking_Ice.jpg")
        XCTAssertFalse(MoviePosterStubProtocol.requested.contains { $0.path.contains("/search/subject/") })
    }

    func testWikipediaSearchSkipsIrrelevantFirstHit() async {
        stubRanDongNoWikiThumb()
        MoviePosterStubProtocol.searchTitles = ["全球最高電影票房收入列表", "燃冬"]
        MoviePosterStubProtocol.wikiThumbnail = "https://upload.wikimedia.org/right-randong.jpg"
        MoviePosterStubProtocol.extraPages = [
            "全球最高電影票房收入列表": [
                "pageid": 2, "title": "全球最高電影票房收入列表",
                "extract": "电影通过多种渠道产生收入。",
                "pageprops": ["wikibase_item": "Q123"],
                "thumbnail": ["source": "https://upload.wikimedia.org/gone-with-the-wind.jpg"],
            ],
        ]
        defer { MoviePosterStubProtocol.reset(thumbnail: "https://upload.wikimedia.org/poster.jpg") }

        let work = await service().movie(titleCandidates: ["The Breaking Ice"], year: 2023)
        XCTAssertEqual(work?.title, "燃冬")
        XCTAssertEqual(work?.posterURL, "https://upload.wikimedia.org/right-randong.jpg")
    }

    /// Real Wikipedia + Wikidata + Bangumi lookup for the exact movie whose
    /// cover used to be Ice Merchants. Skipped unless OPENFUSE_LIVE_METADATA=1.
    func testLiveTheBreakingIcePosterIsTheMovie() async throws {
        guard ProcessInfo.processInfo.environment["OPENFUSE_LIVE_METADATA"] == "1" else {
            throw XCTSkip("set OPENFUSE_LIVE_METADATA=1 to query Wikipedia, Wikidata and Bangumi")
        }
        let work = await PublicMetadataService(language: .resolve("zh-Hans"))
            .movie(titleCandidates: ["The Breaking Ice"], year: 2023)
        XCTAssertEqual(work?.title, "燃冬")
        let poster = work?.posterURL ?? ""
        XCTAssertTrue(poster.contains("The_Breaking_Ice") || poster.contains("upload.wikimedia.org"), "unexpected poster: \(poster)")
        XCTAssertFalse(poster.contains("lain.bgm.tv"), "must not use unrelated Bangumi cover: \(poster)")
    }
}

import XCTest
@testable import OpenFuseData

private final class MoviePosterStubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [URL] = []
    nonisolated(unsafe) static var wikiThumbnail: String? = "https://upload.wikimedia.org/poster.jpg"

    static func reset(thumbnail: String?) {
        lock.lock(); defer { lock.unlock() }
        urls = []
        wikiThumbnail = thumbnail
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

    private static func response(for url: URL) -> Data {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let item = { (name: String) in items.first { $0.name == name }?.value ?? "" }
        if url.path.hasSuffix("/w/api.php"), item("list") == "search" {
            return Data(#"{"query":{"search":[{"title":"鈴芽之旅"}]}}"#.utf8)
        }
        if url.path.hasSuffix("/w/api.php"), item("prop").contains("extracts") {
            var page: [String: Any] = [
                "pageid": 1, "title": "鈴芽之旅",
                "extract": "《铃芽之旅》是一部 2022 年上映的日本动画电影，讲述少女关闭灾难之门的故事。",
                "pageprops": ["wikibase_item": "Q110126272"],
            ]
            if let thumb = wikiThumbnail { page["thumbnail"] = ["source": thumb] }
            return (try? JSONSerialization.data(withJSONObject: ["query": ["pages": ["1": page]]])) ?? Data()
        }
        if url.path.contains("Special:EntityData/") {
            return Data(#"{"entities":{"Q110126272":{"claims":{"P31":[{"mainsnak":{"datavalue":{"value":{"id":"Q11424"}}}}],"P577":[{"mainsnak":{"datavalue":{"value":{"time":"+2022-11-11T00:00:00Z"}}}}]}}}}"#.utf8)
        }
        if url.path.contains("/search/subject/") {
            return Data(#"{"list":[{"id":362577,"name":"すずめの戸締まり","name_cn":"铃芽之旅","summary":"动画电影","images":{"large":"http://lain.bgm.tv/pic/cover/l/suzume.jpg"}}]}"#.utf8)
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
        let wikiCalls = requests.filter { $0.path.hasSuffix("/w/api.php") }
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
        XCTAssertEqual(refreshed?.work.posterVersion, 1)
        let freshOnly = await online.freshMetadata(sourceID: "src", directoryPath: path, entries: [file])
        XCTAssertEqual(freshOnly?.work.posterURL, "https://img.example/fixed.jpg", "new cache is served from disk again")
    }
}

import XCTest
@testable import OpenFuseData

private struct EmptyResolver: PublicMetadataProviding {
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? { nil }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? { nil }
    func lastFailure() async -> Bool { false }
}

private struct FailingResolver: PublicMetadataProviding {
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? { nil }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? { nil }
    func lastFailure() async -> Bool { true }
}

private struct PartialResolver: PublicMetadataProviding {
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? {
        (DirectoryWorkMetadata(kind: .series, title: "Partial", year: nil, overview: nil, posterURL: nil,
                               backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
                               externalRatings: [], seasonNumbers: [], ratingLabels: []), [])
    }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? { nil }
    func lastFailure() async -> Bool { false }
}

private struct PerMovieResolver: PublicMetadataProviding {    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? { nil }
    func lastFailure() async -> Bool { false }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? {
        guard let title = titleCandidates.first else { return nil }
        return DirectoryWorkMetadata(
            kind: .movie, title: "Matched \(title)", year: year,
            overview: "Overview \(title)", posterURL: nil, backdropURL: nil,
            tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
            externalRatings: [], seasonNumbers: [], ratingLabels: []
        )
    }
}

private struct PosterResolver: PublicMetadataProviding {
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? {
        (DirectoryWorkMetadata(kind: .series, title: "Matched Show", year: 2010, overview: "Remote overview",
                               posterURL: "https://img.example/matched.jpg", backdropURL: nil, tmdbRating: nil,
                               tmdbVotes: nil, imdbID: nil, externalRatings: [], seasonNumbers: [], ratingLabels: []), [])
    }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? { nil }
    func lastFailure() async -> Bool { false }
}

/// Same JSON shape as the service's private envelope, so a test can seed a
/// cache file exactly the way 0.9.8 wrote one.
private struct SeededEnvelope: Codable {
    var savedAt: Date
    var value: DirectoryMetadata
}

final class RemoteMetadataFallbackTests: XCTestCase {
    private func seriesCacheKey(sourceID: String, directoryPath: String, fileName: String) -> String {
        let parsed = VideoNaming.parse(fileName: fileName, parentFolder: directoryPath)
        let title = parsed.showTitle?.isEmpty == false ? parsed.showTitle! : VideoNaming.showName(parentFolder: directoryPath)
        let season = parsed.season ?? VideoNaming.seasonNumber(fromFolder: (directoryPath as NSString).lastPathComponent)
        let clean = title.replacingOccurrences(of: #"[^A-Za-z0-9\u4e00-\u9fa5]+"#, with: "-", options: .regularExpression)
        return "\(sourceID)-\(MetadataLanguage.current().identifier)-series-\(clean)-\(season ?? 0)"
    }

    private func seedFailureEntry(directory: URL, key: String) throws {
        let work = DirectoryWorkMetadata(kind: .series, title: "Offline Show", year: 2010, overview: nil, posterURL: nil,
                                         backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
                                         externalRatings: [], seasonNumbers: [], ratingLabels: nil)
        let value = DirectoryMetadata(work: work, episodes: [], sourceLabel: "本地资料", updatedAt: Date(),
                                      movieWorks: nil, matchState: "networkFailure", matchNote: "网络不可用，显示本地资料")
        let data = try JSONEncoder.openFuse.encode(SeededEnvelope(savedAt: Date(), value: value))
        try data.write(to: directory.appendingPathComponent(key + ".json"), options: .atomic)
    }

    private func temp() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("of-meta-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func entry(_ name: String) -> RemoteEntry {
        RemoteEntry(
            path: "Shows/Season 01/\(name)",
            name: name,
            url: URL(string: "http://example.test/\(name)")!,
            isDirectory: false,
            size: 100,
            contentType: "video/x-matroska",
            modifiedAt: nil
        )
    }

    func testNFOParserReadsPlot() {
        let xml = "<tvshow><title>Xyzzy Local Show</title><year>2099</year><plot>Only the local NFO plot.</plot></tvshow>"
        let parsed = NFOReader.parse(data: Data(xml.utf8), baseURL: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(parsed?.title, "Xyzzy Local Show")
        XCTAssertEqual(parsed?.overview, "Only the local NFO plot.")
    }

    func testNFOIsReturnedWithoutTMDBOrResolver() async {
        let nfo = NFOMetadata(title: "NFO 剧名", year: 2013, overview: "NFO 简介", posterURL: nil)
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: EmptyResolver())
        let metadata = await service.metadata(
            sourceID: "src",
            directoryPath: "Attack on Titan (2013)/Season 01",
            entries: [entry("Shingeki no Kyojin - S01E01.mkv")],
            nfo: nfo
        )
        XCTAssertEqual(metadata?.work.title, "NFO 剧名")
        XCTAssertEqual(metadata?.work.year, 2013)
        XCTAssertEqual(metadata?.work.overview, "NFO 简介")
        XCTAssertEqual(metadata?.sourceLabel, "本地资料")
    }

    func testNoCandidatesIsDistinguished() async {
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: EmptyResolver())
        let metadata = await service.metadata(sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")])
        XCTAssertEqual(metadata?.matchState, "noCandidates")
        XCTAssertEqual(metadata?.matchNote, "未找到公开候选，显示本地资料")
    }

    func testNetworkFailureIsDistinguished() async {
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: FailingResolver())
        let metadata = await service.metadata(sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")])
        XCTAssertEqual(metadata?.matchState, "networkFailure")
    }

    func testNetworkFailureIsNotPersisted() async {
        let cache = temp()
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: FailingResolver())
        _ = await service.metadata(sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")])
        let files = (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
        XCTAssertTrue(files.isEmpty, "an offline result must not become the 24 h answer: \(files)")
    }

    func testStaleFailureEntryFromOlderBuildIsIgnored() async throws {
        let cache = temp()
        let directoryPath = "Shows/Show/Season 01"
        let key = seriesCacheKey(sourceID: "src", directoryPath: directoryPath, fileName: "Show - S01E01.mkv")
        try seedFailureEntry(directory: cache, key: key)
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: PosterResolver())
        let cachedBefore = await service.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertNil(cachedBefore, "a persisted networkFailure must not be served")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.appendingPathComponent(key + ".json").path))

        let metadata = await service.metadata(
            sourceID: "src", directoryPath: directoryPath, entries: [entry("Show - S01E01.mkv")]
        )
        XCTAssertEqual(metadata?.work.title, "Matched Show")
        XCTAssertEqual(metadata?.matchState, "matched")
        let cachedAfter = await service.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertEqual(cachedAfter?.work.posterURL, "https://img.example/matched.jpg")
    }

    func testDirectoryPosterIsOnlyALastResort() async {
        let directoryPoster = "http://dav.example/dav/Shows/Show/poster.jpg"
        let partial = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: PartialResolver())
        let withoutRemotePoster = await partial.metadata(
            sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")],
            directoryPosterURL: directoryPoster
        )
        XCTAssertEqual(withoutRemotePoster?.work.posterURL, directoryPoster)

        let matched = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: PosterResolver())
        let withRemotePoster = await matched.metadata(
            sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")],
            directoryPosterURL: directoryPoster
        )
        XCTAssertEqual(withRemotePoster?.work.posterURL, "https://img.example/matched.jpg")
    }

    func testNFOPosterRelativeToRemoteBaseBecomesRemoteURL() {
        let xml = "<tvshow><title>Show</title><poster>poster.jpg</poster></tvshow>"
        let remote = NFOReader.parse(data: Data(xml.utf8), baseURL: URL(string: "https://example.test/dav/Show/")!)
        XCTAssertEqual(remote?.posterURL?.absoluteString, "https://example.test/dav/Show/poster.jpg")
        XCTAssertEqual(remote?.posterReference, "poster.jpg")
        XCTAssertNil(remote?.posterPath)

        let local = temp()
        let missing = NFOReader.parse(data: Data(xml.utf8), baseURL: local)
        XCTAssertNil(missing?.posterURL)
        XCTAssertNil(missing?.posterPath, "a local folder without the picture still has no poster")

        let present = local.appendingPathComponent("poster.jpg")
        try? Data([0xFF, 0xD8]).write(to: present)
        let found = NFOReader.parse(data: Data(xml.utf8), baseURL: local)
        XCTAssertEqual(found?.posterPath, present.path)
        XCTAssertNil(found?.posterURL)
    }

    func testPartialMatchIsDistinguished() async {
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: PartialResolver())
        let metadata = await service.metadata(sourceID: "src", directoryPath: "Shows/Season 01", entries: [entry("Show - S01E01.mkv")])
        XCTAssertEqual(metadata?.matchState, "partial")
        XCTAssertEqual(metadata?.matchNote, "匹配成功，部分字段缺失")
    }

    func testManualMatchWinsOverNFO() async {
        let nfo = NFOMetadata(title: "NFO 剧名", year: 2013, overview: "NFO 简介", posterURL: nil)
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: EmptyResolver())
        let metadata = await service.metadata(
            sourceID: "src",
            directoryPath: "Shows/Season 01",
            entries: [entry("Show - S01E01.mkv")],
            nfo: nfo,
            matchTitle: "Manual Match",
            matchYear: 2014
        )
        XCTAssertEqual(metadata?.work.title, "Manual Match")
        XCTAssertEqual(metadata?.work.year, 2014)
    }

    func testEveryMovieGetsItsOwnWork() async {
        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: temp(), publicResolver: PerMovieResolver())
        let entries = [entry("Inception.2010.mkv"), entry("Interstellar.2014.mkv")]
        let metadata = await service.metadata(
            sourceID: "src",
            directoryPath: "Movies",
            entries: entries
        )
        XCTAssertEqual(metadata?.movieWorks?.count, 2)
        XCTAssertEqual(metadata?.movieWorks?["Shows/Season 01/Inception.2010.mkv"]?.title, "Matched Inception")
        XCTAssertEqual(metadata?.movieWorks?["Shows/Season 01/Interstellar.2014.mkv"]?.title, "Matched Interstellar")
    }

    /// A cache file from 0.9.14 (no resolver version) held a season without
    /// per-episode summaries in the user's language. On first read after the
    /// upgrade it is dropped and the directory re-resolved, instead of serving
    /// the old text for up to 24 hours.
    func testCacheWithoutResolverVersionIsReResolved() async throws {
        let cache = temp()
        let directoryPath = "Shows/Show/Season 01"
        let key = seriesCacheKey(sourceID: "src", directoryPath: directoryPath, fileName: "Show - S01E01.mkv")
        let oldWork = DirectoryWorkMetadata(kind: .series, title: "Old Show", year: 2010, overview: "old", posterURL: nil,
                                           backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
                                           externalRatings: [], seasonNumbers: [1], ratingLabels: nil)
        let oldValue = DirectoryMetadata(work: oldWork, episodes: [], sourceLabel: "TVmaze / Wikipedia", updatedAt: Date(),
                                         movieWorks: nil, matchState: "matched", matchNote: "TVmaze / Wikipedia")
        let oldFile = cache.appendingPathComponent(key + ".json")
        try JSONEncoder.openFuse.encode(SeededEnvelope(savedAt: Date(), value: oldValue)).write(to: oldFile)

        let service = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: PosterResolver())
        let stale = await service.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertNil(stale, "a pre-version entry must not be served")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path), "and is removed")

        let fresh = await service.metadata(sourceID: "src", directoryPath: directoryPath, entries: [entry("Show - S01E01.mkv")])
        XCTAssertEqual(fresh?.work.title, "Matched Show")
        // The new entry carries the current version and is served again.
        let again = await service.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertEqual(again?.work.title, "Matched Show")
        let raw = try String(contentsOf: oldFile, encoding: .utf8)
        XCTAssertTrue(raw.contains("resolverVersion"), "\(raw)")
    }
}

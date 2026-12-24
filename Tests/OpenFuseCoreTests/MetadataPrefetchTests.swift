import XCTest
@testable import OpenFuseData

/// A public source that counts what it is asked and can be switched off.
private actor CountingResolver: PublicMetadataProviding {
    private(set) var seriesQueries: [(title: String, season: Int?)] = []
    private(set) var movieQueries: [String] = []
    private var isDown = false
    private var knowsNothing = false

    func setDown(_ value: Bool) { isDown = value }
    func setKnowsNothing(_ value: Bool) { knowsNothing = value }
    var queryCount: Int { seriesQueries.count + movieQueries.count }

    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? {
        seriesQueries.append((titleCandidates.first ?? "", season))
        guard !isDown, !knowsNothing, let title = titleCandidates.first, !title.contains("Unknown") else { return nil }
        let number = season ?? 1
        let episodes = (1...3).map {
            DirectoryEpisodeMetadata(season: number, number: $0, title: "第\($0)集名", overview: "简介 \(number)-\($0)",
                                     stillURL: nil, runtime: 0, rating: nil)
        }
        return (Self.work(.series, "\(title) 中文", "\(title) 第\(number)季简介"), episodes)
    }

    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? {
        movieQueries.append(titleCandidates.first ?? "")
        guard !isDown, !knowsNothing, let title = titleCandidates.first, !title.contains("Unknown") else { return nil }
        return Self.work(.movie, "\(title) 中文", "\(title) 简介")
    }

    func lastFailure() async -> Bool { isDown }

    private static func work(_ kind: LibraryKind, _ title: String, _ overview: String) -> DirectoryWorkMetadata {
        DirectoryWorkMetadata(kind: kind, title: title, year: 2020, overview: overview, posterURL: "https://img.example/a.jpg",
                              backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil, externalRatings: [],
                              seasonNumbers: [], ratingLabels: [])
    }
}

/// An in-memory WebDAV server.
private actor FakeServer: RemoteDirectoryReading {
    private var files: [String: String]
    private var errors: [String: WebDAVError] = [:]
    private(set) var listed: [String] = []
    private(set) var read: [String] = []

    init(_ files: [String: String]) { self.files = files }

    func fail(_ path: String, with error: WebDAVError?) { errors[path] = error }
    func add(_ path: String, _ text: String = "") { files[path] = text }
    func resetCounts() { listed = []; read = [] }

    func listDirectory(_ path: String) async throws -> [RemoteEntry] {
        listed.append(path)
        if let error = errors[path] ?? errors["*"] { throw error }
        let prefix = path.isEmpty ? "" : path + "/"
        var names: [String: Bool] = [:]
        for file in files.keys where file.hasPrefix(prefix) {
            let parts = file.dropFirst(prefix.count).split(separator: "/")
            names[String(parts[0])] = parts.count > 1
        }
        return names.sorted { $0.key < $1.key }.map { name, isDirectory in
            RemoteEntry(path: prefix + name, name: name, url: remoteURL(for: prefix + name, isDirectory: isDirectory),
                        isDirectory: isDirectory, size: 10, modifiedAt: Date(timeIntervalSince1970: 1_000))
        }
    }

    func readFile(_ path: String) async throws -> Data {
        read.append(path)
        guard let text = files[path] else { throw WebDAVError.notFound }
        return Data(text.utf8)
    }

    nonisolated func remoteURL(for path: String, isDirectory: Bool) -> URL {
        URL(string: "http://nas.test/dav/")!.appendingPathComponent(path)
    }
}

private actor Recorder<Value: Sendable> {
    private(set) var values: [Value] = []
    func add(_ value: Value) { values.append(value) }
}

final class MetadataPrefetchTests: XCTestCase {
    private let source = WebDAVSource(id: "src", name: "NAS", baseURL: URL(string: "http://nas.test/dav")!, username: "u")
    private let language = MetadataLanguage.current().identifier
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("of-prefetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func service(_ resolver: CountingResolver) -> RemoteMetadataService {
        RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: directory.appendingPathComponent("cache"), publicResolver: resolver)
    }

    private func list(_ server: FakeServer, _ snapshot: SourceIndexSnapshot = .init()) async throws -> SourceIndexSnapshot {
        try await SourceIndexer.list(snapshot, reader: server, spacing: 0, retryDelays: [])
    }

    private func pass(_ server: FakeServer, _ service: RemoteMetadataService, _ library: LibraryStore,
                      correction: @escaping @Sendable (String) async -> MetadataPrefetchPass.Correction = { _ in .init() }) -> MetadataPrefetchPass {
        var pass = MetadataPrefetchPass(
            resolver: DirectoryMetadataResolver(service: service, reader: server, sourceID: source.id),
            library: library, sourceKind: "webdav", correction: correction
        )
        pass.runner.roundDelays = []
        return pass
    }

    private let library = [
        "Shows/Alpha/Season 01/Alpha - S01E01.mkv": "", "Shows/Alpha/Season 01/Alpha - S01E02.mkv": "",
        "Shows/Alpha/Season 02/S02E01.mkv": "",
        "Movies/First (2019).mkv": "", "Movies/Second (2020).mkv": "", "Movies/Unknown Film.mkv": "",
    ]

    // MARK: - Whole pass

    func testPassFillsLibraryAndSurvivesRestartOffline() async throws {
        let server = FakeServer(library)
        let resolver = CountingResolver()
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        let read = await server.read
        XCTAssertEqual(read, [], "no video may be opened")
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))

        let result = try await pass(server, service(resolver), store).run(snapshot: snapshot) { _ in }
        XCTAssertEqual(result, MetadataPrefetchProgress(total: 4, matched: 3, unmatched: 1))

        // A new process, with every site down.
        await resolver.setDown(true)
        let reopened = try LibraryStore(directory: directory)
        let metadata = try reopened.workMetadata(language: language)
        let works = try reopened.works().map { work in metadata[work.id].map(work.applying) ?? work }
        let show = try XCTUnwrap(works.first { $0.kind == .series })
        XCTAssertEqual(show.title, "Alpha 中文")
        XCTAssertEqual(show.overview, "Alpha 第1季简介", "season 1 describes the show")
        XCTAssertEqual(show.poster, "remote:https://img.example/a.jpg")
        XCTAssertEqual(works.filter { $0.kind == .movie }.compactMap(\.overview).sorted(), ["First 简介", "Second 简介"])
        let group = LibraryGroup(id: show.id, key: show.mergeKey, primary: show, works: [show])
        let episodes = try LibraryAggregation.mergedEpisodes(group: group, store: reopened, metadataLanguage: language)
        XCTAssertEqual(episodes.map(\.title), ["第1集名", "第2集名", "第1集名"])
        XCTAssertEqual(episodes.map(\.overview), ["简介 1-1", "简介 1-2", "简介 2-1"])

        // Opening the folder uses the same entry, without asking the server.
        await server.resetCounts()
        let entries = try await server.listDirectory("Shows/Alpha/Season 01")
        await server.resetCounts()
        let opened = await DirectoryMetadataResolver(service: service(resolver), reader: server, sourceID: source.id)
            .metadata(path: "Shows/Alpha/Season 01", entries: entries)
        XCTAssertEqual(opened?.episode(season: 1, number: 2)?.overview, "简介 1-2")
        let requests = await server.listed + server.read
        XCTAssertEqual(requests, [])
    }

    func testFolderOfBareNumbersIsOneShow() async throws {
        let server = FakeServer(["狂飙/01.mp4": "", "狂飙/02.mp4": "", "狂飙/花絮.mp4": "", "电影/300.mkv": "", "电影/1917.mkv": ""])
        let resolver = CountingResolver()
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))
        let metadata = service(resolver)
        _ = try await pass(server, metadata, store).run(snapshot: snapshot) { _ in }
        let shows = await resolver.seriesQueries
        XCTAssertEqual(shows.map(\.title), ["狂飙"])
        XCTAssertEqual(shows.map(\.season), [1])
        let works = try store.works()
        let show = try XCTUnwrap(works.first { $0.kind == .series })
        XCTAssertEqual(works.filter { $0.kind == .movie }.count, 3)
        XCTAssertEqual(try store.workMetadata(language: language)[show.id]?.overview, "狂飙 第1季简介")
        XCTAssertEqual(Set(try store.episodeMetadata(workID: show.id, language: language).values.map(\.title)), ["第1集名", "第2集名"])

        // The folder page and the player find the same entry, asking nobody.
        let before = await resolver.queryCount
        let entries = try await server.listDirectory("狂飙").filter { $0.name != "花絮.mp4" }
        let opened = await DirectoryMetadataResolver(service: metadata, reader: server, sourceID: source.id)
            .metadata(path: "狂飙", entries: entries)
        XCTAssertEqual(opened?.episode(season: 1, number: 2)?.title, "第2集名")
        let played = await metadata.cachedMetadata(sourceID: source.id, directoryPath: "狂飙", fileName: "02.mp4")
        XCTAssertEqual(played?.episode(season: 1, number: 2)?.title, "第2集名")
        let film = await metadata.cachedMetadata(sourceID: source.id, directoryPath: "电影", fileName: "300.mkv")
        XCTAssertEqual(film?.work.kind, .movie)
        let after = await resolver.queryCount
        XCTAssertEqual(after, before)
    }

    func testSecondPassAsksNothingAndNewFileCostsOneLookup() async throws {
        let server = FakeServer(library)
        let resolver = CountingResolver()
        let store = try LibraryStore(directory: directory)
        let metadata = service(resolver)
        _ = try await pass(server, metadata, store).run(snapshot: try await list(server)) { _ in }
        let first = await resolver.queryCount
        XCTAssertEqual(first, 5)
        _ = try await pass(server, metadata, store).run(snapshot: try await list(server)) { _ in }
        let second = await resolver.queryCount
        XCTAssertEqual(second, first, "matches and misses are both cached")
        await server.add("Movies/Third.mkv")
        _ = try await pass(server, metadata, store).run(snapshot: try await list(server)) { _ in }
        let third = await resolver.queryCount
        XCTAssertEqual(third, first + 1)
    }

    func testOutageIsNotStoredAndRetriedWork() async throws {
        let server = FakeServer(library)
        let resolver = CountingResolver()
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        await resolver.setDown(true)
        let failed = try await pass(server, service(resolver), store).run(snapshot: snapshot) { _ in }
        XCTAssertEqual(failed.failed, 4)
        XCTAssertEqual(failed.done, 0)
        await resolver.setDown(false)
        let retried = try await pass(server, service(resolver), store).run(snapshot: snapshot) { _ in }
        XCTAssertEqual(retried.matched, 3)
    }

    func testStaleEntryIsKeptWhenARefreshFindsNothing() async throws {
        let resolver = CountingResolver()
        let metadata = service(resolver)
        let entries = [RemoteEntry(path: "M/First.mkv", name: "First.mkv", url: source.baseURL, isDirectory: false)]
        _ = await metadata.metadata(sourceID: "src", directoryPath: "M", entries: entries)
        await resolver.setKnowsNothing(true)
        let refreshed = await metadata.metadata(sourceID: "src", directoryPath: "M", entries: entries, refresh: .force)
        XCTAssertEqual(refreshed?.work(for: "M/First.mkv").overview, "First 简介")
        let asked = await resolver.queryCount
        XCTAssertEqual(asked, 2)
    }

    func testManualMatchWinsAndIsNotOverwritten() async throws {
        let server = FakeServer(library)
        let resolver = CountingResolver()
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))
        let folder = "Shows/Alpha/Season 01"
        // Chosen while the pass was already looking the folder up.
        let asked = Recorder<String>()
        _ = try await pass(server, service(resolver), store, correction: { path in
            guard path == folder else { return .init() }
            await asked.add(path)
            return await asked.values.count == 1 ? .init() : .init(title: "Chosen")
        }).run(snapshot: snapshot) { _ in }
        let titles = try store.workMetadata(language: language).values.map(\.title)
        XCTAssertTrue(titles.contains("Chosen"))
        XCTAssertFalse(titles.contains("Alpha 中文"))
    }

    // MARK: - Listing

    func testListingResumesFromCheckpointAndSkipsBrokenFolder() async throws {
        let server = FakeServer(library)
        await server.fail("Shows/Alpha/Season 02", with: .httpStatus(500))
        let done = try await list(server)
        XCTAssertEqual(done.failedPaths, ["Shows/Alpha/Season 02"])
        XCTAssertNotNil(done.directories["Movies"])

        var interrupted = done
        interrupted.pending = [.init(path: "Movies", depth: 1), .init(path: "Shows/Alpha/Season 02", depth: 3)]
        interrupted.listedAt = nil
        interrupted.failedPaths = []
        await server.fail("Shows/Alpha/Season 02", with: nil)
        await server.resetCounts()
        let resumed = try await list(server, interrupted)
        let listed = await server.listed
        XCTAssertEqual(listed, ["Shows/Alpha/Season 02"], "folders already read are not listed again")
        XCTAssertTrue(resumed.isListed)
    }

    func testUnreachableServerKeepsWhatWasListed() async throws {
        let server = FakeServer(library)
        await server.fail("*", with: .network("offline"))
        do {
            _ = try await list(server)
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? SourceIndexError, .unavailable) }
        await server.fail("*", with: .unauthorized)
        do {
            _ = try await list(server)
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? SourceIndexError, .unauthorized) }
    }

    func testNFOIsReadOnceAndWinsOverPublicData() async throws {
        let nfo = "<tvshow><title>我的标题</title><plot>我的简介</plot></tvshow>"
        let server = FakeServer(library.merging(["Shows/Alpha/tvshow.nfo": nfo]) { $1 })
        let store = try LibraryStore(directory: directory)
        var snapshot = try await list(server)
        snapshot.restartListing()
        snapshot = try await list(server, snapshot)
        let read = await server.read
        XCTAssertEqual(read, ["Shows/Alpha/tvshow.nfo"])
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))
        _ = try await pass(server, service(CountingResolver()), store).run(snapshot: snapshot) { _ in }
        let show = try XCTUnwrap(store.works().first { $0.kind == .series })
        let shown = try show.applying(XCTUnwrap(store.workMetadata(language: language)[show.id]))
        XCTAssertEqual(shown.title, "我的标题")
        XCTAssertEqual(shown.overview, "我的简介")
        let readAfter = await server.read
        XCTAssertEqual(readAfter.count, 1, "the pass reuses the file read while listing")
    }

    func testLightIndexKeepsWhatTheFullScanFound() async throws {
        let server = FakeServer(library)
        let snapshot = try await list(server)
        let known = ["Movies/First (2019).mkv": KnownRemoteFile(resolution: "1080p", dynamicRange: "HDR10", contentKey: "k")]
        let index = SourceIndexer.library(from: snapshot, source: source, reader: server, known: known,
                                           rejectedPaths: ["Movies/Second (2020).mkv"])
        let store = try LibraryStore(directory: directory)
        try store.replace(source: index)
        XCTAssertFalse(index.works.contains { $0.title.contains("Second") })
        XCTAssertEqual(try store.knownRemoteFiles(kind: "webdav", sourceID: "src")["Movies/First (2019).mkv"]?.resolution, "1080p")
    }

    func testSnapshotStoreRoundTripAndSchedule() {
        let store = SourceIndexStore(directory: directory.appendingPathComponent("index"))
        XCTAssertNil(store.load(sourceID: "a"))
        let snapshot = SourceIndexSnapshot()
        XCTAssertTrue(store.state(sourceID: "a").needsPass(language: "zh-Hans"))
        store.update(sourceID: "a") { $0.completedAt["zh-Hans"] = Date() }
        let state = store.state(sourceID: "a")
        XCTAssertFalse(state.needsPass(language: "zh-Hans"))
        XCTAssertTrue(state.needsPass(language: "en"))
        XCTAssertTrue(state.needsPass(language: "zh-Hans", now: Date().addingTimeInterval(25 * 3600)))
        store.save(snapshot, sourceID: "a")
        XCTAssertEqual(store.load(sourceID: "a")?.pending, snapshot.pending)
        store.remove(sourceID: "a")
        XCTAssertNil(store.load(sourceID: "a"))
        XCTAssertEqual(store.state(sourceID: "a"), SourceIndexState())
    }

    func testFilmBesideEpisodesKeepsItsOwnDetails() async throws {
        let server = FakeServer(["Show/Show S01E01.mkv": "", "Show/The Film.mkv": ""])
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))
        let metadata = service(CountingResolver())
        _ = try await pass(server, metadata, store).run(snapshot: snapshot) { _ in }
        let entries = try await server.listDirectory("Show")
        let resolver = DirectoryMetadataResolver(service: metadata, reader: server, sourceID: "src")
        let resolved = await resolver.metadata(path: "Show", entries: entries)
        let opened = try XCTUnwrap(resolved)
        MetadataPrefetchPass.save(opened, directory: "Show", entries: entries, library: store, sourceID: "src", language: language)
        XCTAssertEqual(try Set(store.workMetadata(language: language).values.map(\.title)), ["Show 中文", "The Film 中文"])
    }

    func testChineseEpisodeNamesAreOneShow() async throws {
        let server = FakeServer(["庆余年/庆余年 第1季 第1集.mkv": "", "庆余年/庆余年 第1季 第2集.mkv": "",
                                 "甲/第二季/甲 第2季 第1集.mkv": ""])
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        try store.replace(source: SourceIndexer.library(from: snapshot, source: source, reader: server))
        let result = try await pass(server, service(CountingResolver()), store).run(snapshot: snapshot) { _ in }
        XCTAssertEqual(result, MetadataPrefetchProgress(total: 2, matched: 2))
        XCTAssertEqual(try Set(store.workMetadata(language: language).values.map(\.title)), ["庆余年 中文", "甲 中文"])
        for (folder, season) in ["第十季": 10, "第十二季": 12, "第12季": 12, "第２季": 2, "第１２季": 12, "第十十季": nil, "Season ２": nil] as [String: Int?] {
            XCTAssertEqual(VideoNaming.seasonNumber(fromFolder: folder), season, folder)
        }
        XCTAssertEqual(VideoNaming.showName(parentFolder: "甲/第二季"), "甲")
    }

    // MARK: - Library rows

    func testDownloadedDetailsSurviveRescanAndGoWithTheSource() async throws {
        let server = FakeServer(library)
        let store = try LibraryStore(directory: directory)
        let snapshot = try await list(server)
        let index = SourceIndexer.library(from: snapshot, source: source, reader: server)
        try store.replace(source: index)
        _ = try await pass(server, service(CountingResolver()), store).run(snapshot: snapshot) { _ in }
        try store.replace(source: index)
        XCTAssertEqual(try store.workMetadata(language: language).count, 3)
        XCTAssertEqual(try store.workMetadata(language: "xx").count, 0, "another language has its own")
        var smaller = index
        smaller.works.removeAll { $0.kind == .movie }
        try store.replace(source: smaller)
        XCTAssertEqual(try store.workMetadata(language: language).count, 1)
        try store.removeSource(kind: "webdav", sourceID: "src")
        XCTAssertEqual(try store.workMetadata(language: language).count, 0)
    }

    func testDownloadedTitleDoesNotChangeGrouping() {
        let work = LibraryWork(id: "w", kind: .series, title: "Alpha", sortTitle: "Alpha", year: nil, overview: nil, poster: "file:/p.jpg",
                               sourceKind: "webdav", sourceID: "s", serverID: nil, seasonCount: 1, episodeCount: 1, addedAt: Date())
        let shown = work.applying(LibraryItemMetadata(title: "甲", overview: "o", poster: "https://x/y.jpg"))
        XCTAssertEqual(shown.title, "甲")
        XCTAssertEqual(shown.mergeKey, work.mergeKey)
        XCTAssertEqual(shown.poster, "file:/p.jpg")
    }

    func testRemovingASourceLeavesOtherCacheFiles() async throws {
        let metadata = service(CountingResolver())
        let entries = [RemoteEntry(path: "M/First.mkv", name: "First.mkv", url: source.baseURL, isDirectory: false)]
        for id in ["one", "two"] { _ = await metadata.metadata(sourceID: id, directoryPath: "M", entries: entries) }
        await metadata.removeSource(sourceID: "one")
        let one = await metadata.cachedMetadata(sourceID: "one", directoryPath: "M", fileName: "First.mkv")
        let two = await metadata.cachedMetadata(sourceID: "two", directoryPath: "M", fileName: "First.mkv")
        XCTAssertNil(one)
        XCTAssertNotNil(two)
    }

    // MARK: - Planner and queue

    func testPlannerGroupsSeasonsAndSkipsUnsearchableNames() {
        let plan = MetadataPrefetchPlanner.plan(directories: [
            "Shows/Alpha/Season 02": ["Shows/Alpha/Season 02/S02E01.mkv"],
            "Shows/Alpha/Season 01": ["Shows/Alpha/Season 01/Alpha S01E01.mkv"],
            "Movies/a": ["Movies/a/Film (2020) 1080p.mkv"], "Movies/b": ["Movies/b/Film.2020.2160p.mkv"],
            "Course": ["Course/01.mp4", "Course/02.mp4", "Course/第3集.mp4"],
            "300": ["300/300.mkv"], "下载": ["下载/01.mp4", "下载/02.mp4", "下载/第3集.mp4"],
        ])
        XCTAssertEqual(plan.jobs.map(\.key), ["series|alpha", "series|course", "movie|300", "movie|film|2020"])
        XCTAssertEqual(plan.jobs[0].units.map(\.directory), ["Shows/Alpha/Season 01", "Shows/Alpha/Season 02"])
        XCTAssertEqual(plan.jobs[3].units.count, 2)
        XCTAssertEqual(plan.unsearchable, 3)
    }

    func testPlannerSeparatesShowsThatShareAFolder() {
        let mixed = MetadataPrefetchPlanner.units(directory: "Downloads", paths: ["Downloads/Alpha.S01E01.mkv", "Downloads/Beta.S01E01.mkv"])
        XCTAssertEqual(Set(mixed.compactMap(\.unit.matchTitle)), ["Alpha", "Beta"])
        let single = MetadataPrefetchPlanner.units(directory: "Alpha", paths: ["Alpha/Alpha.S01E01.mkv", "Alpha/Alpha.2019.S01E02.mkv"])
        XCTAssertEqual(single.count, 1)
        XCTAssertNil(single[0].unit.matchTitle)
    }

    private func jobs(_ count: Int) -> [MetadataPrefetchJob] {
        (0..<count).map { MetadataPrefetchJob(key: "\($0)", units: [MetadataPrefetchUnit(directory: "\($0)", paths: [])]) }
    }

    func testRunnerStopsAskingDuringAnOutageAndFinishesNextRound() async throws {
        var runner = MetadataPrefetchRunner()
        runner.roundDelays = [0.01]
        let calls = Recorder<String>()
        let result = try await runner.run(jobs: jobs(40), resolve: { unit in
            await calls.add(unit.directory)
            return await calls.values.count <= 7 ? .failed : .matched
        }, progress: { _ in })
        XCTAssertEqual(result, MetadataPrefetchProgress(total: 40, matched: 40))
        let count = await calls.values.count
        XCTAssertEqual(count, 47)
    }

    func testRunnerStopsPromptlyWhenCancelled() async throws {
        let calls = Recorder<String>()
        let work = jobs(100)
        let task = Task {
            try await MetadataPrefetchRunner().run(jobs: work, resolve: { unit in
                await calls.add(unit.directory)
                try? await Task.sleep(nanoseconds: 20_000_000)
                return .matched
            }, progress: { _ in })
        }
        try await Task.sleep(nanoseconds: 70_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        let count = await calls.values.count
        XCTAssertLessThan(count, 30)
    }

    // MARK: - Backoff

    func testHostGateSpacingAndBackoff() {
        var gate = MetadataHostGate()
        let now = Date()
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now), .go)
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now), .wait(MetadataHostGate.backgroundSpacing))
        XCTAssertEqual(gate.admit(host: "a", isBackground: false, now: now), .go, "an opened page does not queue")
        XCTAssertEqual(gate.admit(host: "b", isBackground: true, now: now), .go)

        gate.failed(host: "a", throttled: false, retryAfter: nil, now: now)
        XCTAssertEqual(gate.admit(host: "a", isBackground: false, now: now), .go, "one failure is not an outage")
        gate.failed(host: "a", throttled: false, retryAfter: nil, now: now)
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now), .refuse)
        XCTAssertEqual(gate.admit(host: "a", isBackground: false, now: now), .go, "an opened page still tries")
        gate.failed(host: "a", throttled: false, retryAfter: nil, now: now)
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now.addingTimeInterval(40)), .refuse)
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now.addingTimeInterval(50)), .wait(10))
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now.addingTimeInterval(61)), .go)

        gate.failed(host: "a", throttled: false, retryAfter: nil, now: now)
        gate.failed(host: "b", throttled: true, retryAfter: 120, now: now)
        gate.forgetOutages()
        XCTAssertEqual(gate.admit(host: "a", isBackground: true, now: now.addingTimeInterval(70)), .go)
        XCTAssertEqual(gate.admit(host: "b", isBackground: false, now: now.addingTimeInterval(100)), .refuse, "Retry-After is obeyed")
        XCTAssertEqual(MetadataHostGate.retryAfter(" 30 "), 30)
        XCTAssertNil(MetadataHostGate.retryAfter("Wed, 21 Oct 2026 07:28:00 GMT"))
    }

    // MARK: - Names

    func testEpisodeNumberAtStartOfFileNameUsesTheShowFolder() {
        let path = "Shows/Alpha (2019)/Season 01/S01E02.mkv"
        let parsed = MediaNameParser.parse(fileURL: URL(fileURLWithPath: "/" + path), relativePath: path)
        XCTAssertEqual(parsed.kind, .series)
        XCTAssertEqual(parsed.showTitle, "Alpha")
        XCTAssertEqual(parsed.episode, 2)
    }
}

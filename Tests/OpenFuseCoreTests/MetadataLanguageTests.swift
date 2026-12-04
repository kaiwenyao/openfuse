import XCTest
@testable import OpenFuseData

/// Answers every directory with the same matched series, so a cache file is
/// written without any network access.
private struct TitledResolver: PublicMetadataProviding {
    func series(titleCandidates: [String], year: Int?, season: Int?) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? {
        (DirectoryWorkMetadata(kind: .series, title: "Matched Show", year: 2010, overview: "Remote overview",
                               posterURL: nil, backdropURL: nil, tmdbRating: nil, tmdbVotes: nil, imdbID: nil,
                               externalRatings: [], seasonNumbers: [], ratingLabels: []), [])
    }
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? { nil }
    func lastFailure() async -> Bool { false }
}

final class MetadataLanguageTests: XCTestCase {
    private let suiteName = "openfuse.tests.metadata-language.\(UUID().uuidString)"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private var systemIdentifier: String {
        MetadataLanguage.resolve(Locale.preferredLanguages.first ?? "en").identifier
    }

    private func temp() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("of-lang-\(UUID().uuidString)", isDirectory: true)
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

    private func containsHanCharacter(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    // MARK: - resolve

    func testSimplifiedAndTraditionalAreDistinct() {
        let hans = MetadataLanguage.resolve("zh-Hans")
        let hant = MetadataLanguage.resolve("zh-Hant")
        XCTAssertEqual(hans.identifier, "zh-Hans")
        XCTAssertEqual(hant.identifier, "zh-Hant")
        XCTAssertEqual(hans.tmdb, "zh-CN")
        XCTAssertEqual(hant.tmdb, "zh-TW")
        XCTAssertEqual(hant.convert("进击的巨人"), "進擊的巨人")
        XCTAssertEqual(hant.convertToHans("進擊的巨人"), "进击的巨人")
    }

    func testRegionalChineseVariants() {
        XCTAssertEqual(MetadataLanguage.resolve("zh-TW").identifier, "zh-Hant")
        XCTAssertEqual(MetadataLanguage.resolve("zh-HK").identifier, "zh-Hant")
        XCTAssertEqual(MetadataLanguage.resolve("zh-SG").identifier, "zh-Hans")
        XCTAssertEqual(MetadataLanguage.resolve("zh-CN").identifier, "zh-Hans")
    }

    func testNonEnglishLanguage() {
        let ja = MetadataLanguage.resolve("ja-JP")
        XCTAssertEqual(ja.identifier, "ja")
        XCTAssertEqual(ja.wikipedia.first, "ja")
        XCTAssertEqual(ja.tmdb, "ja-JP")
    }

    func testFieldFallbackKeepsLocalizedTitle() {
        let hans = MetadataLanguage.resolve("zh-Hans")
        XCTAssertEqual(hans.localized("进击的巨人", english: "Attack on Titan"), "进击的巨人")
        XCTAssertNil(hans.localized(nil, english: nil))
    }

    // MARK: - Settings › 影视资料

    func testUnsetSettingFollowsSystem() {
        XCTAssertNil(defaults.string(forKey: MetadataLanguage.settingsKey))
        XCTAssertEqual(MetadataLanguage.current(defaults: defaults).identifier, systemIdentifier)
    }

    func testSystemSettingFollowsSystem() {
        defaults.set(MetadataLanguage.systemIdentifier, forKey: MetadataLanguage.settingsKey)
        XCTAssertEqual(MetadataLanguage.current(defaults: defaults).identifier, systemIdentifier)
    }

    func testSimplifiedChineseSetting() {
        defaults.set("zh-Hans", forKey: MetadataLanguage.settingsKey)
        let language = MetadataLanguage.current(defaults: defaults)
        XCTAssertEqual(language.identifier, "zh-Hans")
        XCTAssertEqual(language.wikipedia, ["zh", "en"])
        XCTAssertEqual(language.tmdb, "zh-CN")
        XCTAssertTrue(language.isChinese)
        XCTAssertFalse(language.isTraditionalChinese)
    }

    func testTraditionalChineseSetting() {
        defaults.set("zh-Hant", forKey: MetadataLanguage.settingsKey)
        let language = MetadataLanguage.current(defaults: defaults)
        XCTAssertTrue(language.isTraditionalChinese)
        XCTAssertTrue(language.isChinese)
    }

    func testJapaneseSetting() {
        defaults.set("ja", forKey: MetadataLanguage.settingsKey)
        let language = MetadataLanguage.current(defaults: defaults)
        XCTAssertEqual(language.identifier, "ja")
        XCTAssertEqual(language.tmdb, "ja-JP")
    }

    func testUnknownSettingFallsBackToSystem() {
        defaults.set("klingon", forKey: MetadataLanguage.settingsKey)
        XCTAssertEqual(MetadataLanguage.current(defaults: defaults).identifier, systemIdentifier)
    }

    func testDisplayName() {
        XCTAssertEqual(MetadataLanguage.displayName(for: "zh-Hans"), "简体中文")
        XCTAssertEqual(MetadataLanguage.displayName(for: "zh-Hant"), "繁體中文")
        XCTAssertEqual(MetadataLanguage.displayName(for: "en"), "English")
        XCTAssertEqual(MetadataLanguage.displayName(for: "ja"), "日本語")
        XCTAssertEqual(MetadataLanguage.displayName(for: "ko"), "한국어")
        XCTAssertEqual(MetadataLanguage.displayName(for: "fr"), "Français")
        XCTAssertEqual(MetadataLanguage.displayName(for: "de"), "Deutsch")
        XCTAssertEqual(MetadataLanguage.displayName(for: "es"), "Español")
        XCTAssertEqual(MetadataLanguage.displayName(for: "zh"), "中文")
        XCTAssertEqual(MetadataLanguage.displayName(for: "klingon"), "klingon")
        XCTAssertEqual(MetadataLanguage.displayName(for: "ga-IE"), "ga-IE")
    }

    func testEverySelectableLanguageHasALabelAndResolves() {
        XCTAssertEqual(MetadataLanguage.selectableIdentifiers.count, 8)
        for identifier in MetadataLanguage.selectableIdentifiers {
            XCTAssertNotEqual(MetadataLanguage.displayName(for: identifier), identifier, "\(identifier) needs a menu label")
            XCTAssertEqual(MetadataLanguage.resolve(identifier).identifier, identifier)
        }
    }

    // MARK: - Recorded language

    /// zh.wikipedia answers "zh" but serves the Hans/Hant variant asked for,
    /// so an extract in the effective language is recorded as that language.
    func testRecordedLanguageKeepsTheEffectiveIdentifierForItsOwnVariant() {
        let hans = MetadataLanguage.resolve("zh-Hans")
        XCTAssertEqual(hans.recordedLanguage("zh"), "zh-Hans")
        XCTAssertEqual(hans.recordedLanguage("zh-Hans"), "zh-Hans")
        XCTAssertEqual(hans.recordedLanguage("en"), "en")
        XCTAssertEqual(MetadataLanguage.resolve("zh-Hant").recordedLanguage("zh"), "zh-Hant")
        XCTAssertEqual(MetadataLanguage.resolve("en").recordedLanguage("en"), "en")
        XCTAssertEqual(MetadataLanguage.resolve("ja").recordedLanguage("ja"), "ja")
        XCTAssertEqual(MetadataLanguage.resolve("ko").recordedLanguage("ko"), "ko")
    }

    /// Caches written before `recordedLanguage` hold a bare "zh" for a Chinese
    /// extract; the Settings hint must treat it as the user's Chinese, not as
    /// a foreign language.
    func testRecordedLanguageMatchesByBaseCode() {
        let hans = MetadataLanguage.resolve("zh-Hans")
        XCTAssertTrue(hans.matchesRecordedLanguage("zh"))
        XCTAssertTrue(hans.matchesRecordedLanguage("zh-Hans"))
        XCTAssertFalse(hans.matchesRecordedLanguage("en"))
        XCTAssertTrue(MetadataLanguage.resolve("en").matchesRecordedLanguage("en"))
        XCTAssertFalse(MetadataLanguage.resolve("en").matchesRecordedLanguage("zh"))
        XCTAssertFalse(MetadataLanguage.resolve("ja").matchesRecordedLanguage("zh"))
    }

    // MARK: - Disk cache

    func testDiskCacheIsSeparatedByLanguage() async throws {
        let cache = temp()
        let entries = [entry("Show - S01E01.mkv")]
        let directoryPath = "Shows/Season 01"

        let hans = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: TitledResolver(), language: .resolve("zh-Hans"))
        let chinese = await hans.metadata(sourceID: "src", directoryPath: directoryPath, entries: entries)
        XCTAssertEqual(chinese?.work.title, "Matched Show")

        let english = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: TitledResolver(), language: .resolve("en"))
        _ = await english.metadata(sourceID: "src", directoryPath: directoryPath, entries: entries)

        let files = (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
        XCTAssertEqual(files.count, 2, "each language writes its own entry: \(files)")
        XCTAssertTrue(files.contains { $0.contains("-zh-Hans-series-") }, "\(files)")
        XCTAssertTrue(files.contains { $0.contains("-en-series-") }, "\(files)")
    }

    func testCachedMetadataOnlyReadsTheServiceLanguage() async throws {
        let cache = temp()
        let directoryPath = "Shows/Season 01"
        let hans = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: TitledResolver(), language: .resolve("zh-Hans"))
        _ = await hans.metadata(sourceID: "src", directoryPath: directoryPath, entries: [entry("Show - S01E01.mkv")])

        let english = RemoteMetadataService(tmdb: nil, omdb: nil, cacheDirectory: cache, publicResolver: TitledResolver(), language: .resolve("en"))
        let found = await english.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertNil(found, "an English service must not serve the Simplified Chinese entry")
        let own = await hans.cachedMetadata(sourceID: "src", directoryPath: directoryPath)
        XCTAssertEqual(own?.work.title, "Matched Show")
    }

    // MARK: - Live sources

    /// Real Wikipedia/Bangumi round trip. Skipped unless `OPENFUSE_LIVE_METADATA=1`,
    /// so the default `swift test` run never depends on the network.
    func testLiveSeriesLookupPerLanguage() async throws {
        guard ProcessInfo.processInfo.environment["OPENFUSE_LIVE_METADATA"] == "1" else {
            throw XCTSkip("set OPENFUSE_LIVE_METADATA=1 to query Wikipedia and Bangumi")
        }
        let chinese = PublicMetadataService(language: .resolve("zh-Hans"))
        let hans = await chinese.series(titleCandidates: ["Yosuga no Sora"], year: 2010, season: 1)
        XCTAssertEqual(hans?.work.title, "缘之空")
        XCTAssertEqual(hans?.work.overviewLanguage, "zh-Hans")
        XCTAssertTrue(containsHanCharacter(hans?.work.overview), "\(hans?.work.overview ?? "")")

        let english = PublicMetadataService(language: .resolve("en"))
        let en = await english.series(titleCandidates: ["Yosuga no Sora"], year: 2010, season: 1)
        XCTAssertEqual(en?.work.title, "Yosuga no Sora")
        XCTAssertEqual(en?.work.overviewLanguage, "en")

        // zh.wikipedia has the article but Bangumi has no Chinese summary for
        // it: the extract must still be recorded as zh-Hans, not as the bare
        // "zh" code that would make the page hint at a language mismatch.
        let chernobyl = await chinese.series(titleCandidates: ["Chernobyl"], year: 2019, season: 1)
        XCTAssertEqual(chernobyl?.work.overviewLanguage, "zh-Hans")
        XCTAssertTrue(containsHanCharacter(chernobyl?.work.overview), "\(chernobyl?.work.overview ?? "")")
    }

    /// Real TVmaze + zh.wikipedia + Bangumi round trip for a show whose Chinese
    /// Wikipedia page carries per-episode summaries. Skipped unless
    /// `OPENFUSE_LIVE_METADATA=1`.
    func testLiveEpisodeSummariesPerLanguage() async throws {
        guard ProcessInfo.processInfo.environment["OPENFUSE_LIVE_METADATA"] == "1" else {
            throw XCTSkip("set OPENFUSE_LIVE_METADATA=1 to query TVmaze, Wikipedia and Bangumi")
        }
        // Season 1: zh.wikipedia has 23 Chinese summaries; Bangumi's `desc` is English
        // and must not be shown as Chinese.
        let chinese = PublicMetadataService(language: .resolve("zh-Hans"))
        let season1 = await chinese.series(titleCandidates: ["Person of Interest"], year: 2011, season: 1)
        XCTAssertEqual(season1?.work.title, "疑犯追踪")
        XCTAssertEqual(season1?.episodes.count, 23)
        let first = try XCTUnwrap(season1?.episodes.first)
        XCTAssertEqual(first.number, 1)
        XCTAssertEqual(first.title, "重要关系人", "zh.wikipedia title, converted to Hans")
        XCTAssertEqual(first.titleLanguage, "zh-Hans")
        XCTAssertTrue(containsHanCharacter(first.overview), "\(first.overview ?? "")")
        XCTAssertEqual(first.overviewLanguage, "zh-Hans")
        XCTAssertTrue(first.stillURL?.contains("tvmaze") == true, "TVmaze still kept")
        for episode in season1?.episodes ?? [] {
            XCTAssertEqual(episode.overviewLanguage, "zh-Hans", "S01E\(episode.number) lost its Chinese synopsis")
            XCTAssertTrue(containsHanCharacter(episode.overview), "S01E\(episode.number)")
        }
        // Another season of the same show goes through the same path (not a
        // season-1 special case).
        let season2 = await chinese.series(titleCandidates: ["Person of Interest"], year: 2011, season: 2)
        XCTAssertEqual(season2?.episodes.count, 22)
        XCTAssertEqual(season2?.episodes.first?.overviewLanguage, "zh-Hans")
        XCTAssertTrue(containsHanCharacter(season2?.episodes.first?.overview))

        // English: the TVmaze listing as before, untouched by the Chinese page.
        let english = PublicMetadataService(language: .resolve("en"))
        let en = await english.series(titleCandidates: ["Person of Interest"], year: 2011, season: 1)
        XCTAssertEqual(en?.episodes.count, 23)
        XCTAssertEqual(en?.episodes.first?.title, "Pilot")
        XCTAssertEqual(en?.episodes.first?.overviewLanguage, "en")
        XCTAssertTrue(en?.episodes.first?.overview?.hasPrefix("John Reese is a former CIA operative") == true)

        // Korean: no Korean episode list on Wikipedia, so every episode keeps
        // the English synopsis and is recorded as English (the page hint says so).
        let korean = PublicMetadataService(language: .resolve("ko"))
        let ko = await korean.series(titleCandidates: ["Person of Interest"], year: 2011, season: 1)
        XCTAssertEqual(ko?.episodes.count, 23)
        XCTAssertEqual(ko?.episodes.first?.overviewLanguage, "en")
        XCTAssertEqual(ko?.episodes.first?.title, "Pilot")

        // Japanese: Bangumi supplies Japanese titles and the Japanese `desc`
        // (its trailing staff list removed), for the anime path.
        let japanese = PublicMetadataService(language: .resolve("ja"))
        let ja = await japanese.series(titleCandidates: ["Yosuga no Sora"], year: 2010, season: 1)
        XCTAssertEqual(ja?.episodes.first?.titleLanguage, "ja")
        XCTAssertEqual(ja?.episodes.first?.overviewLanguage, "ja")
        XCTAssertTrue(ja?.episodes.first?.overview?.contains("シナリオ") == false, "staff list removed")
    }
}

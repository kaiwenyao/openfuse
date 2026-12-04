import XCTest
@testable import OpenFuseData

/// The per-episode merge is the same for every show: TVmaze supplies the
/// numbering, a Wikipedia list in the user's language and a Bangumi entry fill
/// in what they have, and each field falls back on its own.
final class EpisodeMetadataMergeTests: XCTestCase {
    private func base(_ numbers: Int...) -> [DirectoryEpisodeMetadata] {
        numbers.map {
            DirectoryEpisodeMetadata(
                season: 1, number: $0, title: "English \($0)", overview: "English synopsis \($0).",
                stillURL: nil, runtime: 0, rating: nil, titleLanguage: "en", overviewLanguage: "en"
            )
        }
    }

    private let hans = MetadataLanguage.resolve("zh-Hans")

    // MARK: - Titles and synopses in the user's language win, field by field

    func testChineseWikiRowsReplaceTitleAndSynopsis() {
        let rows = [
            WikipediaEpisode(season: 1, number: 1, title: "重要關係人", originalTitle: "English 1", summary: "芬奇找上里斯合作。"),
            WikipediaEpisode(season: 1, number: 2, title: "鬼魂", originalTitle: "English 2", summary: nil),
        ]
        let merged = PublicMetadataService.mergeEpisodes(
            base: base(1, 2, 3), localized: rows, localizedLanguage: "zh-Hans", bangumi: [:], language: hans
        )
        XCTAssertEqual(merged[0].title, "重要关系人", "Traditional page text is converted to the user's script")
        XCTAssertEqual(merged[0].titleLanguage, "zh-Hans")
        XCTAssertEqual(merged[0].overview, "芬奇找上里斯合作。")
        XCTAssertEqual(merged[0].overviewLanguage, "zh-Hans")
        // Title translated, synopsis not: the English synopsis stays and is marked.
        XCTAssertEqual(merged[1].title, "鬼魂")
        XCTAssertEqual(merged[1].overview, "English synopsis 2.")
        XCTAssertEqual(merged[1].overviewLanguage, "en")
        // No row at all: untouched.
        XCTAssertEqual(merged[2].title, "English 3")
        XCTAssertEqual(merged[2].overviewLanguage, "en")
        XCTAssertEqual(merged[2].stillURL, nil)
    }

    func testTraditionalChineseKeepsThePageScript() {
        let hant = MetadataLanguage.resolve("zh-Hant")
        let rows = [WikipediaEpisode(season: 1, number: 1, title: "重要關係人", originalTitle: nil, summary: "繁體簡介")]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: rows, localizedLanguage: "zh-Hant", bangumi: [:], language: hant)
        XCTAssertEqual(merged[0].title, "重要關係人")
        XCTAssertEqual(merged[0].overview, "繁體簡介")
    }

    // MARK: - Bangumi

    func testChineseBangumiDescriptionIsUsedWhenTheWikiHasNoRow() {
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "ハルカナキオク", nameCN: "悠远的记忆", desc: "穹对乡间生活感到厌倦，悠带着她去附近的超市。")]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: [], localizedLanguage: nil, bangumi: bangumi, language: hans)
        XCTAssertEqual(merged[0].title, "悠远的记忆")
        XCTAssertEqual(merged[0].titleLanguage, "zh-Hans")
        XCTAssertEqual(merged[0].overview, "穹对乡间生活感到厌倦，悠带着她去附近的超市。")
        XCTAssertEqual(merged[0].overviewLanguage, "zh-Hans")
    }

    func testJapaneseBangumiDescriptionIsUsedUnderJapanese() {
        let ja = MetadataLanguage.resolve("ja")
        let desc = "家の近くにはコンビニもなく、あるのは田畑ばかり。\r\nそんな典型的な田舎町である奥木染に、穹はウンザリしている。\r\n\r\nシナリオ：荒川稔久\r\nコンテ：高橋丈夫\r\n演出：さんぺい聖"
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "ハルカナキオク", nameCN: "悠远的记忆", desc: desc)]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: [], localizedLanguage: nil, bangumi: bangumi, language: ja)
        XCTAssertEqual(merged[0].title, "ハルカナキオク")
        XCTAssertEqual(merged[0].overview, "家の近くにはコンビニもなく、あるのは田畑ばかり。\nそんな典型的な田舎町である奥木染に、穹はウンザリしている。")
        XCTAssertEqual(merged[0].overviewLanguage, "ja")
    }

    func testJapaneseStaffListAndJapanesePlotAreNotPassedOffAsChinese() {
        // Bangumi 7157 under zh-Hans: the Japanese `desc` must not become a Chinese
        // synopsis; the Chinese `name_cn` is still a fine title.
        let desc = "家の近くにはコンビニもなく、あるのは田畑ばかり。\r\nシナリオ：荒川稔久"
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "ハルカナキオク", nameCN: "悠远的记忆", desc: desc)]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: [], localizedLanguage: nil, bangumi: bangumi, language: hans)
        XCTAssertEqual(merged[0].title, "悠远的记忆")
        XCTAssertEqual(merged[0].overview, "English synopsis 1.", "falls back to TVmaze English, not Japanese")
        XCTAssertEqual(merged[0].overviewLanguage, "en")
    }

    func testEnglishBangumiDescriptionIsNotPassedOffAsChinese() {
        // Bangumi 23455 (Person of Interest S1): English `desc`, empty `name_cn`.
        let desc = "John Reese, a former CIA agent, has a struggle with a group of hot-headed teenagers on the subway."
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "Pilot", nameCN: "", desc: desc)]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: [], localizedLanguage: nil, bangumi: bangumi, language: hans)
        XCTAssertEqual(merged[0].title, "English 1", "no Chinese title → TVmaze title stays")
        XCTAssertEqual(merged[0].overview, "English synopsis 1.")
        XCTAssertEqual(merged[0].overviewLanguage, "en")
    }

    func testBangumiIsIgnoredUnderOtherLanguages() {
        let ko = MetadataLanguage.resolve("ko")
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "ハルカナキオク", nameCN: "悠远的记忆", desc: "穹对乡间生活感到厌倦。")]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: [], localizedLanguage: nil, bangumi: bangumi, language: ko)
        XCTAssertEqual(merged[0].title, "English 1")
        XCTAssertEqual(merged[0].overview, "English synopsis 1.")
        XCTAssertEqual(merged[0].overviewLanguage, "en")
    }

    func testWikiRowWinsOverBangumiForTheSameEpisode() {
        let rows = [WikipediaEpisode(season: 1, number: 1, title: "维基标题", originalTitle: "English 1", summary: "维基简介。")]
        let bangumi = [1: PublicMetadataService.BangumiEpisode(sort: 1, name: "ハルカナキオク", nameCN: "Bangumi 标题", desc: "Bangumi 简介。")]
        let merged = PublicMetadataService.mergeEpisodes(base: base(1), localized: rows, localizedLanguage: "zh-Hans", bangumi: bangumi, language: hans)
        XCTAssertEqual(merged[0].title, "维基标题")
        XCTAssertEqual(merged[0].overview, "维基简介。")
    }

    func testEmptyBaseKeepsNoEpisodes() {
        let merged = PublicMetadataService.mergeEpisodes(
            base: [], localized: [WikipediaEpisode(season: 1, number: 1, title: "x", originalTitle: nil, summary: "y")],
            localizedLanguage: "zh-Hans", bangumi: [:], language: hans
        )
        XCTAssertTrue(merged.isEmpty, "the TVmaze listing is the spine; rows without it are not invented as episodes")
    }

    // MARK: - Page trust

    func testEpisodeListMatchesByOriginalTitles() {
        let episodes = base(1, 2, 3)
        let good = (1...3).map { WikipediaEpisode(season: 1, number: $0, title: "第\($0)集", originalTitle: "English \($0)", summary: "s") }
        XCTAssertTrue(PublicMetadataService.episodeListMatches(good, against: episodes))
        // Another show with the same shape: the titles do not line up.
        let wrong = (1...3).map { WikipediaEpisode(season: 1, number: $0, title: "x", originalTitle: "Other \($0)", summary: "s") }
        XCTAssertFalse(PublicMetadataService.episodeListMatches(wrong, against: episodes))
        // A few typos in AltTitle are tolerated.
        let mostly = (1...3).map { WikipediaEpisode(season: 1, number: $0, title: "x", originalTitle: $0 == 2 ? "Typo" : "English \($0)", summary: "s") }
        XCTAssertTrue(PublicMetadataService.episodeListMatches(mostly, against: episodes))
    }

    func testEpisodeListWithoutOriginalTitlesNeedsFullNumbering() {
        let episodes = base(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
        let complete = (1...10).map { WikipediaEpisode(season: 1, number: $0, title: "t", originalTitle: nil, summary: "s") }
        XCTAssertTrue(PublicMetadataService.episodeListMatches(complete, against: episodes))
        // Nothing but the numbering confirms the page, so it has to be complete.
        let almost = (1...9).map { WikipediaEpisode(season: 1, number: $0, title: "t", originalTitle: nil, summary: "s") }
        XCTAssertFalse(PublicMetadataService.episodeListMatches(almost, against: episodes), "no AltTitle: a 90 % overlap is not confirmation")
        // With original titles an 80 % numbering overlap is enough.
        let partialWithTitles = (1...8).map { WikipediaEpisode(season: 1, number: $0, title: "t", originalTitle: "English \($0)", summary: "s") }
        XCTAssertTrue(PublicMetadataService.episodeListMatches(partialWithTitles, against: episodes))
        let tooFew = (1...7).map { WikipediaEpisode(season: 1, number: $0, title: "t", originalTitle: "English \($0)", summary: "s") }
        XCTAssertFalse(PublicMetadataService.episodeListMatches(tooFew, against: episodes), "70 % is below the 80 % numbering threshold")
    }

    func testNormalizeTitleIgnoresCaseAndPunctuation() {
        XCTAssertEqual(PublicMetadataService.normalizeTitle("C.O.D."), PublicMetadataService.normalizeTitle("cod"))
        XCTAssertEqual(PublicMetadataService.normalizeTitle("'Til Death"), PublicMetadataService.normalizeTitle("til death"))
        XCTAssertNotEqual(PublicMetadataService.normalizeTitle("Pilot"), PublicMetadataService.normalizeTitle("Ghosts"))
    }

    func testLooksLikeEpisodeList() {
        XCTAssertTrue(PublicMetadataService.looksLikeEpisodeList("疑犯追蹤集數列表"))
        XCTAssertTrue(PublicMetadataService.looksLikeEpisodeList("List of Person of Interest episodes"))
        XCTAssertTrue(PublicMetadataService.looksLikeEpisodeList("Person of Interest/Episodenliste"))
        XCTAssertTrue(PublicMetadataService.looksLikeEpisodeList("Episodios de Person of Interest"))
        XCTAssertTrue(PublicMetadataService.looksLikeEpisodeList("ヤマダさん/LV999の村人のエピソード一覧"))
        XCTAssertFalse(PublicMetadataService.looksLikeEpisodeList("Person of Interest"))
        XCTAssertFalse(PublicMetadataService.looksLikeEpisodeList("疑犯追蹤"))
    }

    func testCleanBangumiDescriptionDropsStaffListOnly() {
        let plot = "穹が悠に下着姿で制服の採寸を迫った日から数日が過ぎた。\n肝心の制服がなかなか出来上がらないため、穹は未だに登校できないでいた。"
        let staff = "\r\nシナリオ：荒川稔久\r\nコンテ：しまづ聡行\r\n演出：奥野耕太"
        XCTAssertEqual(PublicMetadataService.cleanBangumiDescription(plot + staff), plot)
        // A sentence that merely contains a colon is not a staff line.
        XCTAssertEqual(PublicMetadataService.cleanBangumiDescription("Reese says: \"hello\" to Finch."), "Reese says: \"hello\" to Finch.")
    }
}

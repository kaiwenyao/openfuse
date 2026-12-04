import XCTest
@testable import OpenFuseData

/// `WikipediaEpisodeList` reads whatever page it is given: nothing in it knows a
/// show's name, so the stored real pages below are checked like any other input
/// and the synthetic cases pin the edge behaviour.
final class WikipediaEpisodeListTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        try String(contentsOfFile: "Tests/OpenFuseCoreTests/Fixtures/\(name)", encoding: .utf8)
    }

    // MARK: - Real pages (stored, no network)

    /// zh.wikipedia "疑犯追蹤集數列表": one article, five seasons split by
    /// `=== 第一季（…） ===` headings, each row with `EpisodeNumber` (series)
    /// and `EpisodeNumber2` (season), a Chinese title and an English AltTitle.
    func testChineseListSplitsFiveSeasonsByHeading() throws {
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: try fixture("zh-person-of-interest-list.wikitext"))
        XCTAssertEqual(seasons.keys.sorted(), [1, 2, 3, 4, 5])
        XCTAssertEqual(seasons[1]?.count, 23)
        XCTAssertEqual(seasons[2]?.count, 22)
        XCTAssertEqual(seasons[3]?.count, 23)
        XCTAssertEqual(seasons[4]?.count, 22)
        XCTAssertEqual(seasons[5]?.count, 13)
        XCTAssertEqual(seasons[1]?.first?.number, 1)
        XCTAssertEqual(seasons[1]?.first?.originalTitle, "Pilot")
        XCTAssertTrue(seasons[1]?.first?.summary?.contains("芬奇") == true, "\(seasons[1]?.first?.summary ?? "")")
        // Every row of season 1 carries a summary; none still contains wikitext.
        for episode in seasons[1] ?? [] {
            XCTAssertNotNil(episode.summary, "S1E\(episode.number) lost its summary")
            XCTAssertFalse(episode.summary?.contains("<ref") ?? true, "S1E\(episode.number) kept a ref")
            XCTAssertFalse(episode.summary?.contains("{{") ?? true, "S1E\(episode.number) kept a template: \(episode.summary ?? "")")
            XCTAssertEqual(episode.season, 1)
        }
        // The same episode number in another season is a different row.
        XCTAssertNotEqual(seasons[1]?.first?.title, seasons[2]?.first?.title)
        XCTAssertEqual(seasons[2]?.first?.number, 1)
    }

    /// fr.wikipedia "Saison 1 de Person of Interest": one article per season,
    /// a `{{Saison de série télévisée/Épisode}}` infobox per episode, numbered
    /// `1 (1-01)`. This particular page has no per-episode `==== Synopsis ====`
    /// subsections, so rows carry titles but no summaries: the parser must not
    /// invent one from the season synopsis above.
    func testFrenchPerSeasonArticleReadsInfoboxes() throws {
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: try fixture("fr-person-of-interest-s1.wikitext"))
        XCTAssertEqual(seasons.count, 1)
        let episodes = try XCTUnwrap(seasons[1])
        XCTAssertEqual(episodes.count, 23)
        XCTAssertEqual(episodes.first?.number, 1)
        XCTAssertEqual(episodes.first?.originalTitle, "Pilot")
        XCTAssertEqual(episodes.first?.title, "La Machine")
        XCTAssertEqual(episodes.last?.number, 23)
        // The French broadcast title from the infobox wins over the heading.
        XCTAssertEqual(episodes.last?.originalTitle, "Firewall")
        XCTAssertEqual(episodes.last?.title, "Pare-feu")
        XCTAssertTrue(episodes.allSatisfy { $0.summary == nil }, "no per-episode synopsis on this page: \(episodes.compactMap(\.summary).first ?? "")")
    }

    /// A per-season article that does carry `==== Synopsis ====` subsections
    /// reads them, each attached to the infobox above it.
    func testFrenchInfoboxWithSynopsisSubsections() {
        let text = """
        == Liste des épisodes ==
        === Épisode 1 : ''Un'' ===
        {{Saison de série télévisée/Épisode | titre original = {{langue|en|One}} | numéro = 1 (1-01) }}
        ==== Synopsis ====
        Le premier résumé.
        === Épisode 2 : ''Deux'' ===
        {{Saison de série télévisée/Épisode | titre original = {{langue|en|Two}} | numéro = 2 (1-02) }}
        ==== Synopsis ====
        Le deuxième résumé.
        ==== Distribution ====
        * Quelqu'un
        == Notes ==
        """
        let episodes = WikipediaEpisodeList.episodesBySeason(fromWikitext: text)[1] ?? []
        XCTAssertEqual(episodes.map(\.number), [1, 2])
        XCTAssertEqual(episodes.map(\.title), ["Un", "Deux"])
        XCTAssertEqual(episodes.map(\.originalTitle), ["One", "Two"])
        XCTAssertEqual(episodes.map(\.summary), ["Le premier résumé.", "Le deuxième résumé."])
    }

    /// de.wikipedia uses `{{Episodenlistentabelle}}` without summaries: the
    /// parser must return nothing rather than misread rows, so the caller
    /// falls back to its other sources.
    func testGermanTablesWithoutSummariesYieldNothing() throws {
        let episodes = WikipediaEpisodeList.episodes(fromWikitext: try fixture("de-person-of-interest-list.wikitext"))
        XCTAssertTrue(episodes.isEmpty, "\(episodes.count) rows read from a layout without summaries")
    }

    // MARK: - Synthetic layouts

    func testEpisodeNumberOnlyUsesSeasonHeadings() {
        let text = """
        == Season 1 ==
        {{Episode list
         | EpisodeNumber = 1
         | Title = One
         | ShortSummary = First.
        }}
        {{Episode list
         | EpisodeNumber = 2
         | Title = Two
        }}
        == Season 2 (2013) ==
        {{Episode list
         | EpisodeNumber = 3
         | Title = Three
         | ShortSummary = Third.
        }}
        """
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: text)
        XCTAssertEqual(seasons[1]?.map(\.number), [1, 2])
        XCTAssertEqual(seasons[2]?.map(\.number), [3])
        XCTAssertEqual(seasons[2]?.first?.summary, "Third.")
        XCTAssertNil(seasons[1]?.last?.summary, "a row without ShortSummary has no summary")
    }

    func testEpisodeNumber2RestartsPerSeasonWithoutHeadings() {
        // Both columns and a SeasonNumber column: seasons are explicit.
        let text = """
        {{Episode list | EpisodeNumber = 1 | EpisodeNumber2 = 1 | SeasonNumber = 1 | Title = A | ShortSummary = a }}
        {{Episode list | EpisodeNumber = 2 | EpisodeNumber2 = 2 | SeasonNumber = 1 | Title = B | ShortSummary = b }}
        {{Episode list | EpisodeNumber = 3 | EpisodeNumber2 = 1 | SeasonNumber = 2 | Title = C | ShortSummary = c }}
        """
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: text)
        XCTAssertEqual(seasons[1]?.map(\.number), [1, 2])
        XCTAssertEqual(seasons[2]?.map(\.number), [1])
        XCTAssertEqual(seasons[2]?.first?.title, "C")
    }

    func testChineseSeasonHeadingsAndNumerals() {
        let text = """
        ===第一季===
        {{Episode list | EpisodeNumber = 1 | EpisodeNumber2 = 1 | Title = 一 | ShortSummary = 一的剧情 }}
        ===第十一季（2030年）===
        {{Episode list | EpisodeNumber = 2 | EpisodeNumber2 = 1 | Title = 二 | ShortSummary = 二的剧情 }}
        ===第二十季===
        {{Episode list | EpisodeNumber = 3 | EpisodeNumber2 = 1 | Title = 三 | ShortSummary = 三的剧情 }}
        ===第二十三季===
        {{Episode list | EpisodeNumber = 4 | EpisodeNumber2 = 1 | Title = 四 | ShortSummary = 四的剧情 }}
        """
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: text)
        XCTAssertEqual(seasons.keys.sorted(), [1, 11, 20, 23])
        XCTAssertEqual(seasons[11]?.first?.title, "二")
        XCTAssertEqual(seasons[23]?.first?.title, "四")
    }

    func testNestedTemplatesRefsAndLinksAreCleaned() {
        let text = """
        == Season 1 ==
        {{Episode list
         | EpisodeNumber = 1
         | Title = [[Pilot (Person of Interest)|Pilot]]
         | AltTitle = {{lang|en|Pilot}}
         | ShortSummary = Reese {{lang|en|meets}} ''Finch''.<ref>{{cite web|url=http://x|title=T}}</ref><ref name="a"/> He [[wikt:bail|bails]] out.<ref>[http://e.com Ext link]</ref>
        }}
        """
        let episode = WikipediaEpisodeList.episodes(fromWikitext: text).first
        XCTAssertEqual(episode?.title, "Pilot")
        XCTAssertEqual(episode?.originalTitle, "Pilot")
        XCTAssertEqual(episode?.summary, "Reese meets Finch. He bails out.")
    }

    func testSpecialsAndUnnumberedRowsAreDroppedOrKeptApart() {
        // TVmaze numbers specials as season 0; a wiki row without a number is
        // dropped rather than guessed, and a row numbered in a Season 0
        // section lands under season 0.
        let text = """
        == Season 1 ==
        {{Episode list | EpisodeNumber = 1 | Title = One | ShortSummary = first }}
        {{Episode list | Title = No number | ShortSummary = dropped }}
        {{Episode list | EpisodeNumber = 2 | EpisodeNumber2 = S01 | Title = Bad number | ShortSummary = dropped }}
        == Season 0 ==
        {{Episode list | EpisodeNumber = 1 | Title = Special | ShortSummary = a special }}
        """
        let seasons = WikipediaEpisodeList.episodesBySeason(fromWikitext: text)
        XCTAssertEqual(seasons[1]?.count, 1)
        XCTAssertEqual(seasons[0]?.first?.title, "Special")
    }

    func testSubTemplatesAreNotRows() {
        let text = """
        == Season 1 ==
        {{Episode list | EpisodeNumber = 1 | Title = One | ShortSummary = first }}
        {{Episode list/sublist|Person of Interest|1}}
        """
        XCTAssertEqual(WikipediaEpisodeList.episodes(fromWikitext: text).count, 1)
    }

    func testBrokenTemplateDoesNotHangOrReadGarbage() {
        let text = """
        == Season 1 ==
        {{Episode list | EpisodeNumber = 1 | Title = One | ShortSummary = {{unclosed
        {{Episode list | EpisodeNumber = 2 | Title = Two | ShortSummary = second
        """
        // The unclosed template swallows the rest; the result is "nothing or
        // garbage", never a hang and never a row numbered from the wrong place.
        let episodes = WikipediaEpisodeList.episodes(fromWikitext: text)
        XCTAssertTrue(episodes.allSatisfy { $0.number >= 1 })
    }

    func testInfoboxNumberForms() {
        XCTAssertEqual(WikipediaEpisodeList.infoboxNumber("3 (1-03)")?.number, 3)
        XCTAssertEqual(WikipediaEpisodeList.infoboxNumber("3 (1-03)")?.season, 1)
        XCTAssertEqual(WikipediaEpisodeList.infoboxNumber("12")?.number, 12)
        XCTAssertNil(WikipediaEpisodeList.infoboxNumber("12")?.season)
        XCTAssertNil(WikipediaEpisodeList.infoboxNumber("{{n/a}}"))
    }

    func testCleanRemovesRefsTemplatesLinksAndHtml() {
        XCTAssertEqual(WikipediaEpisodeList.clean("<p>A<br/>B</p>"), "A\nB")
        XCTAssertEqual(WikipediaEpisodeList.clean("[[X|Y]] [[Z]] [http://u U] [http://u]"), "Y Z U")
        XCTAssertEqual(WikipediaEpisodeList.clean("{{lang|ja|ハル}} {{cite web|url=u|title=t}} end"), "ハル  end")
        XCTAssertEqual(WikipediaEpisodeList.clean("<ref>a</ref> <ref name=\"x\"/> text"), "text")
        XCTAssertEqual(WikipediaEpisodeList.clean("  "), nil)
        XCTAssertEqual(WikipediaEpisodeList.clean(nil), nil)
    }
}

import XCTest
@testable import OpenFuseData

/// "狂飙/01.mp4": files named only by their position in the show.
final class BareEpisodeNamesTests: XCTestCase {
    private func labels(_ names: [String], in folder: String) -> [String?] {
        let bare = BareEpisodeNames(fileNames: names, folder: folder)
        return names.map { MediaItem.episodeLabel(path: "\(folder)/\($0)", bare: bare) }
    }

    private func isShow(_ names: [String], in folder: String = "狂飙") -> Bool {
        labels(names, in: folder).contains { $0 != nil }
    }

    private func entries(_ names: [String], in folder: String) -> [RemoteEntry] {
        names.map {
            RemoteEntry(path: "\(folder)/\($0)", name: $0, url: URL(string: "http://nas.test/x")!, isDirectory: false, size: 1)
        }
    }

    private func scan(_ paths: [String]) -> ScannedLibrary {
        LibraryScanner.buildLibrary(candidates: paths.map { path in
            LibraryScanner.FileCandidate(
                relativePath: path, name: (path as NSString).lastPathComponent, fileURL: nil, remotePath: path,
                posterPath: nil, posterURL: nil, nfo: nil, showNFO: nil, modifiedAt: nil, resolution: nil
            )
        }, sourceKind: "webdav", sourceID: "src", sourceName: "NAS")
    }

    // MARK: - Which folders

    func testPositionsAreEpisodesOfTheFolder() {
        XCTAssertEqual(labels(["01.mp4", "02.mp4", "39.mp4", "03.mp4", "04.mp4", "05.mp4", "06.mp4", "07.mp4", "08.mp4", "09.mp4"], in: "狂飙")[2], "S01E39")
        XCTAssertEqual(labels(["第3集.mp4", "第十二集.mp4", "第２１集 大结局.mp4"], in: "狂飙"), ["S01E03", "S01E12", "S01E21"])
        XCTAssertEqual(labels(["EP03.mkv", "E04.mkv", "Episode 5.mkv", "ep.6.mkv"], in: "Alpha"), ["S01E03", "S01E04", "S01E05", "S01E06"])
        XCTAssertEqual(labels(["01.mp4", "02.mp4"], in: "狂飙/第一季"), ["S01E01", "S01E02"])
        XCTAssertEqual(labels(["13.mp4", "14.mp4"], in: "狂飙/第二季"), ["S02E13", "S02E14"])
        XCTAssertEqual(labels(["01 4K.mp4", "02.1080p.HEVC.mp4", "[组] 03 [1080p].mkv"], in: "狂飙"), ["S01E01", "S01E02", "S01E03"])
        XCTAssertEqual(labels(["第1集.mp4", "02.mp4", "EP3.mp4"], in: "狂飙"), ["S01E01", "S01E02", "S01E03"])
        XCTAssertEqual(labels(["01.mp4", "02.mp4", "花絮.mp4", "S01E03.mp4"], in: "狂飙"), ["S01E01", "S01E02", nil, "S01E03"])
        XCTAssertEqual(MediaItem.seriesTitle(path: "剧/狂飙 (2023)/第一季/01.mp4", bare: .all), "狂飙 (2023)")
    }

    func testFilmsWithNumbersForTitlesStayFilms() {
        XCTAssertFalse(isShow(["300.mkv"]))
        XCTAssertFalse(isShow(["1917.mkv"]))
        XCTAssertFalse(isShow(["01.mp4"]), "one file is not a series")
        XCTAssertFalse(isShow(["01.mp4", "01.mkv"]), "nor are two versions of it")
        for folder in ["War", "收藏", "2012"] {
            XCTAssertFalse(isShow(["1917.mkv", "2012.mkv", "300.mkv"], in: folder))
            XCTAssertFalse(isShow(["9.mkv", "21.mkv", "42.mkv", "300.mkv", "1408.mkv"], in: folder))
            XCTAssertFalse(isShow(["2010.mkv", "2011.mkv", "2012.mkv", "2013.mkv"], in: folder))
            XCTAssertFalse(isShow(["8 (2002).mkv", "9 (2009).mkv", "10 (1979).mkv"], in: folder))
            XCTAssertFalse(isShow(["007.mkv", "300.mkv"], in: folder))
            XCTAssertFalse(isShow(["8.mkv", "9.mkv"], in: folder))
        }
        XCTAssertFalse(isShow(["01.mp4", "02.mp4", "Alien.mkv", "Heat.mkv", "Ran.mkv"], in: "收藏"), "mostly films")
        XCTAssertEqual(labels(["第1集.mp4", "第2集.mp4", "300.mkv"], in: "狂飙"), ["S01E01", "S01E02", nil])
    }

    func testGenericFoldersAndSourceRootNameNoShow() {
        for folder in ["", "/", "下载", "Movies", "电影", "Videos", "我的资源/电视剧", "下载/第一季", "第一季", "Season 1", "TV Shows",
                       "Movies 2", "狂飙/4K", "狂飙/花絮", "2023/05", "1080p"] {
            XCTAssertFalse(isShow(["01.mp4", "02.mp4", "第3集.mp4", "EP04.mkv"], in: folder), folder)
        }
        let roots = ["/Volumes/D/狂飙"]
        func local(_ folder: String, _ roots: [String]) -> BareEpisodeNames {
            .local(fileNames: ["01.mp4", "02.mp4"], folder: folder, roots: roots)
        }
        XCTAssertEqual(local("/Volumes/D/狂飙", roots), .none)
        XCTAssertEqual(local("/Volumes/D/狂飙/第一季", roots), .none)
        XCTAssertNotEqual(local("/Volumes/D/狂飙", ["/Volumes/D"]), .none)
        XCTAssertNotEqual(local("/Volumes/D/狂飙", []), .none)
    }

    func testYearAsFilmTitle() {
        let film = VideoNaming.parse(fileName: "1917.mkv", parentFolder: "电影")
        XCTAssertEqual(film.movieTitle, "1917")
        XCTAssertNil(film.year, "the title is not the release year")
        let dated = VideoNaming.parse(fileName: "2012 (2009) 1080p.mkv", parentFolder: "电影")
        XCTAssertEqual(dated.movieTitle, "2012")
        XCTAssertEqual(dated.year, 2009)
        XCTAssertEqual(VideoNaming.parse(fileName: "Heat (1995).mkv", parentFolder: "电影").movieTitle, "Heat")
    }

    func testFolderOfASeasonPartOrVersionJoinsNoShows() {
        for folder in ["第一季 1080p", "第一季 4K", "Season 1 1080p", "第1季 全39集", "第二十一季", "第一季 (2023)", "S01.2160p.WEB-DL",
                       "第一季 国语中字", "第一季 更新至12集", "第一季上", "Season 1 Complete", "S01 Complete"] {
            let library = scan(["甲剧", "乙剧"].flatMap { ["剧/\($0)/\(folder)/01.mp4", "剧/\($0)/\(folder)/02.mp4"] })
            XCTAssertEqual(Set(library.works.map(\.title)), ["甲剧", "乙剧"], folder)
            XCTAssertEqual(library.works.flatMap(\.seasons).map(\.number), folder == "第二十一季" ? [21, 21] : [1, 1], folder)
        }
        for folder in ["第一部", "第一章", "Part 1", "Vol.2", "上", "下部", "国语中字", "粤语 双字", "WEB-DL", "2160p HEVC", "[1080p]", "全39集",
                       "1080P 国语中字", "1080P中字", "HD国语", "4K 高清", "4K高码率"] {
            XCTAssertFalse(isShow(["01.mp4", "02.mp4"], in: "甲剧/\(folder)"), folder)
        }
        for folder in ["中国", "英雄", "上海滩", "外科风云", "双城记", "日语课", "4K 狂飙", "HD狂飙", "[4K]狂飙"] {
            XCTAssertTrue(isShow(["01.mp4", "02.mp4"], in: folder), folder)
        }
    }

    func testUnknownLabelDoesNotJoinTwoShows() {
        let library = scan(["甲剧", "乙剧"].flatMap { ["\($0)/珍藏/01.mp4", "\($0)/珍藏/02.mp4"] })
        XCTAssertEqual(library.works.count, 2)
        XCTAssertEqual(Set(library.works.map(\.title)).count, 2, "equal titles would be grouped again")
        XCTAssertEqual(library.works.flatMap(\.seasons).map(\.episodes.count), [2, 2])
        // Copies of one show sorted by quality are versions of it.
        XCTAssertEqual(scan(["4K/狂飙/01.mp4", "4K/狂飙/02.mp4", "1080p/狂飙/01.mp4", "1080p/狂飙/02.mp4"]).works.map(\.title), ["狂飙"])
    }

    func testSeasonFolders() {
        for (name, season) in [("Season 1", 1), ("S02", 2), ("第十二季", 12), ("第二季 中英字幕", 2), ("season_3", 3)] {
            XCTAssertEqual(VideoNaming.seasonNumber(fromFolder: name), season, name)
        }
        for name in ["S4 League", "S1mone", "Seasons", "第一季度", "Season 1984", "狂飙 第二季"] {
            XCTAssertNil(VideoNaming.seasonNumber(fromFolder: name), name)
        }
    }

    func testShowNamedAfterTheSeason() {
        XCTAssertEqual(VideoNaming.showName(parentFolder: "美剧/第一季 绝命毒师"), "第一季 绝命毒师")
        XCTAssertEqual(VideoNaming.showName(parentFolder: "美剧/绝命毒师/第一季 国语"), "绝命毒师")
        XCTAssertEqual(VideoNaming.showName(parentFolder: "TV/Season 1"), "TV")
        let library = scan(["美剧/第一季 绝命毒师/S01E01.mkv", "美剧/第一季 风骚律师/S01E01.mkv"])
        XCTAssertEqual(library.works.count, 2)
    }

    func testDatesAreNotEpisodes() {
        XCTAssertFalse(isShow(["0501.mp4", "0502.mp4", "0503.mp4"], in: "家庭"))
        XCTAssertFalse(isShow(["1001.mp4", "1002.mp4", "1003.mp4"], in: "家庭"))
        XCTAssertTrue(isShow(["0001.mp4", "0002.mp4"], in: "海贼王"))
    }

    func testEpisodeTitleKeepsItsCharacters() {
        let name = "第1話 「再会」、そしてカタカナ.mkv"
        let bare = BareEpisodeNames(fileNames: [name, "第2話.mkv"], folder: "甲剧")
        XCTAssertEqual(VideoNaming.parse(fileName: name, parentFolder: "甲剧", bare: bare).episodeTitle, "「再会」、そしてカタカナ")
        XCTAssertEqual(VideoNaming.parse(fileName: "第39集 大完结.mp4", parentFolder: "甲剧", bare: bare).episodeTitle, "大完结")
    }

    // MARK: - Consistency

    func testLibraryFolderPageAndPrefetchAgree() throws {
        let numbers = (1...39).map { String(format: "%02d.mp4", $0) }
        let library = scan(numbers.map { "狂飙/第一季/" + $0 } + ["狂飙/第二季/第1集.mp4", "狂飙/第二季/第2集 重逢.mp4"]
            + ["电影/300.mkv", "电影/1917.mkv", "电影/2012.mkv", "下载/01.mp4", "下载/02.mp4", "01.mp4", "02.mp4"])
        let shows = library.works.filter { $0.kind == .series }
        XCTAssertEqual(shows.map(\.title), ["狂飙"])
        XCTAssertEqual(shows[0].seasons.map(\.number), [1, 2])
        XCTAssertEqual(shows[0].seasons[0].episodes.map(\.episodeNumber), Array(1...39))
        XCTAssertEqual(shows[0].seasons[1].episodes.map(\.title), ["第 1 集", "重逢"])
        XCTAssertEqual(library.works.filter { $0.kind == .movie }.count, 7)

        let page = FolderVideoBuilder.webdav(entries: entries(numbers, in: "狂飙/第一季"), currentPath: "狂飙/第一季/01.mp4")
        XCTAssertEqual(page.map(\.episodeNumber), Array(1...39))
        XCTAssertEqual(page[0].episodeLabel, "S1 · E1")
        XCTAssertTrue(page[0].subtitle.contains("狂飙"))

        let plan = MetadataPrefetchPlanner.plan(directories: [
            "狂飙/第一季": numbers.map { "狂飙/第一季/" + $0 },
            "狂飙/第二季": ["狂飙/第二季/第1集.mp4", "狂飙/第二季/第2集 重逢.mp4"],
            "电影": ["电影/300.mkv", "电影/1917.mkv", "电影/战狼.mkv"],
        ])
        XCTAssertEqual(plan.jobs.first?.key, "series|狂飙")
        XCTAssertEqual(plan.jobs.first?.units.map(\.paths.count), [39, 2])
        XCTAssertEqual(plan.jobs.dropFirst().map(\.key), ["movie|1917", "movie|300", "movie|战狼"])
    }

    func testBareAndFullNamesJoinOneShow() {
        let library = scan(["Dark/01.mkv", "Dark/02.mkv", "Dark/S01E03.mkv", "TV/Dark/Season 2/Dark S02E01.mkv"])
        XCTAssertEqual(library.works.count, 1)
        XCTAssertEqual(library.works[0].seasons.map(\.episodes.count), [3, 1])
    }

    func testNextEpisodeFollowsTheNumbers() {
        func order(_ names: [String], in folder: String, from first: String) -> [String] {
            let all = entries(names, in: folder)
            var result = [first]
            while let current = all.first(where: { $0.name == result.last }),
                  let next = PlaylistOrder.nextPlayableEntry(after: current, among: all) { result.append(next.name) }
            return result
        }
        XCTAssertEqual(order(["EP3.mkv", "第2集.mp4", "花絮.mp4", "04.mp4", "01.mp4"], in: "狂飙", from: "01.mp4"),
                       ["01.mp4", "第2集.mp4", "EP3.mkv", "04.mp4"])
        XCTAssertEqual(order(["第一集.mp4", "第三集.mp4", "第二集.mp4"], in: "狂飙", from: "第一集.mp4"),
                       ["第一集.mp4", "第二集.mp4", "第三集.mp4"])
        XCTAssertEqual(order(["b.mp4", "a.mp4"], in: "电影", from: "a.mp4"), ["a.mp4", "b.mp4"])
    }

    // MARK: - A film that becomes an episode

    func testCorrectionsAndProgressSurviveTheChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("of-bare-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        try store.replace(source: scan(["狂飙/01.mp4"]))
        let film = try XCTUnwrap(store.works().first)
        XCTAssertEqual(film.kind, .movie)
        let filmPath = try store.episodes(workID: film.id).first?.remotePath
        let overrides = [film.id: LibraryOverride(workID: film.id, title: "我的标题", overview: "我的简介", poster: "file:/a.jpg")]

        // A second episode arrives.
        try store.replace(source: scan(["狂飙/01.mp4", "狂飙/02.mp4"]))
        let show = try XCTUnwrap(store.works().first)
        XCTAssertEqual(try store.works().count, 1)
        XCTAssertEqual(show.kind, .series)
        XCTAssertEqual(try store.episodes(workID: show.id).first?.remotePath, filmPath, "progress is found by path")
        let group = LibraryGroup(id: show.id, key: show.mergeKey, primary: show, works: [show])
        let merged = try LibraryAggregation.mergedEpisodes(group: group, store: store, overrides: overrides)
        XCTAssertEqual(merged.map(\.title), ["我的标题", "第 2 集"])
        XCTAssertEqual(merged[0].overview, "我的简介")
        XCTAssertEqual(merged[0].versions[0].episode.poster, "file:/a.jpg")

        // Back to a film, under the same ID, so the correction applies again.
        try store.replace(source: scan(["狂飙/01.mp4"]))
        XCTAssertEqual(try store.works().map(\.id), [film.id])
        // A correction of the show itself is not one of its episodes.
        let ofShow = [show.id: LibraryOverride(workID: show.id, title: "狂飙！")]
        try store.replace(source: scan(["狂飙/S01E01.mp4", "狂飙/S01E02.mp4"]))
        XCTAssertEqual(try LibraryAggregation.mergedEpisodes(group: group, store: store, overrides: ofShow).map(\.title), ["第 1 集", "第 2 集"])
    }

    func testHistoryKeepsItsRecordsAndGroupsNewOnes() {
        func record(_ path: String, key: String?, label: String?) -> PlaybackRecord {
            PlaybackRecord(
                mediaPath: "webdav://src/" + path, fileSize: 1, duration: 100, position: 10, displayTitle: path,
                sourceKind: "webdav", sourceID: "src", remotePath: path, seriesKey: key, episodeLabel: label
            )
        }
        let old = record("狂飙/01.mp4", key: nil, label: nil)
        let new = [record("狂飙/02.mp4", key: "src|狂飙", label: "S01E02"), record("狂飙/03.mp4", key: nil, label: "S01E03")]
        XCTAssertEqual(ContinueWatching.history([old] + new).count, 3)
        XCTAssertEqual(ContinueWatching.groupKey(old), "path:" + old.mediaPath)
        XCTAssertEqual(Set(new.map(ContinueWatching.groupKey)), ["src|狂飙"])
    }

    func testPlaybackItemKnowsItsShow() {
        let source = WebDAVSource(id: "src", name: "NAS", baseURL: URL(string: "http://nas.test/dav")!, username: "u")
        let siblings = entries(["01.mp4", "02.mp4"], in: "狂飙")
        let item = MediaItem.webdav(source: source, entry: siblings[1], subtitles: [], password: "", siblings: siblings)
        XCTAssertEqual(item.episodeLabel, "S01E02")
        XCTAssertEqual(item.seriesTitle, "狂飙")
        XCTAssertEqual(item.fingerprint.path, "webdav://src/狂飙/02.mp4")
        XCTAssertNil(MediaItem.webdav(source: source, entry: siblings[1], subtitles: [], password: "").episodeLabel)
    }
}

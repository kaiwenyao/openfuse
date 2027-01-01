import XCTest
@testable import OpenFuseData

final class MobileLibraryPolicyTests: XCTestCase {
    private func work(_ id: String, source: String, title: String = "同名剧") -> LibraryWork {
        LibraryWork(
            id: id, kind: .series, title: title, sortTitle: title, year: 2024,
            overview: nil, poster: nil, sourceKind: source, sourceID: source + id,
            serverID: nil, seasonCount: 1, episodeCount: 10, addedAt: Date(timeIntervalSince1970: 1)
        )
    }

    func testGroupingHonoursManualSplitAndMerge() {
        let a = work("a", source: "webdav")
        let b = work("b", source: "jellyfin", title: "另一个标题")
        let merged = MobileLibraryPolicy.groups(
            works: [a, b],
            overrides: ["b": LibraryOverride(workID: "b", mergeGroupID: a.mergeKey)]
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.primary.sourceKind, "jellyfin")

        let split = MobileLibraryPolicy.groups(
            works: [a, work("c", source: "local")],
            overrides: ["c": LibraryOverride(workID: "c", mergeGroupID: "split:c")]
        )
        XCTAssertEqual(split.count, 2)
    }

    func testEngineRoutingMatchesContainerAndSubtitleStyling() {
        XCTAssertTrue(MobileLibraryPolicy.requiresMPV(url: URL(string: "https://a/movie.mkv")!))
        XCTAssertFalse(MobileLibraryPolicy.requiresMPV(url: URL(string: "https://a/movie.mp4")!))
        XCTAssertFalse(MobileLibraryPolicy.requiresMPV(url: URL(string: "https://a/master.m3u8")!))
        let ass = SubtitleTrack(
            id: "s1", displayName: "简体 ASS", language: "zh-Hans", format: .ass, source: .downloaded
        )
        XCTAssertTrue(MobileLibraryPolicy.requiresMPV(
            url: URL(string: "https://a/movie.mp4")!, sidecarSubtitles: [ass]
        ))
    }

    func testWatchAndResolutionPolicy() {
        XCTAssertEqual(MobileLibraryPolicy.watchState(records: [nil, nil]), .unwatched)
        XCTAssertEqual(MobileLibraryPolicy.watchState(records: [
            PlaybackRecord(mediaPath: "a", duration: 100, position: 30)
        ]), .inProgress)
        XCTAssertEqual(MobileLibraryPolicy.resolutionHeight(["1080p", "2160p", "720p"]), 2160)
    }
}

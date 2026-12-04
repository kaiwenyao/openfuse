import XCTest
@testable import OpenFuseCore

final class EpisodeThumbPolicyTests: XCTestCase {
    private func entry(_ name: String, directory: Bool = false) -> RemoteEntry {
        RemoteEntry(
            path: "Shows/Season 01/\(name)",
            name: name,
            url: URL(string: "http://example.invalid/dav/Shows/Season%20001/\(name)")!,
            isDirectory: directory,
            size: directory ? 0 : 1000
        )
    }

    private let video = RemoteEntry(
        path: "Shows/Season 01/Yosuga no Sora - S01E01.mkv",
        name: "Yosuga no Sora - S01E01.mkv",
        url: URL(string: "http://example.invalid/dav/Shows/Season%20001/Yosuga%20no%20Sora%20-%20S01E01.mkv")!,
        isDirectory: false,
        size: 314_300_000
    )

    func testThumbSidecarIsPreferred() {
        let thumb = entry("Yosuga no Sora - S01E01-thumb.jpg")
        let same = entry("Yosuga no Sora - S01E01.png")
        let entries = [video, same, entry("Yosuga no Sora - S01E02.mkv"), thumb]
        XCTAssertEqual(EpisodeThumbPolicy.sidecar(for: video, among: entries), thumb)
    }

    func testSameNamePictureMatchesWithoutSuffix() {
        let same = entry("Yosuga no Sora - S01E01.webp")
        XCTAssertEqual(
            EpisodeThumbPolicy.sidecar(for: video, among: [video, entry("Yosuga no Sora - S01E01-thumb.txt"), same]),
            same
        )
    }

    func testMatchingIgnoresCaseAndExtensionCase() {
        let thumb = entry("YOSUGA NO SORA - S01E01-Thumb.JPG")
        XCTAssertEqual(EpisodeThumbPolicy.sidecar(for: video, among: [thumb]), thumb)
    }

    func testUnrelatedPicturesAndVideosDoNotMatch() {
        let entries = [
            entry("Yosuga no Sora - S01E01.mkv"),
            entry("poster.jpg"),
            entry("Yosuga no Sora - S01E02-thumb.jpg"),
            entry("Yosuga no Sora - S01E11-thumb.jpg"),
            entry("Yosuga no Sora - S01E01-thumb.jpg", directory: true),
            entry("Yosuga no Sora - S01E01-thumb.mkv"),
        ]
        XCTAssertNil(EpisodeThumbPolicy.sidecar(for: video, among: entries))
    }

    func testCacheKeyIsStableAndSizeSensitive() {
        let a = EpisodeThumbPolicy.cacheKey(sourceID: "webdav-1", path: "Shows/Season 01/E01.mkv", size: 10)
        let b = EpisodeThumbPolicy.cacheKey(sourceID: "webdav-1", path: "Shows/Season 01/E01.mkv", size: 10)
        let c = EpisodeThumbPolicy.cacheKey(sourceID: "webdav-1", path: "Shows/Season 01/E01.mkv", size: 11)
        let d = EpisodeThumbPolicy.cacheKey(sourceID: "webdav-2", path: "Shows/Season 01/E01.mkv", size: 10)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, d)
        XCTAssertEqual(a.count, 16)
        XCTAssertEqual(EpisodeThumbPolicy.fileName(forKey: a), "\(a).jpg")
    }

    func testStartAttemptsFollowJellyfin() {
        XCTAssertEqual(EpisodeThumbPolicy.startAttempts, ["10%", "10"])
    }
}

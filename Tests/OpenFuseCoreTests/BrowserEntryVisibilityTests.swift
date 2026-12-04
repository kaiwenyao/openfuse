import XCTest
@testable import OpenFuseCore

final class BrowserEntryVisibilityTests: XCTestCase {
    private func entry(_ name: String, directory: Bool = false) -> RemoteEntry {
        RemoteEntry(
            path: name,
            name: name,
            url: URL(string: "http://example.invalid/dav/\(name)")!,
            isDirectory: directory,
            size: directory ? 0 : 100
        )
    }

    private var mixed: [RemoteEntry] {
        [
            entry("Season 01", directory: true),
            entry("S01E01.mkv"),
            entry("S01E02.mp4"),
            entry("tvshow.nfo"),
            entry("poster.jpg"),
            entry("S01E01.zh.ass"),
        ]
    }

    func testHiddenByDefaultKeepsDirectoriesAndVideos() {
        let visible = BrowserEntryVisibility.visible(mixed, showOtherFiles: false)
        XCTAssertEqual(visible.map(\.name), ["Season 01", "S01E01.mkv", "S01E02.mp4"])
    }

    func testShowOtherFilesKeepsEverything() {
        XCTAssertEqual(BrowserEntryVisibility.visible(mixed, showOtherFiles: true).count, mixed.count)
    }

    func testEmptyDirectoryMessage() {
        XCTAssertEqual(BrowserEntryVisibility.emptyMessage(visibleCount: 0, totalCount: 0), "这个目录是空的")
    }

    func testOnlySidecarsMessage() {
        XCTAssertEqual(
            BrowserEntryVisibility.emptyMessage(visibleCount: 0, totalCount: 3),
            "只有字幕、图片等非媒体文件"
        )
    }
}

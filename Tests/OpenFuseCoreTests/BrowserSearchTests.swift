import XCTest
@testable import OpenFuseCore
@testable import OpenFuseData

final class BrowserSearchTests: XCTestCase {
    private func entry(_ path: String, directory: Bool = false, name: String? = nil) -> RemoteEntry {
        RemoteEntry(
            path: path,
            name: name ?? (path as NSString).lastPathComponent,
            url: URL(string: "http://example.invalid/dav/\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)")!,
            isDirectory: directory,
            size: directory ? 0 : 100
        )
    }

    func testMatchesFolderAndVideoNamesAcrossSubdirectoriesWithoutSidecars() async throws {
        let tree: [String: [RemoteEntry]] = [
            "": [
                entry("电影", directory: true),
                entry("notes.txt"),
            ],
            "电影": [
                entry("电影/Inception (2010)", directory: true, name: "电影/Inception (2010)"),
                entry("电影/海报 Incepted.jpg"),
            ],
            "电影/Inception (2010)": [entry("电影/Inception (2010)/inception.2010.1080p.mkv")],
            "电影/星际穿越": [entry("电影/星际穿越/Interstellar.2014.mkv")],
        ]
        let outcome = try await BrowserSearch.search(rootPath: "", query: "INCEPTION") { path in
            tree[path] ?? []
        }
        XCTAssertEqual(outcome.entries.map(\.path), [
            "电影/Inception (2010)",
            "电影/Inception (2010)/inception.2010.1080p.mkv",
        ])
        XCTAssertEqual(outcome.failedDirectories, 0)
        XCTAssertFalse(outcome.isTruncated)
        XCTAssertEqual(outcome.searchedDirectories, 3)
    }

    func testMultiTokenCaseDiacriticAndWidthInsensitiveMatching() async throws {
        let root = [
            entry("Café 三体", directory: true),
            entry("Café 三体/三体.S01E01.1080p.mkv"),
        ]
        let fullWidth = try await BrowserSearch.search(rootPath: "", query: "ＣＡＦÉ 三体 s01e01", initialEntries: root) { _ in [] }
        XCTAssertEqual(fullWidth.entries.map(\.path), ["Café 三体/三体.S01E01.1080p.mkv"])
        let folded = try await BrowserSearch.search(rootPath: "", query: "cafe s01e01", initialEntries: root) { _ in [] }
        XCTAssertEqual(folded.entries.map(\.path), ["Café 三体/三体.S01E01.1080p.mkv"])
        let child = entry("Café 三体/S01E01.mkv")
        XCTAssertTrue(BrowserSearch.matches(entry: child, query: "三体 S01E01"))
        XCTAssertFalse(BrowserSearch.matches(entry: child, query: "三体"))
        let namedChild = root[1]
        XCTAssertTrue(BrowserSearch.matches(entry: namedChild, query: "Ｓ０１Ｅ０１ 三体", rootPath: "Café 三体"))
    }

    func testQueryMatchingRootFolderDoesNotMatchEveryChild() async throws {
        let root = [
            entry("三体/Season 01/S01E01.mkv"),
            entry("三体/三体纪录片.mkv"),
        ]
        let outcome = try await BrowserSearch.search(rootPath: "三体", query: "三体", initialEntries: root) { _ in [] }
        XCTAssertEqual(outcome.entries.map(\.path), ["三体/三体纪录片.mkv"])
    }

    func testUnreadableSubdirectoryDoesNotAbortOtherBranchesButRootErrorThrows() async throws {
        enum StubError: Error { case denied }
        let outcome = try await BrowserSearch.search(rootPath: "", query: "keep", initialEntries: [
            entry("Bad", directory: true),
            entry("Good", directory: true),
        ]) { path in
            if path == "Bad" { throw StubError.denied }
            return [self.entry("Good/keep.mkv")]
        }
        XCTAssertEqual(outcome.entries.map(\.path), ["Good/keep.mkv"])
        XCTAssertEqual(outcome.failedDirectories, 1)

        do {
            _ = try await BrowserSearch.search(rootPath: "Missing", query: "a") { _ in throw StubError.denied }
            XCTFail("root listing failure must surface")
        } catch StubError.denied {
            // expected
        }
    }

    func testCancellationAndResultLimit() async throws {
        let many = (0..<5).map { entry("dir/video\($0).mkv") }
        let limited = try await BrowserSearch.search(rootPath: "", query: "video", initialEntries: [entry("dir", directory: true)], maxResults: 2) { _ in many }
        XCTAssertEqual(limited.entries.count, 2)
        XCTAssertTrue(limited.isTruncated)

        let task = Task {
            try await BrowserSearch.search(rootPath: "", query: "never", initialEntries: [entry("a", directory: true)]) { _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return []
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // expected
        }
    }

    func testHiddenSystemDirectoriesAreSkippedAndHiddenInitialListingIgnored() async throws {
        let calls = CallBox()
        let outcome = try await BrowserSearch.search(
            rootPath: "Movies",
            query: "secret",
            initialEntries: [entry("Movies/.hidden", directory: true), entry("Movies/@eaDir", directory: true)],
            maxDepth: 2
        ) { path in
            await calls.append(path)
            return [self.entry("\(path)/secret.mkv")]
        }
        XCTAssertTrue(outcome.entries.isEmpty)
        let recordedCalls = await calls.values
        XCTAssertEqual(recordedCalls, [])
        XCTAssertEqual(outcome.searchedDirectories, 1)
    }

    private actor CallBox {
        private(set) var values: [String] = []
        func append(_ value: String) { values.append(value) }
    }
}

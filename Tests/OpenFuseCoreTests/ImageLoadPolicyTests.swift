import XCTest
@testable import OpenFuseCore

final class ImageLoadPolicyTests: XCTestCase {
    func testCacheKeyIgnoresAuthenticatingQueryItems() {
        let a = URL(string: "http://media.local/Items/42/Images/Primary?maxWidth=480&quality=90&api_key=token-a")!
        let b = URL(string: "http://media.local/Items/42/Images/Primary?maxWidth=480&quality=90&api_key=token-b")!
        XCTAssertEqual(ImageLoadPolicy.cacheKey(for: a), ImageLoadPolicy.cacheKey(for: b))

        let plexA = URL(string: "http://plex.local/library/metadata/7/thumb/1?X-Plex-Token=old")!
        let plexB = URL(string: "http://plex.local/library/metadata/7/thumb/1?X-Plex-Token=new")!
        XCTAssertEqual(ImageLoadPolicy.cacheKey(for: plexA), ImageLoadPolicy.cacheKey(for: plexB))
    }

    func testCacheKeyKeepsContentQueryItems() {
        let primary = URL(string: "http://media.local/Items/42/Images/Primary?maxWidth=480&tag=abc")!
        let sameTokenNewTag = URL(string: "http://media.local/Items/42/Images/Primary?maxWidth=480&tag=def&api_key=abc")!
        XCTAssertNotEqual(ImageLoadPolicy.cacheKey(for: primary), ImageLoadPolicy.cacheKey(for: sameTokenNewTag))

        let backdrop = URL(string: "http://media.local/Items/42/Images/Backdrop?maxWidth=1600&api_key=abc")!
        XCTAssertNotEqual(ImageLoadPolicy.cacheKey(for: primary), ImageLoadPolicy.cacheKey(for: backdrop))
    }

    func testCacheKeyIsOrderIndependentForQueryItems() {
        let a = URL(string: "http://media.local/img?maxWidth=480&tag=abc")!
        let b = URL(string: "http://media.local/img?tag=abc&maxWidth=480")!
        XCTAssertEqual(ImageLoadPolicy.identity(of: a), ImageLoadPolicy.identity(of: b))
    }

    func testIdentityDropsEmptyQuery() {
        let withToken = URL(string: "http://media.local/poster.jpg?api_key=x")!
        XCTAssertEqual(ImageLoadPolicy.identity(of: withToken), "http://media.local/poster.jpg")
    }

    func testPixelSizeBucketsRoundUp() {
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 62, scale: 2), 128)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 150, scale: 2), 512)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 225, scale: 2), 512)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 600, scale: 2), 2048)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 4000, scale: 2), 4096)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 0, scale: 2), 128)
        XCTAssertEqual(ImageLoadPolicy.maxPixelSize(pointSize: 100, scale: 0), 128)
    }

    func testRetryDecision() {
        XCTAssertTrue(ImageLoadPolicy.shouldRetry(status: nil))
        XCTAssertTrue(ImageLoadPolicy.shouldRetry(status: 408))
        XCTAssertTrue(ImageLoadPolicy.shouldRetry(status: 429))
        XCTAssertTrue(ImageLoadPolicy.shouldRetry(status: 500))
        XCTAssertTrue(ImageLoadPolicy.shouldRetry(status: 503))
        XCTAssertFalse(ImageLoadPolicy.shouldRetry(status: 404))
        XCTAssertFalse(ImageLoadPolicy.shouldRetry(status: 401))
        XCTAssertFalse(ImageLoadPolicy.shouldRetry(status: 403))
        XCTAssertFalse(ImageLoadPolicy.shouldRetry(status: 302))
    }

    func testEvictionsKeepNewestWithinLimits() {
        func file(_ name: String, _ size: Int64, age: TimeInterval) -> ImageLoadPolicy.CachedFile {
            ImageLoadPolicy.CachedFile(
                url: URL(fileURLWithPath: "/cache/\(name)"),
                size: size,
                modifiedAt: Date(timeIntervalSince1970: 1000 - age)
            )
        }
        let files = [
            file("a.img", 10, age: 50),
            file("b.img", 10, age: 10),
            file("c.img", 10, age: 30),
        ]
        let evicted = ImageLoadPolicy.evictions(files: files, maxFiles: 2, maxBytes: 1000)
        XCTAssertEqual(evicted.map(\.url.lastPathComponent), ["a.img"])

        // Newest two fit in 25 bytes; the oldest would push the total to 30.
        XCTAssertEqual(
            ImageLoadPolicy.evictions(files: files, maxFiles: 10, maxBytes: 25).map(\.url.lastPathComponent),
            ["a.img"]
        )
        // Only the newest fits in 15 bytes; the rest go newest-first.
        XCTAssertEqual(
            ImageLoadPolicy.evictions(files: files, maxFiles: 10, maxBytes: 15).map(\.url.lastPathComponent),
            ["c.img", "a.img"]
        )
        // A single file above the budget is kept rather than evicted at once.
        let huge = [file("huge.img", 5000, age: 1)]
        XCTAssertEqual(ImageLoadPolicy.evictions(files: huge, maxFiles: 10, maxBytes: 100), [])
        XCTAssertEqual(ImageLoadPolicy.evictions(files: files, maxFiles: 10, maxBytes: 1000), [])
    }

    func testEvictionsBreakTiesOnPath() {
        let date = Date(timeIntervalSince1970: 500)
        let files = [
            ImageLoadPolicy.CachedFile(url: URL(fileURLWithPath: "/cache/z.img"), size: 1, modifiedAt: date),
            ImageLoadPolicy.CachedFile(url: URL(fileURLWithPath: "/cache/a.img"), size: 1, modifiedAt: date),
        ]
        let evicted = ImageLoadPolicy.evictions(files: files, maxFiles: 1, maxBytes: 100)
        XCTAssertEqual(evicted.map(\.url.lastPathComponent), ["z.img"])
    }
}

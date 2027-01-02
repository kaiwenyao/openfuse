import XCTest
@testable import OpenFuseData

final class PlaybackCachePolicyTests: XCTestCase {
    private let gib: UInt64 = 1_073_741_824

    func testAutomaticAdaptsToMemoryWithLargerDefaultsThanOld20Seconds() {
        let low = PlaybackCacheConfiguration.resolve(preference: "auto", physicalMemory: 3 * gib, isMobile: true)
        XCTAssertEqual(low.seconds, 120)
        XCTAssertEqual(low.demuxerMaxBytesOption, "256MiB")

        let mid = PlaybackCacheConfiguration.resolve(preference: "auto", physicalMemory: 6 * gib, isMobile: true)
        XCTAssertEqual(mid.seconds, 180)
        XCTAssertEqual(mid.demuxerMaxBytesOption, "384MiB")

        let high = PlaybackCacheConfiguration.resolve(preference: "auto", physicalMemory: 16 * gib, isMobile: false)
        XCTAssertEqual(high.seconds, 300)
        XCTAssertEqual(high.demuxerMaxBytesOption, "1024MiB")
        XCTAssertEqual(high.demuxerMaxBackBytesOption, "256MiB")
    }

    func testManualChoicesAndInvalidValueFallback() {
        for (raw, seconds) in [("120", 120), ("300", 300), ("600", 600)] {
            let config = PlaybackCacheConfiguration.resolve(preference: raw, physicalMemory: gib, isMobile: true)
            XCTAssertEqual(config.seconds, seconds)
            XCTAssertLessThanOrEqual(config.maxBytes, 512 * 1_048_576)
        }
        let fallback = PlaybackCacheConfiguration.resolve(preference: "broken", physicalMemory: 8 * gib, isMobile: false)
        XCTAssertEqual(fallback.seconds, 300)
    }
}

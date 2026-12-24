import XCTest
@testable import OpenFuseCore

/// Numbers come from libmpv 0.42 with an embedded SRT track: after a seek to
/// 300 s, `sub-delay=8` showed nothing until 304.4 s, and an exact seek to the
/// same position showed the right line at once.
final class SubtitleLookbackTests: XCTestCase {
    func testPostponingAfterASeekNeedsLinesThatWereNeverRead() {
        var lookback = SubtitleLookback()
        lookback.didLoadFile()
        lookback.didSeek(to: 300)
        lookback.didSetDelay(8)
        XCTAssertTrue(lookback.needsResync(at: 301.5))
        lookback.didSeek(to: 301.5)
        XCTAssertFalse(lookback.needsResync(at: 301.5))
        // Going further back needs another read; coming back does not.
        lookback.didSetDelay(9)
        XCTAssertTrue(lookback.needsResync(at: 301.5))
        lookback.didSetDelay(1)
        XCTAssertFalse(lookback.needsResync(at: 301.5))
    }

    func testSmallStepsDuringPlaybackNeverSeek() {
        var lookback = SubtitleLookback()
        lookback.didSeek(to: 300)
        for step in 1...20 {
            lookback.didSetDelay(Double(step) * 0.1)
            XCTAssertFalse(lookback.needsResync(at: 310))
        }
    }

    /// PGS: after playing from 300 s to 305 s, +4 showed nothing until a seek.
    func testImageLinesNeedAReadForEveryLaterStart() {
        var lookback = SubtitleLookback()
        lookback.didSeek(to: 300)
        lookback.didSetDelay(4)
        XCTAssertFalse(lookback.needsResync(at: 305))
        XCTAssertTrue(lookback.needsResync(at: 305, isImage: true))
        lookback.didSeek(to: 305)
        XCTAssertFalse(lookback.needsResync(at: 306, isImage: true))
        // Moving earlier skips past lines, so coming back needs a read again.
        lookback.didSetDelay(1)
        XCTAssertFalse(lookback.needsResync(at: 306, isImage: true))
        lookback.didSetDelay(3)
        XCTAssertTrue(lookback.needsResync(at: 306, isImage: true))
    }

    func testNothingExistsBeforeTheStartOfTheFile() {
        var lookback = SubtitleLookback()
        lookback.didLoadFile()
        lookback.didSetDelay(5)
        XCTAssertFalse(lookback.needsResync(at: 3))
    }

    func testShowingEarlierNeverNeedsAResync() {
        var lookback = SubtitleLookback()
        lookback.didSeek(to: 300)
        lookback.didSetDelay(-60)
        XCTAssertFalse(lookback.needsResync(at: 300))
        // The seek itself must not claim lines ahead of the target as covered.
        lookback.didSeek(to: 300)
        XCTAssertFalse(lookback.needsResync(at: 300))
    }

    func testSwitchedOnTrackHasNothingRead() {
        var lookback = SubtitleLookback()
        lookback.didSwitchTrack()
        lookback.didSetDelay(1)
        XCTAssertTrue(lookback.needsResync(at: 500))
        lookback.didSeek(to: 500)
        XCTAssertFalse(lookback.needsResync(at: 500))
        lookback.didLoadFile()
        XCTAssertFalse(lookback.needsResync(at: 1))
    }
}

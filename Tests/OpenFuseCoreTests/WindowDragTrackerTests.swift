import CoreGraphics
import XCTest
@testable import OpenFuseCore

final class WindowDragTrackerTests: XCTestCase {
    func testStillPressIsAClick() {
        var tracker = WindowDragTracker()
        tracker.press(at: CGPoint(x: 100, y: 100))
        XCTAssertTrue(tracker.release())
        XCTAssertEqual(tracker.phase, .idle)
    }

    func testJitterBelowThresholdIsStillAClick() {
        var tracker = WindowDragTracker()
        tracker.press(at: CGPoint(x: 100, y: 100))
        XCTAssertFalse(tracker.move(to: CGPoint(x: 102, y: 101)))
        XCTAssertTrue(tracker.release())
    }

    func testDragStartsOnceAndIsNeverAClick() {
        var tracker = WindowDragTracker()
        tracker.press(at: CGPoint(x: 100, y: 100))
        XCTAssertTrue(tracker.move(to: CGPoint(x: 100, y: 97)))
        XCTAssertFalse(tracker.move(to: CGPoint(x: 200, y: 200)))
        // Back at the start: still a drag.
        XCTAssertFalse(tracker.move(to: CGPoint(x: 100, y: 100)))
        XCTAssertFalse(tracker.release())
    }

    func testSlowDragIsMeasuredFromThePress() {
        var tracker = WindowDragTracker()
        tracker.press(at: .zero)
        XCTAssertFalse(tracker.move(to: CGPoint(x: 1, y: 0)))
        XCTAssertFalse(tracker.move(to: CGPoint(x: 2, y: 0)))
        XCTAssertTrue(tracker.move(to: CGPoint(x: 3, y: 0)))
    }

    func testMovesAndReleasesWithoutAPressDoNothing() {
        var tracker = WindowDragTracker()
        XCTAssertFalse(tracker.move(to: CGPoint(x: 50, y: 50)))
        XCTAssertFalse(tracker.release())
    }

    func testNextPressStartsFresh() {
        var tracker = WindowDragTracker()
        tracker.press(at: .zero)
        _ = tracker.move(to: CGPoint(x: 10, y: 0))
        _ = tracker.release()
        tracker.press(at: CGPoint(x: 10, y: 0))
        XCTAssertTrue(tracker.release())
    }
}

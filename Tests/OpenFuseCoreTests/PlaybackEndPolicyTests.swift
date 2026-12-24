import XCTest
@testable import OpenFuseCore

final class PlaybackEndPolicyTests: XCTestCase {
    private func verdict(
        remote: Bool = true, _ position: Double, of duration: Double,
        bytes: Int64? = nil, size: Int64? = nil, format: String? = nil
    ) -> PlaybackEndPolicy.Verdict {
        PlaybackEndPolicy.verdict(
            isRemote: remote,
            end: PlaybackEndSnapshot(
                position: position, duration: duration, bytePosition: bytes, byteSize: size, fileFormat: format
            )
        )
    }

    /// Values mpv reported when the fixture server was killed.
    func testDroppedStreamIsInterrupted() {
        XCTAssertEqual(verdict(6.958, of: 40.021, bytes: 3_756_342, size: 21_573_656, format: "mkv"), .interrupted)
        XCTAssertEqual(verdict(6.958, of: 40, bytes: 3_779_912, size: 21_578_457, format: "mov,mp4,m4a,3gp,3g2,mj2"), .interrupted)
    }

    /// Values mpv reported at the real end; E03 keeps its index at the end.
    func testRealEndIsFinished() {
        XCTAssertEqual(verdict(39.958, of: 40.021, bytes: 21_572_464, size: 21_573_656, format: "mkv"), .finished)
        XCTAssertEqual(verdict(39.958, of: 40, bytes: 21_550_891, size: 21_578_457), .finished)
    }

    func testLocalFileAlwaysFinishes() {
        XCTAssertEqual(verdict(remote: false, 18, of: 40, bytes: 1, size: 21_573_656), .finished)
        XCTAssertEqual(verdict(remote: false, 18, of: 0), .finished)
    }

    func testWrongDurationFinishesWhenWholeFileWasRead() {
        // A file cut short on the server still carries its old duration.
        XCTAssertEqual(verdict(18.5, of: 40.021, bytes: 9_990_405, size: 10_000_000), .finished)
        // A longer picture than announced.
        XCTAssertEqual(verdict(50, of: 40, bytes: 9_990_405, size: 10_000_000), .finished)
    }

    func testSlightlyWrongDurationWithoutByteCount() {
        XCTAssertEqual(verdict(7_190, of: 7_200), .finished)
        XCTAssertEqual(verdict(38.5, of: 40), .finished)
        XCTAssertEqual(verdict(7_100, of: 7_200), .interrupted)
        XCTAssertEqual(verdict(0, of: 40), .interrupted)
    }

    func testUnknownDuration() {
        XCTAssertEqual(verdict(600, of: 0), .finished)
        XCTAssertEqual(verdict(600, of: 0, bytes: 999_000_000, size: 1_000_000_000), .finished)
        XCTAssertEqual(verdict(600, of: 0, bytes: 400_000_000, size: 1_000_000_000), .interrupted)
    }

    func testLargeTrailingIndexCountsAsRead() {
        XCTAssertEqual(verdict(5_000, of: 7_200, bytes: 3_990_000_000, size: 4_000_000_000), .finished)
        XCTAssertEqual(verdict(5_000, of: 7_200, bytes: 3_900_000_000, size: 4_000_000_000), .interrupted)
    }

    /// Segment offsets must not pass for "the whole playlist was read".
    func testPlaylistAndImplausibleOffsetsAreIgnored() {
        XCTAssertEqual(verdict(100, of: 1_400, bytes: 900, size: 1_000, format: "hls"), .interrupted)
        XCTAssertEqual(verdict(100, of: 1_400, bytes: 5_000, size: 1_000), .interrupted)
        XCTAssertEqual(verdict(1_399, of: 1_400, bytes: 5_000, size: 1_000, format: "hls"), .finished)
    }
}

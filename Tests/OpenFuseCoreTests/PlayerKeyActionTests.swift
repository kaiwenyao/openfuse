import XCTest
@testable import OpenFuseCore

final class PlayerKeyActionTests: XCTestCase {
    func testShiftRightChangesEpisode() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.rightArrow, modifiers: .shift, canNext: true, canPrevious: false),
            .nextEpisode
        )
    }

    func testShiftLeftChangesEpisode() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.leftArrow, modifiers: .shift, canNext: false, canPrevious: true),
            .previousEpisode
        )
    }

    func testBareRightSkipsForward() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.rightArrow, modifiers: [], canNext: true, canPrevious: true),
            .skipForward
        )
    }

    func testBareLeftSkipsBack() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.leftArrow, modifiers: [], canNext: true, canPrevious: true),
            .skipBack
        )
    }

    func testShiftRightDoesNothingWithoutNextEpisode() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.rightArrow, modifiers: .shift, canNext: false, canPrevious: true),
            .none
        )
    }

    func testShiftLeftDoesNothingWithoutPreviousEpisode() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.leftArrow, modifiers: .shift, canNext: true, canPrevious: false),
            .none
        )
    }

    func testShiftUpIsLeftForTheSystem() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.upArrow, modifiers: .shift, canNext: true, canPrevious: true),
            .none
        )
    }

    func testBareUpAndDownChangeVolume() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.upArrow, modifiers: [], canNext: false, canPrevious: false),
            .volumeUp
        )
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.downArrow, modifiers: [], canNext: false, canPrevious: false),
            .volumeDown
        )
    }

    func testSpaceTogglesPlayback() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.space, modifiers: [], canNext: false, canPrevious: false),
            .togglePlayPause
        )
    }

    func testCommandAndOptionArrowsAreLeftForTheSystem() {
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.rightArrow, modifiers: .command, canNext: true, canPrevious: true),
            .none
        )
        XCTAssertEqual(
            PlayerKeyAction.resolve(keyCode: PlayerKeyAction.upArrow, modifiers: .option, canNext: true, canPrevious: true),
            .none
        )
    }

    func testSubtitleTimingKeys() {
        func action(_ key: Int, _ modifiers: PlayerKeyModifiers) -> PlayerKeyAction {
            PlayerKeyAction.resolve(keyCode: key, modifiers: modifiers, canNext: true, canPrevious: true)
        }
        XCTAssertEqual(action(PlayerKeyAction.z, []), .shiftSubtitles(-0.1))
        XCTAssertEqual(action(PlayerKeyAction.x, []), .shiftSubtitles(0.1))
        XCTAssertEqual(action(PlayerKeyAction.z, .shift), .shiftSubtitles(-1))
        XCTAssertEqual(action(PlayerKeyAction.x, .shift), .shiftSubtitles(1))
        // ⌘Z / ⌘X stay undo and cut.
        XCTAssertEqual(action(PlayerKeyAction.z, .command), .none)
        XCTAssertEqual(action(PlayerKeyAction.x, .command), .none)
    }
}

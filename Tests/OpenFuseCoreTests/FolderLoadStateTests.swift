import XCTest
@testable import OpenFuseCore

final class FolderLoadStateTests: XCTestCase {
    private typealias State = FolderLoadState<String>

    func testClickIsBusyImmediatelyAndMarksOnlyThatFolder() {
        var state = State()
        XCTAssertFalse(state.isBusy)
        XCTAssertTrue(state.enter("Movies", itemID: "Movies"))
        XCTAssertTrue(state.isBusy)
        XCTAssertTrue(state.isLoading("Movies"))
        XCTAssertFalse(state.isLoading("Shows"))
    }

    func testDoubleClickAndOtherFolderAreRefusedWhileBusy() {
        var state = State()
        state.enter("Movies", itemID: "Movies")
        let first = state.request
        let generation = state.generation
        XCTAssertFalse(state.enter("Movies", itemID: "Movies"))
        XCTAssertFalse(state.enter("Shows", itemID: "Shows"))
        XCTAssertEqual(state.request, first)
        XCTAssertEqual(state.generation, generation, "a refused click must not restart the request")
    }

    func testFinishUnblocksOnceAndKeepsTheGeneration() throws {
        var state = State()
        state.enter("Movies", itemID: "Movies")
        let id = try XCTUnwrap(state.request?.id)
        let generation = state.generation
        XCTAssertEqual(state.finish(id)?.target, "Movies")
        XCTAssertFalse(state.isBusy)
        XCTAssertEqual(state.generation, generation)
        XCTAssertNil(state.finish(id))
        XCTAssertTrue(state.enter("Shows", itemID: "Shows"))
    }

    func testCancelUnblocksAndIgnoresTheLateResponse() throws {
        var state = State()
        state.enter("Slow", itemID: "Slow")
        let late = try XCTUnwrap(state.request?.id)
        let generation = state.generation
        XCTAssertEqual(state.cancel()?.target, "Slow")
        XCTAssertFalse(state.isBusy)
        XCTAssertNotEqual(state.generation, generation, "the running task must be cancelled")
        XCTAssertNil(state.finish(late))
        XCTAssertNil(state.cancel())

        // The same folder again: only the new response counts.
        state.enter("Slow", itemID: "Slow")
        XCTAssertNil(state.finish(late))
        XCTAssertTrue(state.isBusy)
        XCTAssertNotNil(state.finish(try XCTUnwrap(state.request?.id)))
    }

    func testSupersededResponseDoesNotUnblockTheNewerRequest() throws {
        var state = State()
        state.supersede(with: "A", kind: .reload)
        let old = try XCTUnwrap(state.request?.id)
        state.supersede(with: "", kind: .leave)
        XCTAssertNil(state.finish(old))
        XCTAssertTrue(state.isBusy)
        XCTAssertEqual(state.finish(try XCTUnwrap(state.request?.id))?.target, "")
    }

    func testBackCancelsAnEnteredFolder() {
        var state = State()
        state.enter("A/B", itemID: "A/B")
        XCTAssertEqual(state.backStep(current: "A"), .cancel)
    }

    func testBackNeverTrapsWhenAReloadOrTheParentHangs() {
        var state = State()
        XCTAssertEqual(state.backStep(current: "A/B"), .up(from: "A/B"))
        state.supersede(with: "A/B", kind: .reload)
        XCTAssertEqual(state.backStep(current: "A/B"), .up(from: "A/B"))
        // The parent hangs as well: the next press continues from there.
        state.supersede(with: "A", kind: .leave)
        XCTAssertEqual(state.backStep(current: "A/B"), .up(from: "A"))
    }
}

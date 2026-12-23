import Foundation

/// The one busy state of a remote browser while a directory listing is loading.
///
/// The browser used to change its path on click and only become busy once
/// SwiftUI had re-rendered and started the load, so a second click in that gap
/// landed on a folder of the old page. Here the click itself makes the state
/// busy, the page keeps showing the old folder, and the target is applied only
/// when its listing has arrived. That makes cancelling free: nothing changed
/// yet, so there is nothing to load again.
///
/// Pure value type; the views own the request and report back with its id.
public struct FolderLoadState<Target: Equatable & Sendable>: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Into a folder on screen. Back cancels it.
        case enter
        /// Towards the root (back button, path bar). Back goes one level further,
        /// so a parent that never answers cannot hold the user in place.
        case leave
        /// The folder on screen again (first load, refresh, retry).
        case reload
    }

    public struct Request: Equatable, Sendable, Identifiable {
        public let id: Int
        public let target: Target
        public let kind: Kind
        /// The clicked folder, which shows the progress.
        public let itemID: String?
    }

    public enum BackStep: Equatable, Sendable {
        /// Stay on the folder that is on screen and drop the request.
        case cancel
        /// Go to the parent of this target.
        case up(from: Target)
    }

    public private(set) var request: Request?
    /// Changes when a request starts or is cancelled, not when it finishes: a
    /// `.task(id:)` keyed on it cancels exactly the requests that are obsolete.
    public private(set) var generation = 0

    public init() {}

    public var isBusy: Bool { request != nil }

    public func isLoading(_ itemID: String) -> Bool { request?.itemID == itemID }

    /// A click on a folder. Refused while anything else is loading.
    @discardableResult
    public mutating func enter(_ target: Target, itemID: String) -> Bool {
        guard !isBusy else { return false }
        start(target, kind: .enter, itemID: itemID)
        return true
    }

    /// Back, refresh and retry: replaces whatever is in flight.
    public mutating func supersede(with target: Target, kind: Kind) {
        start(target, kind: kind, itemID: nil)
    }

    /// Drops the request; its response no longer matches and is ignored.
    @discardableResult
    public mutating func cancel() -> Request? {
        guard let dropped = request else { return nil }
        request = nil
        generation += 1
        return dropped
    }

    /// Ends the request and unblocks, whatever the outcome was. Returns nil for
    /// a response that was cancelled or superseded, which must be ignored.
    public mutating func finish(_ id: Int) -> Request? {
        guard let current = request, current.id == id else { return nil }
        request = nil
        return current
    }

    /// What the back button does now, with `current` on screen.
    public func backStep(current: Target) -> BackStep {
        switch request?.kind {
        case .enter: return .cancel
        case .leave: return .up(from: request?.target ?? current)
        case .reload, nil: return .up(from: current)
        }
    }

    private mutating func start(_ target: Target, kind: Kind, itemID: String?) {
        generation += 1
        request = Request(id: generation, target: target, kind: kind, itemID: itemID)
    }
}

import CoreGraphics

/// Tells a click on the picture from a press that drags the window.
///
/// A hand never holds a mouse perfectly still, so the press only becomes a drag
/// once the pointer has travelled `threshold` points. It then stays a drag, even
/// if the pointer returns to where it started, so releasing it is never a click.
public struct WindowDragTracker: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case pressed(CGPoint)
        case dragging
    }

    public static let threshold: CGFloat = 3

    public private(set) var phase: Phase = .idle

    public init() {}

    public mutating func press(at point: CGPoint) {
        phase = .pressed(point)
    }

    /// Returns true exactly once per press: when it turns into a drag.
    public mutating func move(to point: CGPoint) -> Bool {
        guard case let .pressed(start) = phase,
              hypot(point.x - start.x, point.y - start.y) >= Self.threshold
        else { return false }
        phase = .dragging
        return true
    }

    /// Returns true when the press was a plain click.
    public mutating func release() -> Bool {
        defer { phase = .idle }
        if case .pressed = phase { return true }
        return false
    }
}

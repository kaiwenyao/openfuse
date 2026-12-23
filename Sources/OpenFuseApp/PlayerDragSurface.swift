import AppKit
import OpenFuseCore
import SwiftUI

/// The bare picture and letterbox as a mouse target: press and move drags the
/// window, a plain click calls `onClick`. It never touches playback.
///
/// This is an AppKit view because `NSWindow.performDrag(with:)` needs the real
/// mouse-down event; the window server then moves the window, so tiling,
/// snapping and other displays behave as they do from a title bar.
struct PlayerDragSurface: NSViewRepresentable {
    var onClick: () -> Void
    var onDragChanged: (Bool) -> Void

    func makeNSView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: SurfaceView, context: Context) {
        nsView.onClick = onClick
        nsView.onDragChanged = onDragChanged
    }

    final class SurfaceView: NSView {
        var onClick: (() -> Void)?
        var onDragChanged: ((Bool) -> Void)?
        private var tracker = WindowDragTracker()
        private var downEvent: NSEvent?
        private var releaseTimer: Timer?

        /// The drag is started explicitly below, once the press has moved.
        override var mouseDownCanMoveWindow: Bool { false }

        /// Like a title bar, the picture can be dragged while another app is
        /// active. Safe because a click here has no effect on playback.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            endDrag()
            downEvent = event
            tracker.press(at: event.locationInWindow)
        }

        override func mouseDragged(with event: NSEvent) {
            // Checked before the tracker: a full-screen window cannot move, so a
            // click that slips a few points there is still a click.
            guard let window, let downEvent,
                  !window.styleMask.contains(.fullScreen),
                  tracker.move(to: event.locationInWindow)
            else { return }
            onDragChanged?(true)
            // The window server takes over from here and usually swallows the
            // mouse-up, so the end of the drag is read from the button state.
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    if NSEvent.pressedMouseButtons & 1 == 0 { self?.endDrag() }
                }
            }
            releaseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            window.performDrag(with: downEvent)
        }

        override func mouseUp(with event: NSEvent) {
            let clicked = tracker.release()
            endDrag()
            if clicked { onClick?() }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { endDrag() }
            super.viewWillMove(toWindow: newWindow)
        }

        private func endDrag() {
            downEvent = nil
            _ = tracker.release()
            guard let releaseTimer else { return }
            releaseTimer.invalidate()
            self.releaseTimer = nil
            onDragChanged?(false)
        }
    }
}

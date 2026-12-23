import AppKit
import SwiftUI

/// Forces the hosting window into the dark Aqua appearance for as long as the
/// player is on screen.
///
/// OpenFuse defaults to the light theme (0.4.0). The player surface is black,
/// but AppKit draws borderless `Menu` labels, `NSButton` images and the
/// `Slider` track with `labelColor`/`controlTextColor` — black in light mode.
/// That made the subtitle, audio and speed menus of the control bar invisible
/// (the click targets were still there). SwiftUI's `foregroundStyle` does not
/// reach those AppKit-drawn pieces, so the window appearance is switched while
/// the player is mounted and restored to the user's theme afterwards.
///
/// It also runs the picture underneath a transparent title bar and lets the
/// close/minimise/zoom buttons come and go with the player controls.
struct PlayerChromeHost: NSViewRepresentable {
    var controlsVisible: Bool

    func makeNSView(context: Context) -> NSView {
        let view = AppearanceView()
        view.controlsVisible = controlsVisible
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? AppearanceView)?.controlsVisible = controlsVisible
    }
}

private final class AppearanceView: NSView {
    private weak var hostWindow: NSWindow?
    private var savedTitleBar: (transparent: Bool, title: NSWindow.TitleVisibility, fullSize: Bool)?
    private var updateObserver: NSObjectProtocol?
    private var wasFullScreen = false

    var controlsVisible = true {
        didSet { if controlsVisible != oldValue { applyWindowButtons(animated: true) } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        hostWindow = window
        // SwiftUI's window-level `preferredColorScheme` from the root view wins
        // over a nested preference, so the player drives the app appearance
        // directly. This is what turns the titlebar dark as well; the menus and
        // symbol buttons are AppKit-drawn and follow it.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        window.appearance = NSAppearance(named: .darkAqua)
        if savedTitleBar == nil {
            savedTitleBar = (
                window.titlebarAppearsTransparent,
                window.titleVisibility,
                window.styleMask.contains(.fullSizeContentView)
            )
        }
        applyTitleBar()
        // SwiftUI rewrites these when it swaps the browsing toolbar out.
        updateObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didUpdateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTitleBar() }
        }
        applyWindowButtons(animated: false)
        if ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_GL"] != nil {
            FileHandle.standardError.write(Data("[gl] chrome host attached, window appearance=\(window.appearance?.name.rawValue ?? "nil") nsapp=\(NSApp.appearance?.name.rawValue ?? "nil")\n".utf8))
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if let updateObserver { NotificationCenter.default.removeObserver(updateObserver) }
            updateObserver = nil
            restoreTitleBar()
            let theme = AppTheme.stored
            NSApp.appearance = theme.appearance
            (hostWindow ?? self.window)?.appearance = theme.appearance
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func applyTitleBar() {
        guard let window = hostWindow else { return }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if isFullScreen != wasFullScreen {
            wasFullScreen = isFullScreen
            applyWindowButtons(animated: false)
        }
    }

    private func restoreTitleBar() {
        guard let window = hostWindow, let saved = savedTitleBar else { return }
        savedTitleBar = nil
        window.titlebarAppearsTransparent = saved.transparent
        window.titleVisibility = saved.title
        if !saved.fullSize { window.styleMask.remove(.fullSizeContentView) }
        setWindowButtons(alpha: 1, animated: false)
    }

    private func applyWindowButtons(animated: Bool) {
        setWindowButtons(alpha: controlsVisible ? 1 : 0, animated: animated)
    }

    private func setWindowButtons(alpha: CGFloat, animated: Bool) {
        // Fullscreen owns its own title bar and reveals it on demand.
        let isFullScreen = hostWindow?.styleMask.contains(.fullScreen) == true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = hostWindow?.standardWindowButton(kind) else { continue }
            let target = isFullScreen ? 1 : alpha
            if animated, !Theme.reduceMotion {
                button.animator().alphaValue = target
            } else {
                button.alphaValue = target
            }
        }
    }

    override var isOpaque: Bool { false }

    /// Never intercept clicks; the control overlay above must keep receiving
    /// them (see `MPVVideoView.hitTest`).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

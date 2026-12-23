import AppKit

/// Acceptance hook (`OPENFUSE_UI_SCRIPT`): drives this process through its own
/// accessibility tree and window events, without the shared mouse, keyboard
/// focus or the accessibility permission an external script would need.
///
/// Steps are separated by `;`. Labels match a substring of a button's label.
///
///     wait:<seconds>     press:<label>    VoiceOver activation
///     click:<label>      double:<label>   mouse events posted to the window
///     choose:<picker label>=<item title>
///     sidebar:<row>      dump:<name>      shot:<path>
///
/// Every step appends one line to `Acceptance/ui-script.jsonl`; `dump` lists the
/// buttons with their enabled state and value.
@MainActor
enum AcceptanceUIScript {
    static func runIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment["OPENFUSE_UI_SCRIPT"], !raw.isEmpty else { return }
        Task {
            for step in raw.split(separator: ";") {
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                await run(parts[0], parts.count > 1 ? parts[1] : "")
            }
        }
    }

    private static func run(_ command: String, _ argument: String) async {
        var line: [String: Any] = ["step": "\(command):\(argument)", "time": Date().timeIntervalSince1970]
        switch command {
        case "wait":
            try? await Task.sleep(nanoseconds: UInt64((Double(argument) ?? 0) * 1_000_000_000))
            return
        case "press":
            let button = buttons().first { label($0).contains(argument) }
            line["found"] = button != nil
            line["enabled"] = button?.isAccessibilityEnabled() ?? false
            line["performed"] = button?.accessibilityPerformPress() ?? false
        case "click", "double":
            let button = buttons().first { label($0).contains(argument) }
            line["found"] = button != nil
            line["enabled"] = button?.isAccessibilityEnabled() ?? false
            if let button { click(button, count: command == "double" ? 2 : 1) }
        case "choose":
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            let popUp = elements(.popUpButton).first { label($0).contains(parts[0]) }
            line["found"] = popUp != nil
            line["enabled"] = popUp?.isAccessibilityEnabled() ?? false
            if let popUp, parts.count == 2 { choose(parts[1], from: popUp) }
        case "sidebar":
            // Selecting the row is what a click does; the list reports it itself.
            func outline(in view: NSView) -> NSOutlineView? {
                (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(outline).first
            }
            let list = mainWindow?.contentView.flatMap(outline)
            line["found"] = list != nil
            if let list, let row = Int(argument) { list.selectRowIndexes([row], byExtendingSelection: false) }
        case "shot":
            AppModel.shared.captureUI(to: URL(fileURLWithPath: argument))
        default:
            line["title"] = mainWindow?.title ?? ""
            line["pickers"] = elements(.popUpButton).map { "\(label($0)) \($0.isAccessibilityEnabled() ? "on" : "OFF")" }
            line["buttons"] = buttons().map { button -> [String: Any] in
                [
                    "label": label(button),
                    "enabled": button.isAccessibilityEnabled(),
                    "value": button.accessibilityValue().map { "\($0)" } ?? "",
                ]
            }
        }
        write(line)
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.filter(\.isVisible).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// The menu tracks in a nested run loop as soon as it is pressed, so the item
    /// is picked from the notification that opens it.
    private static func choose(_ title: String, from popUp: NSAccessibilityProtocol) {
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
        ) { note in
            if let token { NotificationCenter.default.removeObserver(token) }
            guard let menu = note.object as? NSMenu else { return }
            menu.cancelTrackingWithoutAnimation()
            let index = menu.indexOfItem(withTitle: title)
            if index >= 0 { menu.performActionForItem(at: index) }
        }
        _ = popUp.accessibilityPerformPress()
    }

    private static func label(_ element: NSAccessibilityProtocol) -> String {
        [element.accessibilityLabel(), element.accessibilityTitle()].compactMap { $0 }.joined(separator: " ")
    }

    private static func buttons() -> [NSAccessibilityProtocol] { elements(.button) + elements(.link) }

    private static func elements(_ role: NSAccessibility.Role) -> [NSAccessibilityProtocol] {
        guard let mainWindow else { return [] }
        var found: [NSAccessibilityProtocol] = []
        func visit(_ element: Any, depth: Int) {
            guard depth < 80, let element = accessible(element) else { return }
            if element.accessibilityRole() == role { found.append(element) }
            for child in element.accessibilityChildren() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(mainWindow, depth: 0)
        return found
    }

    /// SwiftUI's nodes implement the accessibility methods without declaring the
    /// protocol, so a plain cast skips everything SwiftUI draws.
    private static func accessible(_ element: Any) -> NSAccessibilityProtocol? {
        if let element = element as? NSAccessibilityProtocol { return element }
        let object = element as AnyObject
        guard object.responds(to: #selector(NSAccessibilityProtocol.accessibilityChildren)),
              object.responds(to: #selector(NSAccessibilityProtocol.accessibilityRole)),
              object.responds(to: #selector(NSAccessibilityProtocol.isAccessibilityEnabled)),
              object.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) else { return nil }
        return unsafeBitCast(object, to: NSAccessibilityProtocol.self)
    }

    private static func click(_ element: NSAccessibilityProtocol, count: Int) {
        guard let window = mainWindow else { return }
        let frame = element.accessibilityFrame()
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        for number in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: number, pressure: type == .leftMouseDown ? 1 : 0
                ) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func write(_ line: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let url = AppModel.shared.acceptanceDirectory().appendingPathComponent("ui-script.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

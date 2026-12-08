import AppKit

/// Single funnel for screen-reader announcements.
///
/// `aria-live` has no direct SwiftUI equivalent on macOS, so the platform call is
/// `NSAccessibility.post(_:notification:.announcementRequested,userInfo:)`. Before
/// this file there were **zero** call sites in the app: the status toast, form
/// errors, volume changes and the buffering HUD were visual-only, which meant a
/// VoiceOver user got silence exactly when something went wrong.
///
/// The web guidance behind the shape:
/// - *one polite channel and one assertive channel per page* — hence `priority`;
/// - *debounce frequently-changing regions* — holding ↑ posts one announcement,
///   not thirty;
/// - *use assertive only for critical, time-sensitive updates* — connection loss
///   and credential failures, not "volume 45%".
@MainActor
enum AccessibilityAnnouncer {
    enum Priority {
        /// Toast / banner equivalent. Announced at the next graceful break.
        case standard
        /// Modal / alert equivalent. Interrupts.
        case critical

        fileprivate var level: NSAccessibilityPriorityLevel {
            switch self {
            case .standard: return .medium
            case .critical: return .high
            }
        }

        fileprivate var delay: TimeInterval {
            switch self {
            case .standard: return 0.30
            case .critical: return 0
            }
        }
    }

    /// Only the newest standard message survives the debounce window.
    private static var pending: DispatchWorkItem?

    static func announce(_ message: String, priority: Priority = .standard) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        pending?.cancel()

        let work = DispatchWorkItem {
            let element: Any = NSApp.keyWindow?.contentView ?? NSApp
            NSAccessibility.post(
                element: element,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: priority.level.rawValue
                ]
            )
        }

        if priority.delay <= 0 {
            // Critical messages interrupt: queueing behind a debounce would let
            // the user act on stale information.
            work.perform()
        } else {
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + priority.delay, execute: work)
        }
    }
}

import SwiftUI

/// Shared look of a folder page while a listing is loading: every card is
/// disabled and dimmed, the clicked one stays bright and shows the progress.
///
/// Clicks are refused from the first moment; only the drawing eases in, so a
/// listing that arrives within a few frames does not flash the page.
private struct FolderBlockedModifier: ViewModifier {
    let blocked: Bool
    let isLoading: Bool

    func body(content: Content) -> some View {
        content
            .disabled(blocked)
            .opacity(blocked && !isLoading ? 0.5 : 1)
            .animation(Theme.reduceMotion ? nil : .easeOut(duration: 0.18), value: blocked)
            .accessibilityValue(isLoading ? "正在打开" : "")
    }
}

/// Spinner over the artwork of the clicked folder. An overlay, so nothing moves.
private struct FolderProgressModifier: ViewModifier {
    let isLoading: Bool

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(12)
                        .floatingCapsule()
                        .transition(.opacity)
                }
            }
            .animation(Theme.reduceMotion ? nil : .easeOut(duration: 0.18), value: isLoading)
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func folderBlocked(_ blocked: Bool, isLoading: Bool = false) -> some View {
        modifier(FolderBlockedModifier(blocked: blocked, isLoading: isLoading))
    }

    func folderProgress(_ isLoading: Bool) -> some View {
        modifier(FolderProgressModifier(isLoading: isLoading))
    }
}

/// What VoiceOver hears. Standard messages are debounced by the announcer, so a
/// fast load only says where the user arrived.
@MainActor
enum FolderAnnouncement {
    static func opening(_ name: String) { AccessibilityAnnouncer.announce("正在打开 \(name)") }
    static func opened(_ name: String, count: Int) { AccessibilityAnnouncer.announce("已打开 \(name)，\(count) 项") }
    static func cancelled() { AccessibilityAnnouncer.announce("已取消打开") }
    static func failed(_ message: String) { AccessibilityAnnouncer.announce(message, priority: .critical) }
}

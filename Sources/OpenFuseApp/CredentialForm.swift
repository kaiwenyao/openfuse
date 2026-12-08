import SwiftUI

/// Presentation shared by every credential sheet.
///
/// The four forms (WebDAV, Jellyfin/Emby, Plex, SMB) had drifted: Plex and SMB
/// swapped the submit button's *title* to show progress while WebDAV and
/// Jellyfin hung a spinner next to an unchanged title, and only two of them
/// showed an inline error at all. These two helpers exist so the busy state and
/// the error line cannot diverge again — the layouts stay with each sheet,
/// because the fields differ.
enum CredentialForm {
    /// Title of the primary button. Kept constant while submitting so the
    /// button cannot change width under the pointer; `CredentialFormBusy` shows
    /// the progress separately.
    struct SubmitLabel: View {
        let title: String
        let busy: Bool

        var body: some View {
            HStack(spacing: 6) {
                Text(title)
                if busy {
                    ProgressView().controlSize(.mini)
                }
            }
        }
    }

    /// Inline error line. Announced when it appears, and marked as a live
    /// region for assistive technology — the previous bare red `Text` was
    /// silent.
    struct ErrorLine: View {
        let message: String?

        var body: some View {
            if let message, !message.isEmpty {
                Text(message)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("错误：\(message)")
                    .onAppear {
                        AccessibilityAnnouncer.announce(message, priority: .critical)
                    }
            }
        }
    }
}

/// Marks a credential sheet as dirty so Esc / click-outside cannot silently
/// throw away a half-typed server URL, username and password. `macOS 14` has
/// `interactiveDismissDisabled(_:)`, which the app used nowhere.
struct DiscardProtection: ViewModifier {
    let isDirty: Bool

    func body(content: Content) -> some View {
        content.interactiveDismissDisabled(isDirty)
    }
}

extension View {
    func protectTypedCredentials(_ isDirty: Bool) -> some View {
        modifier(DiscardProtection(isDirty: isDirty))
    }
}

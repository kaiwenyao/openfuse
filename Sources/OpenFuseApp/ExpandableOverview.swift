import SwiftUI

/// A synopsis that starts clamped to a few lines and opens to its full text on
/// request. Every work and episode page shares it, so a long overview is never
/// cut off with no way to read it.
///
/// `collapsedLines` is the resting density of the page the text sits on. The
/// toggle only appears when the text really overflows those lines, which is
/// measured rather than guessed, so a two-line synopsis never grows a
/// pointless "展开简介". `resetID` collapses the text again when the page shows
/// a different work, episode or language.
struct ExpandableOverview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    var collapsedLines: Int = 4
    var fontSize: CGFloat = 12
    var color: Color = Theme.secondary
    var lineSpacing: CGFloat = 0
    var resetID: String = ""
    var toggleColor: Color = Theme.accent
    /// Reports every expand/collapse (acceptance hooks listen for it).
    var onToggle: ((Bool) -> Void)? = nil

    /// Acceptance hook: `OPENFUSE_EXPAND_OVERVIEW=<n>` expands the n-th
    /// overview on screen (1-based, in layout order) once it overflows.
    var autoExpandRank: Int = 0

    @State private var isExpanded = false
    /// Sticky: once the text has been seen to overflow it keeps the toggle,
    /// because an expanded text is as tall as itself and would otherwise read
    /// as "fits" and take the collapse button away.
    @State private var overflows = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @State private var autoExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: fontSize))
                .foregroundStyle(color)
                .lineSpacing(lineSpacing)
                .lineLimit(isExpanded ? nil : collapsedLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    // The same text unclamped: when it is taller than the text
                    // on screen, the toggle has something to reveal.
                    Text(text)
                        .font(.system(size: fontSize))
                        .lineSpacing(lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(nil)
                        .hidden()
                        .background(GeometryReader { full in
                            Color.clear.preference(key: FullHeightKey.self, value: full.size.height)
                        })
                }
                .background(GeometryReader { shown in
                    Color.clear.preference(key: ShownHeightKey.self, value: shown.size.height)
                })
            if overflows {
                Button(isExpanded ? "收起简介" : "展开简介") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded.toggle() }
                    onToggle?(isExpanded)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(toggleColor)
                .accessibilityLabel(isExpanded ? "收起简介" : "展开简介")
            }
        }
        .onPreferenceChange(FullHeightKey.self) { value in
            fullHeight = value
            measureOverflow()
        }
        .onPreferenceChange(ShownHeightKey.self) { value in
            shownHeight = value
            measureOverflow()
        }
        .onChange(of: resetID) { _, _ in
            isExpanded = false
            overflows = false
        }
        .onChange(of: overflows) { _, overflows in
            guard overflows, !autoExpanded, autoExpandRank > 0,
                  let wanted = ProcessInfo.processInfo.environment["OPENFUSE_EXPAND_OVERVIEW"],
                  Int(wanted) == autoExpandRank else { return }
            autoExpanded = true
            isExpanded = true
            onToggle?(true)
        }
    }

    /// Only measured while collapsed: expanded, the shown height equals the
    /// full height by construction.
    private func measureOverflow() {
        guard !isExpanded else { return }
        // A point of tolerance: the clamped text can be a hair shorter than
        // the full text purely from rounding, and that is not an overflow.
        if fullHeight > shownHeight + 1 { overflows = true }
    }
}

private struct FullHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ShownHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

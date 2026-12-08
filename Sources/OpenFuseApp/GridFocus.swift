import SwiftUI

/// Roving arrow-key focus for a grid of cards.
///
/// Before this, every grid in the app was a `LazyVGrid` of plain `Button`s: the
/// arrow keys only scrolled, so reaching item 40 of a 300-item folder meant 40
/// `Tab` presses. The repo had already recorded it as a deferred 0.9.14 item.
///
/// The modifier is attached to each card and shares one `@FocusState` value, so
/// focus behaves like a single roving tab stop: `←`/`→` walk the reading order
/// and `↑`/`↓` jump a whole row. The caller owns scrolling, because only it
/// knows which `ScrollViewProxy` to use.
struct GridFocusModifier: ViewModifier {
    /// This card's identity inside `paths`.
    let id: String
    /// Every visible card, in reading order.
    let paths: [String]
    /// Cards per row; 1 for a list.
    let columns: Int
    @FocusState.Binding var focused: String?
    /// Called with the newly focused id so the caller can scroll to it.
    var reveal: ((String) -> Void)?

    func body(content: Content) -> some View {
        content
            .focused($focused, equals: id)
            .onMoveCommand { direction in
                guard let index = paths.firstIndex(of: id) else { return }
                let step: Int
                switch direction {
                case .left: step = -1
                case .right: step = 1
                case .up: step = -max(1, columns)
                case .down: step = max(1, columns)
                default: return
                }
                let target = index + step
                guard paths.indices.contains(target) else { return }
                let next = paths[target]
                focused = next
                reveal?(next)
            }
    }
}

extension View {
    func gridFocus(
        id: String,
        paths: [String],
        columns: Int,
        focused: FocusState<String?>.Binding,
        reveal: ((String) -> Void)? = nil
    ) -> some View {
        modifier(GridFocusModifier(id: id, paths: paths, columns: columns, focused: focused, reveal: reveal))
    }
}

/// Measures the width a grid is laid out at so `columns` can be derived without
/// duplicating SwiftUI's adaptive-item maths in the layout code.
struct GridWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Number of `.adaptive(minimum:maximum:)` columns that fit in `width`.
func adaptiveColumnCount(width: CGFloat, minimum: CGFloat, spacing: CGFloat) -> Int {
    guard width > 0 else { return 1 }
    return max(1, Int((width + spacing) / (minimum + spacing)))
}

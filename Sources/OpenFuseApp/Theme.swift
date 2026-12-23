import AppKit
import OpenFuseCore
import SwiftUI

/// 用户可选的外观。默认跟随系统；选择写入 UserDefaults，重启后保留。
enum AppTheme: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    static let storageKey = "openfuse.appearance"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "明亮"
        case .dark: return "深色"
        case .system: return "跟随系统"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    var appearance: NSAppearance? {
        // A named appearance does not carry the system's high-contrast variant,
        // so an explicitly chosen light/dark theme would silently opt AppKit
        // (menus, sliders, text fields, NSOpenPanel) out of Increase Contrast.
        let highContrast = Theme.increaseContrast
        switch self {
        case .light:
            return NSAppearance(named: highContrast ? .accessibilityHighContrastAqua : .aqua)
        case .dark:
            return NSAppearance(named: highContrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
        case .system:
            return nil
        }
    }

    /// 已保存的外观；没有记录时跟随系统。
    ///
    /// 0.4.0 deliberately defaulted to light. macOS convention — and the
    /// `dark-mode` guidance — is to respect the system preference unless the
    /// user explicitly overrides it; a dark-mode user got a light app on first
    /// launch, and the light palette is the one that needed the contrast fixes.
    /// An absent key already means "never chose", so no migration is needed.
    static var stored: AppTheme {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let theme = AppTheme(rawValue: raw)
        else { return .system }
        return theme
    }

    static func persist(_ theme: AppTheme) {
        UserDefaults.standard.set(theme.rawValue, forKey: storageKey)
        theme.apply()
    }

    /// AppKit 层的外观。SwiftUI 侧由 `.preferredColorScheme` 同步。
    func apply() {
        NSApplication.shared.appearance = appearance
    }
}

/// 主题色板。每个色值都带明亮/深色两份，随当前外观解析，
/// 因此现有 `Theme.xxx` 静态引用无需感知外观即可正确换肤。
enum Theme {
    static let background = palette(
        ThemePalette.background,
        contrastLight: 0xFFFFFF,
        contrastDark: 0x000000
    )
    static let backgroundAlt = palette(ThemePalette.backgroundAlt)
    static let panel = palette(
        ThemePalette.panel,
        contrastLight: 0xFFFFFF,
        contrastDark: 0x000000
    )
    static let elevated = palette(ThemePalette.elevated)
    /// 主色。它同时被当作**填充**（播放键、进度条）和**文字/图标色**使用，
    /// 所以每一个取值都必须在两种用法下达标：
    /// 明亮 `#0A5FB8` 压在 accent@14% 的 tint 上 4.73、elevated 上 5.34、
    /// backgroundAlt 上 5.39、白底 6.28；反白文字压在它上面 5.81。
    static let accent = palette(ThemePalette.accent, contrastLight: 0x08477F)
    /// Fill of prominent system buttons. AppKit always draws their label white,
    /// so this needs a darker value than `accent` in the dark theme.
    static let accentFill = palette(ThemePalette.accentFill, contrastLight: 0x08477F, contrastDark: 0x08477F)
    /// 错误 / 警告。系统 `.red`（3.55）与 `.orange`（2.20）在明亮主题下是
    /// 全应用最弱的文字，而它们恰好是唯一提示「出错了」的字符串。
    static let danger = palette(ThemePalette.danger, contrastLight: 0x8C1D17)
    static let warning = palette(ThemePalette.warning, contrastLight: 0x6B4000)
    /// 剧集/评分的暖色点缀。明亮下 `#8A5100` 在背景上 5.96、panel 上 6.45。
    static let warm = palette(ThemePalette.warm)
    static let text = palette(
        ThemePalette.text,
        contrastLight: 0x000000,
        contrastDark: 0xFFFFFF
    )
    static let secondary = palette(
        ThemePalette.secondary,
        contrastLight: 0x2B323B,
        contrastDark: 0xD5DEEA
    )
    static let stroke = Color(nsColor: NSColor(name: nil) { appearance in
        if increaseContrast {
            return isDark(appearance)
                ? NSColor.white.withAlphaComponent(0.30)
                : NSColor.black.withAlphaComponent(0.28)
        }
        return isDark(appearance)
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.black.withAlphaComponent(0.10)
    })

    /// 交互控件的边界（搜索框、可选中的分区）。`stroke` 是分组的装饰线，
    /// 1.2:1 就够用；但输入框的范围必须能被看见，所以另开一档。
    static let controlBorder = Color(nsColor: NSColor(name: nil) { appearance in
        let alpha: CGFloat = increaseContrast ? 0.45 : 0.28
        return isDark(appearance)
            ? NSColor.white.withAlphaComponent(alpha)
            : NSColor.black.withAlphaComponent(alpha)
    })

    /// 「显示 → 提高对比度」。
    static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// 「显示 → 减弱动态效果」。
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 「显示 → 降低透明度」。
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// Semantic type scale.
    ///
    /// Every label in the app used a hard-coded `.font(.system(size:))` — 45x
    /// size 12, 38x size 11, 30x size 10.5 — and the smallest tier sat at 9.5pt,
    /// below the macOS 11pt reading baseline with no way to enlarge it. New and
    /// touched code should use these roles; `caption` is the floor.
    enum Font {
        /// Page titles ("媒体库", "从这里开始").
        static let pageTitle = SwiftUI.Font.system(size: 22, weight: .semibold)
        /// Section headings inside a page.
        static let sectionTitle = SwiftUI.Font.system(size: 14, weight: .semibold)
        /// Card and row titles.
        static let itemTitle = SwiftUI.Font.system(size: 13, weight: .semibold)
        /// Default body copy.
        static let body = SwiftUI.Font.system(size: 12.5)
        /// Secondary copy and controls. Nothing goes below this.
        static let caption = SwiftUI.Font.system(size: 11)
        static let captionMedium = SwiftUI.Font.system(size: 11, weight: .medium)
        static let captionSemibold = SwiftUI.Font.system(size: 11, weight: .semibold)
        /// Technical lines (paths, timecodes, byte counts).
        static let monoCaption = SwiftUI.Font.system(size: 11, design: .monospaced)
        static let monoCaptionMedium = SwiftUI.Font.system(size: 11, weight: .medium, design: .monospaced)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func palette(
        _ pair: ThemePalette.Pair,
        contrastLight: UInt32? = nil,
        contrastDark: UInt32? = nil
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDarkAppearance = isDark(appearance)
            let wantsContrast = increaseContrast
            let hex: UInt32
            if wantsContrast, let override = isDarkAppearance ? contrastDark : contrastLight {
                hex = override
            } else {
                hex = isDarkAppearance ? pair.dark : pair.light
            }
            return NSColor(openFuseHex: hex)
        })
    }
}

/// Hover treatment shared by every poster and file card. List rows only
/// change their background; cards grow slightly and pick up a shadow.
/// `OPENFUSE_HOVER_CARD` forces one card into the hovered state for screenshots.
struct CardHoverStyle: ViewModifier {
    var name: String
    var row: Bool
    @State private var hovering = false

    private var forced: Bool {
        guard let wanted = ProcessInfo.processInfo.environment["OPENFUSE_HOVER_CARD"],
              !wanted.isEmpty else { return false }
        return wanted == name
    }

    private var active: Bool { hovering || forced }

    private var reduceMotion: Bool { Theme.reduceMotion }

    func body(content: Content) -> some View {
        let lifted = !row && active && !reduceMotion
        content
            .background {
                if active && (row || reduceMotion) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .environment(\.cardIsHovered, active)
            .scaleEffect(lifted ? 1.03 : 1)
            .shadow(color: .black.opacity(lifted ? 0.24 : 0), radius: 14, y: 8)
            // The lifted card must cover its neighbour, not slide under it.
            .zIndex(lifted ? 1 : 0)
            .onHover { hovering = $0 }
            .onAppear {
                if forced { hovering = true }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8), value: hovering)
    }
}

private struct CardHoverKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the pointer is on the enclosing `cardHover` card.
    var cardIsHovered: Bool {
        get { self[CardHoverKey.self] }
        set { self[CardHoverKey.self] = newValue }
    }
}

extension View {
    func cardHover(name: String = "", row: Bool = false) -> some View {
        modifier(CardHoverStyle(name: name, row: row))
    }
}

private extension NSColor {
    convenience init(openFuseHex hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

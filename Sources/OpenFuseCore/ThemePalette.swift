import Foundation

/// The theme palette as raw sRGB values, kept free of AppKit so the contrast
/// budget can be unit-tested.
///
/// `Theme` reads these, so the numbers asserted by `ThemeContrastTests` are the
/// numbers the app actually draws — a palette edit that drops a pair below the
/// WCAG threshold fails `swift test` instead of shipping.
public enum ThemePalette {
    public struct Pair: Sendable {
        public let light: UInt32
        public let dark: UInt32
        public init(light: UInt32, dark: UInt32) {
            self.light = light
            self.dark = dark
        }
    }

    public static let background = Pair(light: 0xFFFFFF, dark: 0x161618)
    public static let backgroundAlt = Pair(light: 0xF5F5F7, dark: 0x1C1C1F)
    public static let panel = Pair(light: 0xF5F5F7, dark: 0x222225)
    public static let elevated = Pair(light: 0xEBEBEF, dark: 0x2C2C30)
    /// Also used as a fill, so it has to work as text *and* as a background.
    public static let accent = Pair(light: 0x0A5FB8, dark: 0x5CC7FA)
    /// Prominent button fill; the system draws a white label on it.
    public static let accentFill = Pair(light: 0x0A5FB8, dark: 0x0A6CD6)
    public static let danger = Pair(light: 0xB3261E, dark: 0xFF8A80)
    public static let warning = Pair(light: 0x8A5300, dark: 0xFFB74D)
    public static let warm = Pair(light: 0x8A5100, dark: 0xFAB840)
    public static let text = Pair(light: 0x1D1D1F, dark: 0xF5F5F7)
    public static let secondary = Pair(light: 0x5F6066, dark: 0xA6A6AE)

    // MARK: - WCAG 2.x maths

    /// sRGB channel → linear light.
    public static func linear(_ channel: Double) -> Double {
        let c = channel / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func luminance(_ hex: UInt32) -> Double {
        let r = Double((hex >> 16) & 0xFF)
        let g = Double((hex >> 8) & 0xFF)
        let b = Double(hex & 0xFF)
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG relative contrast between two opaque colours.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a)
        let lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `foreground` at `alpha` composited over `background`, as an opaque hex.
    /// Needed because several sites tint the accent over the page background
    /// instead of painting a solid colour.
    public static func composite(_ foreground: UInt32, alpha: Double, over background: UInt32) -> UInt32 {
        func mix(_ shift: UInt32) -> UInt32 {
            let f = Double((foreground >> shift) & 0xFF)
            let b = Double((background >> shift) & 0xFF)
            return UInt32((alpha * f + (1 - alpha) * b).rounded())
        }
        return (mix(16) << 16) | (mix(8) << 8) | mix(0)
    }

    /// Body-text threshold.
    public static let bodyText: Double = 4.5
    /// Large text and non-text UI (borders, icons, focus rings).
    public static let largeText: Double = 3.0
}

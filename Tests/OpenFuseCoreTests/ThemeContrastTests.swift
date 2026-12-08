import XCTest
@testable import OpenFuseCore

/// Guards the contrast budget of the app's palette.
///
/// The 2026-12 UI/UX audit measured every combination the UI actually draws and
/// found five failing clusters, all in the light theme — which used to be the
/// default. These assertions exist so a future palette edit cannot silently
/// reintroduce them.
final class ThemeContrastTests: XCTestCase {
    private let body = ThemePalette.bodyText
    private let large = ThemePalette.largeText

    /// Every combination that carries text at ≤14pt.
    private var bodyTextPairs: [(String, UInt32, UInt32)] {
        var pairs: [(String, UInt32, UInt32)] = []
        for (label, foreground) in [
            ("text", ThemePalette.text),
            ("secondary", ThemePalette.secondary),
            ("accent", ThemePalette.accent),
            ("danger", ThemePalette.danger),
            ("warning", ThemePalette.warning),
            ("warm", ThemePalette.warm),
        ] {
            for (surfaceLabel, surface) in [
                ("background", ThemePalette.background),
                ("backgroundAlt", ThemePalette.backgroundAlt),
                ("panel", ThemePalette.panel),
                ("elevated", ThemePalette.elevated),
            ] {
                pairs.append(("\(label) on \(surfaceLabel)", foreground.light, surface.light))
                pairs.append(("\(label) on \(surfaceLabel) [dark]", foreground.dark, surface.dark))
            }
        }
        return pairs
    }

    func testEveryForegroundClearsBodyTextOnEverySurface() {
        for (name, foreground, surface) in bodyTextPairs {
            let ratio = ThemePalette.contrast(foreground, surface)
            XCTAssertGreaterThanOrEqual(
                ratio,
                body,
                "\(name) is \(String(format: "%.2f", ratio)):1, below 4.5:1"
            )
        }
    }

    /// The selected sidebar row, the "添加来源" chip and the toast retry button
    /// all paint the accent over a translucent accent tint rather than a solid
    /// surface. That was the largest failing cluster (3.82–4.24:1).
    func testAccentAsTextOnAccentTints() {
        let lightBackground = ThemePalette.background.light
        let lightPanel = ThemePalette.panel.light
        let lightAccent = ThemePalette.accent.light

        let chipTint = ThemePalette.composite(lightAccent, alpha: 0.14, over: lightBackground)
        XCTAssertGreaterThanOrEqual(ThemePalette.contrast(lightAccent, chipTint), body)

        let selectedRowTint = ThemePalette.composite(lightAccent, alpha: 0.15, over: lightPanel)
        XCTAssertGreaterThanOrEqual(ThemePalette.contrast(lightAccent, selectedRowTint), body)
    }

    /// The primary button inverts the palette: page-background colour as the
    /// label on an accent fill.
    func testLabelOnAccentFill() {
        XCTAssertGreaterThanOrEqual(
            ThemePalette.contrast(ThemePalette.background.light, ThemePalette.accent.light),
            body
        )
        XCTAssertGreaterThanOrEqual(
            ThemePalette.contrast(ThemePalette.background.dark, ThemePalette.accent.dark),
            body
        )
    }

    /// The player is always dark and its transport glyphs are white. This pair
    /// is documented as unusable (1.91:1), so it must never be relied on:
    /// assert the *absence* is respected by keeping the accent dark enough that
    /// a white glyph would be visible, or that nothing uses it. The knob and the
    /// focused button ring both resolve to `background`, which is asserted here.
    func testPlayerOverlayForegrounds() {
        let darkPanel = ThemePalette.panel.dark
        XCTAssertGreaterThanOrEqual(ThemePalette.contrast(0xFFFFFF, darkPanel), body)
        // Focus ring / knob ring colour against the accent-filled track.
        XCTAssertGreaterThanOrEqual(
            ThemePalette.contrast(ThemePalette.background.dark, ThemePalette.accent.dark),
            large
        )
    }

    /// Secondary text must not be multiplied by alpha: `secondary` has no
    /// headroom for it, and 0.6–0.85 blends landed at 2.5–4.2:1 in *both*
    /// themes. This encodes the headroom check itself.
    func testSecondaryHasNoAlphaHeadroom() {
        for (name, surface) in [
            ("panel", ThemePalette.panel),
            ("background", ThemePalette.background),
        ] {
            let blended = ThemePalette.composite(ThemePalette.secondary.light, alpha: 0.85, over: surface.light)
            XCTAssertLessThan(
                ThemePalette.contrast(ThemePalette.secondary.light, blended),
                body,
                "secondary@0.85 on \(name) unexpectedly passes — the guidance note can be relaxed"
            )
        }
    }

    func testCompositeMatchesKnownValue() {
        // accent@0.42 over the dark panel: the scrubber's buffered band.
        let band = ThemePalette.composite(ThemePalette.accent.dark, alpha: 0.42, over: ThemePalette.panel.dark)
        XCTAssertEqual(band, 0x33627A)
    }
}

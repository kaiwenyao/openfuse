import Foundation

/// Modifier keys the player keyboard monitor cares about. Kept as a plain
/// option set so the mapping from a key event to an action can be unit tested
/// without AppKit.
public struct PlayerKeyModifiers: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = PlayerKeyModifiers(rawValue: 1 << 0)
    public static let option = PlayerKeyModifiers(rawValue: 1 << 1)
    public static let control = PlayerKeyModifiers(rawValue: 1 << 2)
    public static let command = PlayerKeyModifiers(rawValue: 1 << 3)
}

/// What a player key should do. The view only switches on the result.
public enum PlayerKeyAction: Equatable, Sendable {
    case skipBack
    case skipForward
    case nextEpisode
    case previousEpisode
    case togglePlayPause
    case volumeUp
    case volumeDown
    /// Seconds to add to the subtitle offset; negative shows subtitles earlier.
    case shiftSubtitles(Double)
    case none

    /// macOS virtual key codes used by the player monitor.
    public static let leftArrow = 123
    public static let rightArrow = 124
    public static let downArrow = 125
    public static let upArrow = 126
    public static let space = 49
    public static let z = 6
    public static let x = 7

    /// Bare arrows seek or change volume. Shift upgrades ←/→ to episode
    /// changes, and does nothing when there is no adjacent episode — it must
    /// not fall through to a 10 second seek. Any other modifier (⇧↑, ⌥, ⌃, ⌘)
    /// is left for the system.
    public static func resolve(
        keyCode: Int,
        modifiers: PlayerKeyModifiers,
        canNext: Bool,
        canPrevious: Bool
    ) -> PlayerKeyAction {
        let system = modifiers.intersection([.option, .control, .command])
        switch keyCode {
        case space:
            return system.isEmpty ? .togglePlayPause : .none
        case upArrow, downArrow:
            guard modifiers.isEmpty else { return .none }
            return keyCode == upArrow ? .volumeUp : .volumeDown
        case z, x:
            // mpv's convention: Z earlier, X later. Shift takes a 1 s step.
            guard system.isEmpty else { return .none }
            let step = modifiers.contains(.shift) ? 1 : 0.1
            return .shiftSubtitles(keyCode == z ? -step : step)
        case leftArrow, rightArrow:
            guard system.isEmpty else { return .none }
            let forward = keyCode == rightArrow
            if modifiers.contains(.shift) {
                if forward { return canNext ? .nextEpisode : .none }
                return canPrevious ? .previousEpisode : .none
            }
            return forward ? .skipForward : .skipBack
        default:
            return .none
        }
    }
}

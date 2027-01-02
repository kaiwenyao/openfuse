import Foundation

public enum PlaybackCachePreference: String, CaseIterable, Identifiable, Sendable {
    case automatic = "auto"
    case twoMinutes = "120"
    case fiveMinutes = "300"
    case tenMinutes = "600"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .automatic: return "自动"
        case .twoMinutes: return "2 分钟"
        case .fiveMinutes: return "5 分钟"
        case .tenMinutes: return "10 分钟"
        }
    }
}

public struct PlaybackCacheConfiguration: Equatable, Sendable {
    public let seconds: Int
    public let maxBytes: Int64
    public let backBytes: Int64

    public var demuxerMaxBytesOption: String { "\(maxBytes / 1_048_576)MiB" }
    public var demuxerMaxBackBytesOption: String { "\(backBytes / 1_048_576)MiB" }

    public static func current(isMobile: Bool) -> PlaybackCacheConfiguration {
        resolve(
            preference: UserDefaults.standard.string(forKey: PlaybackCachePreference.defaultsKey),
            physicalMemory: ProcessInfo.processInfo.physicalMemory,
            isMobile: isMobile
        )
    }

    public static func resolve(
        preference: String?,
        physicalMemory: UInt64,
        isMobile: Bool
    ) -> PlaybackCacheConfiguration {
        let gib: UInt64 = 1_073_741_824
        let choice = PlaybackCachePreference(rawValue: preference ?? "") ?? .automatic
        let seconds: Int
        switch choice {
        case .twoMinutes: seconds = 120
        case .fiveMinutes: seconds = 300
        case .tenMinutes: seconds = 600
        case .automatic:
            seconds = physicalMemory < 4 * gib ? 120 : (physicalMemory < 8 * gib ? 180 : 300)
        }

        let maxMiB: Int64
        switch seconds {
        case ...120: maxMiB = isMobile ? 256 : 512
        case ...180: maxMiB = isMobile ? 384 : 768
        case ...300: maxMiB = isMobile ? 512 : 1_024
        default: maxMiB = isMobile ? 512 : 1_536
        }
        let maxBytes = maxMiB * 1_048_576
        return PlaybackCacheConfiguration(
            seconds: seconds,
            maxBytes: maxBytes,
            backBytes: min(maxBytes / 4, 256 * 1_048_576)
        )
    }

    public static func durationText(_ seconds: Int) -> String {
        seconds.isMultiple(of: 60) ? "\(seconds / 60) 分钟" : "\(seconds) 秒"
    }
}

public extension PlaybackCachePreference {
    static let defaultsKey = "openfuse.playbackCachePreference"
}

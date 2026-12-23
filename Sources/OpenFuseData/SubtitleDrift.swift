import Foundation

/// Fixes subtitles that start in sync and drift further away the longer the
/// video plays: the file was timed for another frame rate. A constant offset
/// cannot repair that, so every timestamp is multiplied instead
/// (mpv `sub-speed`, which only affects text subtitles).
public enum SubtitleDriftCorrection: String, CaseIterable, Codable, Sendable {
    case none
    /// Timed for 25 fps, video runs at 23.976: subtitles get earlier and earlier.
    case from25To23976
    /// Timed for 23.976 fps, video runs at 25: subtitles get later and later.
    case from23976To25
    /// 24 against 23.976 fps, about 3.6 seconds per hour.
    case from24To23976
    case from23976To24

    /// Factor applied to subtitle timestamps.
    public var factor: Double {
        let ntscFilm = 24000.0 / 1001.0
        switch self {
        case .none: return 1
        case .from25To23976: return 25 / ntscFilm
        case .from23976To25: return ntscFilm / 25
        case .from24To23976: return 24 / ntscFilm
        case .from23976To24: return ntscFilm / 24
        }
    }

    public var title: String {
        switch self {
        case .none: return "不校正"
        case .from25To23976: return "越播越早，每分钟约差 2.5 秒（25 → 23.976 帧）"
        case .from23976To25: return "越播越晚，每分钟约差 2.5 秒（23.976 → 25 帧）"
        case .from24To23976: return "越播越早，每小时约差 3.6 秒（24 → 23.976 帧）"
        case .from23976To24: return "越播越晚，每小时约差 3.6 秒（23.976 → 24 帧）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .none: return "不校正"
        case .from25To23976: return "25 → 23.976 帧"
        case .from23976To25: return "23.976 → 25 帧"
        case .from24To23976: return "24 → 23.976 帧"
        case .from23976To24: return "23.976 → 24 帧"
        }
    }
}

public extension SubtitleTrack {
    /// Lines arrive together with the video packets, so mpv only knows the
    /// ones around the playhead. External text files are read in full.
    var isReadWithVideo: Bool {
        source == .embedded || [.pgs, .sup, .vobsub].contains(format)
    }

    /// `sub-speed` skips image subtitles, and mpv does not account for it when
    /// seeking, which loses lines of embedded tracks.
    var supportsDriftCorrection: Bool { !isReadWithVideo }
}

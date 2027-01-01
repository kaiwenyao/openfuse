import Foundation

/// What mpv knew when it ran out of data, read at the moment `eof-reached`
/// turned true.
public struct PlaybackEndSnapshot: Equatable, Sendable {
    /// Playhead reported by mpv, not a seek target that was never reached.
    public var position: Double
    /// 0 when unknown.
    public var duration: Double
    /// File offset of the last packet the demuxer read (`stream-pos`).
    public var bytePosition: Int64?
    /// Size the server announced (`file-size`).
    public var byteSize: Int64?

    /// `fileFormat` is mpv's `file-format`. Playlist formats report offsets
    /// inside a segment next to the size of the playlist, which say nothing
    /// about each other.
    public init(
        position: Double,
        duration: Double,
        bytePosition: Int64? = nil,
        byteSize: Int64? = nil,
        fileFormat: String? = nil
    ) {
        self.position = position
        self.duration = duration
        let formats = (fileFormat ?? "").lowercased().split(separator: ",")
        guard !formats.contains("hls"), !formats.contains("dash"),
              let bytePosition, let byteSize, byteSize > 0, (0...byteSize).contains(bytePosition) else { return }
        self.bytePosition = bytePosition
        self.byteSize = byteSize
    }
}

/// mpv reports a dropped connection exactly like the end of the file. This
/// tells the two apart, so an episode is only finished when it really ended.
public enum PlaybackEndPolicy {
    public enum Verdict: Equatable, Sendable {
        case finished
        /// The stream ended early; offer a retry at the same position.
        case interrupted
    }

    public static func verdict(isRemote: Bool, end: PlaybackEndSnapshot) -> Verdict {
        guard isRemote else { return .finished }
        if end.duration > 0, end.position >= end.duration - endTolerance(duration: end.duration) {
            return .finished
        }
        if let position = end.bytePosition, let size = end.byteSize {
            // The whole file was read: the reported duration is wrong or unknown.
            return size - position <= trailerAllowance(size: size) ? .finished : .interrupted
        }
        // Without a duration or a size nothing suggests that data is missing.
        return end.duration > 0 ? .interrupted : .finished
    }

    /// Containers round durations, and the last frame starts before the end.
    static func endTolerance(duration: Double) -> Double {
        min(max(duration * 0.01, 2), 15)
    }

    /// The last packet itself and an index stored after it are not counted in
    /// the offset. A two-hour file keeps a few megabytes of index there.
    static func trailerAllowance(size: Int64) -> Int64 {
        max(256 * 1024, size / 200)
    }
}

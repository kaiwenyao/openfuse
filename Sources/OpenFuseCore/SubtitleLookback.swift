import Foundation

/// How far back mpv has read the packets of an embedded subtitle track.
///
/// Embedded subtitles are interleaved with the video, so mpv only knows the
/// lines it has demuxed since the last seek (or since the track was switched
/// on). Postponing subtitles by `d` seconds needs the lines `d` seconds behind
/// the picture; when those were never read, `sub-delay` is accepted and nothing
/// shows until playback has caught up. An exact seek makes mpv read them,
/// because it subtracts `sub-delay` from the demuxer position.
///
/// Image tracks (PGS, VobSub) are stricter: mpv drops each picture once it has
/// passed, so any later start needs a new read even after normal playback.
///
/// External text subtitles are read completely and never need this.
struct SubtitleLookback: Equatable {
    private(set) var delay: Double = 0
    /// Earliest media time whose subtitle packets have been read.
    private(set) var coveredFrom: Double = 0
    /// Smallest delay since the last read: image lines further back are gone.
    private var lowestDelay: Double = 0

    mutating func didLoadFile() {
        coveredFrom = 0
        lowestDelay = delay
    }

    mutating func didSeek(to position: Double) {
        coveredFrom = max(0, position - max(0, delay))
        lowestDelay = delay
    }

    /// A freshly enabled track has no packets yet, not even the current line.
    mutating func didSwitchTrack() { coveredFrom = .infinity }

    mutating func didSetDelay(_ seconds: Double) {
        delay = seconds
        lowestDelay = min(lowestDelay, seconds)
    }

    func needsResync(at position: Double, isImage: Bool = false) -> Bool {
        if isImage, delay > lowestDelay + 0.0005 { return true }
        return max(0, position - delay) < coveredFrom - 0.001
    }
}

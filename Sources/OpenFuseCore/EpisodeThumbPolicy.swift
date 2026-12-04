import Foundation

/// Jellyfin's rules for an episode's primary picture, as pure functions so
/// the matching and the cache identity can be unit tested without a server.
///
/// Jellyfin's `EpisodeLocalImageProvider` treats a picture in the episode's
/// own folder as that episode's Primary image when its name without the
/// extension equals the video's name without the extension (`S01E01.jpg`) or
/// that name plus `-thumb` (`S01E01-thumb.jpg`). When no picture exists, the
/// server's "Screen Grabber" (`VideoImageProvider`) takes a frame 10% into
/// the video, or 10 seconds in when the length is unknown.
public enum EpisodeThumbPolicy {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]
    public static let thumbSuffix = "-thumb"

    /// mpv `start` values tried in order: a percentage needs a length the
    /// demuxer knows, the plain offset works for anything.
    public static let startAttempts: [String] = ["10%", "10"]

    /// Picture that sits next to `video` in the same folder listing and names
    /// it, the `-thumb` form first when both exist. Nothing is downloaded
    /// here: the caller already holds the directory listing.
    public static func sidecar(for video: RemoteEntry, among entries: [RemoteEntry]) -> RemoteEntry? {
        guard !video.isDirectory else { return nil }
        let base = video.fileBaseName.lowercased()
        let thumb = base + thumbSuffix
        var sameName: RemoteEntry?
        for entry in entries where !entry.isDirectory && entry.path != video.path {
            guard imageExtensions.contains(entry.fileExtension) else { continue }
            let candidate = entry.fileBaseName.lowercased()
            if candidate == thumb {
                return entry
            }
            if candidate == base, sameName == nil {
                sameName = entry
            }
        }
        return sameName
    }

    /// Disk file name for a frame taken from one remote file. The size is part
    /// of the identity so a replaced episode is captured again.
    public static func cacheKey(sourceID: String, path: String, size: Int64) -> String {
        let identity = "\(sourceID)|\(path)|\(size)"
        return String(format: "%016llx", stableHash(identity))
    }

    public static func fileName(forKey key: String) -> String {
        key + ".jpg"
    }

    /// FNV-1a, the same stable hash the scrubber preview cache uses, so
    /// cache names never depend on Swift's randomized `hashValue`.
    public static func stableHash(_ value: String) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for byte in value.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return hash
    }
}

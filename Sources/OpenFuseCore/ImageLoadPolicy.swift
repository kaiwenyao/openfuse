import CryptoKit
import Foundation

/// Pure decisions behind the shared image loader. Keeping them free of AppKit
/// and networking makes the cache identity, decode size and retry rules
/// testable without a running app.
public enum ImageLoadPolicy {
    /// Query items that only authenticate a request. Jellyfin and Plex rotate
    /// these tokens while the picture behind them stays the same, so they must
    /// not take part in the cache identity.
    public static let volatileQueryItems: Set<String> = [
        "api_key", "apikey", "x-plex-token", "x-emby-token", "token",
    ]

    /// Decode buckets. One of a handful of sizes per picture means a poster
    /// shown at 170 pt and again at 150 pt shares the same decoded bitmap.
    public static let pixelSizeBuckets: [Int] = [128, 256, 512, 1024, 2048, 4096]

    /// Smallest bucket that still covers `pointSize * scale`. Never below the
    /// first bucket, never above the largest.
    public static func maxPixelSize(pointSize: CGFloat, scale: CGFloat = 2) -> Int {
        let wanted = Int((Double(pointSize) * Double(max(scale, 1))).rounded(.up))
        guard wanted > 0 else { return pixelSizeBuckets[0] }
        return pixelSizeBuckets.first { $0 >= wanted } ?? pixelSizeBuckets[pixelSizeBuckets.count - 1]
    }

    /// Stable identity of a remote picture: the URL without its authenticating
    /// query items, hashed so it can be a file name.
    public static func cacheKey(for url: URL) -> String {
        digest(identity(of: url))
    }

    /// The URL text that identifies the picture, before hashing.
    public static func identity(of url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        if let items = components.queryItems {
            let kept = items.filter { !volatileQueryItems.contains($0.name.lowercased()) }
                .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        // `URLComponents` drops a trailing "?" once the last item goes away,
        // but an empty query and no query must hash the same.
        return (components.url ?? url).absoluteString
    }

    /// Whether a failed request is worth one more attempt. Transport errors
    /// (nil status), throttling and server-side failures often clear up within
    /// a second; a missing file or bad token will not.
    public static func shouldRetry(status: Int?) -> Bool {
        guard let status else { return true }
        return status == 408 || status == 425 || status == 429 || (500...599).contains(status)
    }

    public struct CachedFile: Equatable, Sendable {
        public let url: URL
        public let size: Int64
        public let modifiedAt: Date

        public init(url: URL, size: Int64, modifiedAt: Date) {
            self.url = url
            self.size = size
            self.modifiedAt = modifiedAt
        }

        public static func == (lhs: CachedFile, rhs: CachedFile) -> Bool {
            lhs.url == rhs.url && lhs.size == rhs.size && lhs.modifiedAt == rhs.modifiedAt
        }
    }

    /// Files to delete so the cache fits `maxFiles` and `maxBytes`. Newest
    /// files are kept first; ties on the modification date break on the path so
    /// the result is deterministic.
    public static func evictions(files: [CachedFile], maxFiles: Int, maxBytes: Int64) -> [CachedFile] {
        let ordered = files.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.url.path < $1.url.path
        }
        var kept = 0
        var total: Int64 = 0
        var evicted: [CachedFile] = []
        for (index, file) in ordered.enumerated() {
            // The newest file is always kept, so a single picture larger than
            // the whole budget is not deleted right after being written.
            let overCount = index >= maxFiles
            let overBytes = kept > 0 && total + file.size > maxBytes
            if overCount || overBytes {
                evicted.append(file)
            } else {
                kept += 1
                total += file.size
            }
        }
        return evicted
    }

    private static func digest(_ value: String) -> String {
        let hash = SHA256.hash(data: Data(value.utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

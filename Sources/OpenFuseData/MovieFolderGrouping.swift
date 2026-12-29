import Foundation

/// Tells one film with several files (versions) apart from a folder holding
/// several different films. Metadata resolution stores a `movieWorks` entry
/// per video file either way.
public enum MovieFolderGrouping {
    public static func isSingleMovie(_ metadata: DirectoryMetadata, videos: [RemoteEntry]) -> Bool {
        metadata.work.kind == .movie && !videos.isEmpty
            && distinctMovieCount(metadata, videos: videos) == 1
    }

    public static func distinctMovieCount(_ metadata: DirectoryMetadata, videos: [RemoteEntry]) -> Int {
        guard metadata.work.kind == .movie else { return 0 }
        let works = videos.compactMap { metadata.movieWorks?[$0.path] }
        // A single-video result always carries its entry in movieWorks; fall
        // back to work only when there is no per-file map at all.
        let resolved = works.isEmpty && metadata.movieWorks == nil ? Array(repeating: metadata.work, count: videos.count) : works
        guard resolved.count == videos.count else { return 0 }
        return Set(videos.map(videoKey)).count
    }

    /// Resolution / cut label for a version card, or the filename stem when
    /// the name carries no distinguishing tag.
    public static func versionTitle(for entry: RemoteEntry) -> String {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: (entry.path as NSString).deletingLastPathComponent)
        let parts = [parsed.resolution, parsed.versionLabel].compactMap { $0 }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return (entry.name as NSString).deletingPathExtension
    }

    /// Keyed from the filename, not the resolved display title: one version
    /// may get a localized TMDB title while another falls back offline.
    private static func videoKey(_ entry: RemoteEntry) -> String {
        let parent = (entry.path as NSString).deletingLastPathComponent
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: parent)
        let title = parsed.movieTitle ?? (entry.name as NSString).deletingPathExtension
        return "\(normalizedTitle(title))|\(parsed.year ?? 0)"
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

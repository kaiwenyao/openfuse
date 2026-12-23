import Foundation

/// Downloaded title and introduction of a library work or episode, in one
/// language. Applied when the library is read; the scanned rows keep what the
/// files themselves say.
public struct LibraryItemMetadata: Equatable, Sendable {
    public var title: String
    public var year: Int?
    public var overview: String?
    public var poster: String?

    public init(title: String, year: Int? = nil, overview: String? = nil, poster: String? = nil) {
        self.title = title
        self.year = year
        self.overview = overview
        self.poster = poster
    }
}

public extension LibraryWork {
    func applying(_ metadata: LibraryItemMetadata) -> LibraryWork {
        var work = self
        // For WebDAV the NFO already took part in the lookup and won there. The
        // lookup for SMB does not see it, so an introduction in the row stays.
        if sourceKind == "webdav" || overview?.isEmpty != false {
            if !metadata.title.isEmpty, metadata.title != title {
                work.groupingTitle = groupingTitle ?? title
                work.title = metadata.title
                work.sortTitle = metadata.title
            }
            work.overview = metadata.overview ?? overview
        }
        work.year = year ?? metadata.year
        // A picture the user keeps next to the videos is their choice.
        work.poster = poster ?? metadata.poster.map(PosterRef.remote)
        return work
    }
}

public extension LibraryEpisode {
    func applying(_ metadata: LibraryItemMetadata) -> LibraryEpisode {
        // An introduction in the row comes from the episode's own NFO, and then
        // so does its title.
        guard overview?.isEmpty != false else { return self }
        var episode = self
        if !metadata.title.isEmpty { episode.title = metadata.title }
        episode.overview = metadata.overview
        episode.poster = poster ?? metadata.poster.map(PosterRef.remote)
        return episode
    }
}

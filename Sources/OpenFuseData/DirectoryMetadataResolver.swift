import Foundation

/// The part of a WebDAV client that metadata work needs. Tests use a fake.
public protocol RemoteDirectoryReading: Sendable {
    func listDirectory(_ path: String) async throws -> [RemoteEntry]
    func readFile(_ path: String) async throws -> Data
    func remoteURL(for path: String, isDirectory: Bool) -> URL
}

extension WebDAVClient: RemoteDirectoryReading {
    public func listDirectory(_ path: String) async throws -> [RemoteEntry] { try await list(path: path) }
    public func readFile(_ path: String) async throws -> Data { try await fetch(path: path).0 }
    public nonisolated func remoteURL(for path: String, isDirectory: Bool) -> URL {
        url(for: path, isDirectory: isDirectory)
    }
}

/// Which files next to a video describe it. Decided from the listings, so no
/// request is spent on asking for sidecars that are not there.
public enum DirectorySidecars {
    /// NFO files to try, best first. Episodes are described by the show's
    /// `tvshow.nfo`, in the season folder or one level up; the NFO next to an
    /// episode only names that episode. A film has its own NFO, or `movie.nfo`.
    public static func nfoCandidates(
        videos: [RemoteEntry],
        isEpisodic: Bool,
        entries: [RemoteEntry],
        parentEntries: [RemoteEntry]
    ) -> [RemoteEntry] {
        var names: [String] = []
        if isEpisodic {
            names = ["tvshow.nfo"]
        } else {
            if let video = videos.first { names.append(video.fileBaseName.lowercased() + ".nfo") }
            names.append("movie.nfo")
        }
        return [entries, parentEntries].flatMap { listing in
            names.compactMap { name in
                listing.first { !$0.isDirectory && $0.baseName.lowercased() == name }
            }
        }
    }

    /// Same naming rule as the library scanner: poster / folder / cover, any
    /// name containing "poster", or a picture named like the video. With
    /// several films in one folder, a picture that names another film is not
    /// a poster for all of them.
    public static func poster(
        in entries: [RemoteEntry],
        video: RemoteEntry?,
        sharesFolder: Bool = false
    ) -> RemoteEntry? {
        let images = entries.filter { !$0.isDirectory && LibraryScanner.imageExtensions.contains($0.fileExtension) }
        if sharesFolder, let video {
            let base = video.fileBaseName.lowercased()
            if let own = images.first(where: { $0.fileBaseName.lowercased().hasPrefix(base) }) { return own }
        }
        if let named = images.first(where: {
            ["poster", "folder", "cover"].contains($0.fileBaseName.lowercased())
                || (!sharesFolder && $0.name.lowercased().contains("poster"))
        }) {
            return named
        }
        guard let video else { return nil }
        return images.first { $0.fileBaseName.lowercased() == video.fileBaseName.lowercased() }
    }
}

/// Resolves one directory of a WebDAV source. Opening a folder and the
/// background pass both go through here, so they read and write the same cache
/// entries and apply the same matching rules.
public struct DirectoryMetadataResolver: Sendable {
    public let service: RemoteMetadataService
    public let reader: any RemoteDirectoryReading
    public let sourceID: String

    public init(service: RemoteMetadataService, reader: any RemoteDirectoryReading, sourceID: String) {
        self.service = service
        self.reader = reader
        self.sourceID = sourceID
    }

    /// - Parameters:
    ///   - videos: the videos to resolve; all videos of `entries` by default.
    ///   - parentEntries: listing of the folder above, when it is known.
    ///   - knownNFO: NFO files read earlier, by path.
    public func metadata(
        path: String,
        entries: [RemoteEntry],
        videos requested: [RemoteEntry]? = nil,
        parentEntries: [RemoteEntry]? = nil,
        knownNFO: [String: NFOMetadata] = [:],
        override: LibraryOverride? = nil,
        matchTitle: String? = nil,
        matchYear: Int? = nil,
        refresh: MetadataRefresh = .whenStale
    ) async -> DirectoryMetadata? {
        let allVideos = entries.filter { !$0.isDirectory && $0.isPlayableVideo }
        let videos = requested ?? allVideos
        guard !videos.isEmpty else { return nil }
        // Answered from disk before anything is asked of the server, so a page
        // that was downloaded in advance opens at once.
        if let cached = await service.freshMetadata(
            sourceID: sourceID, directoryPath: path, entries: videos,
            matchTitle: matchTitle, matchYear: matchYear, refresh: refresh
        ) { return cached }

        let isEpisodic = videos.contains {
            let parsed = VideoNaming.parse(fileName: $0.name, parentFolder: path)
            return parsed.season != nil && parsed.episode != nil
        }
        var above = parentEntries ?? []
        let parentPath = (path as NSString).deletingLastPathComponent
        if parentEntries == nil, !parentPath.isEmpty, parentPath != path {
            above = (try? await reader.listDirectory(parentPath)) ?? []
        }

        let groups = isEpisodic ? [videos] : videos.map { [$0] }
        var results: [DirectoryMetadata] = []
        for group in groups {
            var nfo: NFOMetadata?
            var sidecarFailed = false
            for candidate in DirectorySidecars.nfoCandidates(
                videos: group, isEpisodic: isEpisodic, entries: entries, parentEntries: above
            ) {
                if let known = knownNFO[candidate.path] {
                    nfo = known
                } else {
                    do {
                        let data = try await reader.readFile(candidate.path)
                        let directory = (candidate.path as NSString).deletingLastPathComponent
                        nfo = NFOReader.parse(data: data, baseURL: reader.remoteURL(for: directory, isDirectory: true))
                    } catch WebDAVError.notFound {
                        continue
                    } catch {
                        sidecarFailed = true
                    }
                }
                if nfo != nil { break }
            }
            var poster = DirectorySidecars.poster(
                in: entries, video: group.first, sharesFolder: !isEpisodic && allVideos.count > 1
            )
            // A season folder usually keeps the show's picture one level up.
            if poster == nil, isEpisodic { poster = DirectorySidecars.poster(in: above, video: nil) }
            guard let result = await service.metadata(
                sourceID: sourceID,
                directoryPath: path,
                entries: group,
                nfo: nfo,
                override: override,
                matchTitle: matchTitle,
                matchYear: matchYear,
                directoryPosterURL: poster.map { reader.remoteURL(for: $0.path, isDirectory: false).absoluteString },
                refresh: refresh,
                // The user's own NFO is there but could not be read: show what
                // was found, and read it next time.
                persist: !sidecarFailed
            ) else { return nil }
            results.append(result)
        }
        return DirectoryMetadata.combining(results)
    }
}

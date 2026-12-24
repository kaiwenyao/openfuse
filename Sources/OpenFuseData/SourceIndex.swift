import Foundation

/// What the background pass knows about one source. Saved as a file per source
/// so a pass interrupted by quitting continues where it stopped.
public struct SourceIndexSnapshot: Codable, Equatable, Sendable {
    /// A video, NFO or picture. Everything else in a folder is ignored.
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        public var name: String
        public var size: Int64
        public var modifiedAt: Date?

        public init(path: String, name: String, size: Int64, modifiedAt: Date? = nil) {
            self.path = path
            self.name = name
            self.size = size
            self.modifiedAt = modifiedAt
        }
    }

    public struct PendingDirectory: Codable, Equatable, Sendable {
        public var path: String
        public var depth: Int
    }

    public struct StoredNFO: Codable, Equatable, Sendable {
        public var size: Int64
        public var modifiedAt: Date?
        /// nil for a file that is not readable as NFO.
        public var value: NFOMetadata?
    }

    public static let currentVersion = 1

    public var version = SourceIndexSnapshot.currentVersion
    public var directories: [String: [File]] = [:]
    public var pending = [PendingDirectory(path: "", depth: 0)]
    public var failedPaths: [String] = []
    public var nfo: [String: StoredNFO] = [:]
    public var listedAt: Date?

    public init() {}

    public var isListed: Bool { pending.isEmpty && listedAt != nil }

    public var knownNFO: [String: NFOMetadata] { nfo.compactMapValues(\.value) }

    /// Start over with the listing, keeping what does not have to be read again.
    public mutating func restartListing() {
        directories = [:]
        pending = [PendingDirectory(path: "", depth: 0)]
        failedPaths = []
        listedAt = nil
    }
}

/// The few facts that decide whether a source is due. Apart from the listing,
/// which is megabytes for a large source and only read when there is work.
public struct SourceIndexState: Codable, Equatable, Sendable {
    /// When the last pass got through every work, per metadata language.
    public var completedAt: [String: Date] = [:]
    /// Files a full scan found not to be video; see `ScannedLibrary`.
    public var rejectedPaths: Set<String> = []

    public init() {}

    /// Automatic passes run once a day per language, or when one is unfinished.
    public func needsPass(language: String, now: Date = Date(), interval: TimeInterval = 24 * 60 * 60) -> Bool {
        guard let done = completedAt[language] else { return true }
        return now.timeIntervalSince(done) >= interval
    }
}

public final class SourceIndexStore: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ sourceID: String) -> URL {
        directory.appendingPathComponent(LibraryID.hash(sourceID) + ".json")
    }

    private func stateFile(_ sourceID: String) -> URL {
        directory.appendingPathComponent(LibraryID.hash(sourceID) + ".state.json")
    }

    public func state(sourceID: String) -> SourceIndexState {
        (try? Data(contentsOf: stateFile(sourceID)))
            .flatMap { try? JSONDecoder.openFuse.decode(SourceIndexState.self, from: $0) } ?? SourceIndexState()
    }

    public func update(sourceID: String, _ change: (inout SourceIndexState) -> Void) {
        var state = state(sourceID: sourceID)
        change(&state)
        guard let data = try? JSONEncoder.openFuse.encode(state) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: stateFile(sourceID), options: .atomic)
    }

    public func load(sourceID: String) -> SourceIndexSnapshot? {
        guard let data = try? Data(contentsOf: file(sourceID)),
              let snapshot = try? JSONDecoder.openFuse.decode(SourceIndexSnapshot.self, from: data),
              snapshot.version == SourceIndexSnapshot.currentVersion else { return nil }
        return snapshot
    }

    public func save(_ snapshot: SourceIndexSnapshot, sourceID: String) {
        guard let data = try? JSONEncoder.openFuse.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(sourceID), options: .atomic)
    }

    public func remove(sourceID: String) {
        try? FileManager.default.removeItem(at: file(sourceID))
        try? FileManager.default.removeItem(at: stateFile(sourceID))
    }
}

public enum SourceIndexError: Error, Equatable {
    case unauthorized
    /// Several folders in a row could not be read. What was listed is kept.
    case unavailable
}

/// Lists a WebDAV source without opening a single video. The manual scan reads
/// the head and tail of every file and up to 2 MB to find its resolution, which
/// is far too much to do unasked on a large or metered source.
public enum SourceIndexer {
    public static let maxDepth = 8
    public static let maxVideos = 10_000
    static let checkpointInterval = 25
    /// Folders NAS systems and trash cans add; their contents are not media.
    private static let ignoredNames: Set<String> = ["@eadir", "#recycle", "$recycle.bin", "@recycle", "lost+found"]

    /// - Parameters:
    ///   - pause: waits while a video plays.
    ///   - checkpoint: called every few folders and at the end.
    public static func list(
        _ initial: SourceIndexSnapshot,
        reader: any RemoteDirectoryReading,
        spacing: TimeInterval = 0.1,
        retryDelays: [TimeInterval] = [1, 4],
        pause: @Sendable () async -> Void = {},
        checkpoint: @Sendable (SourceIndexSnapshot) async -> Void = { _ in }
    ) async throws -> SourceIndexSnapshot {
        var snapshot = initial
        var videos = snapshot.directories.values.joined().filter(\.isVideo).count
        var sinceCheckpoint = 0
        var failuresInARow: [SourceIndexSnapshot.PendingDirectory] = []

        while let next = snapshot.pending.first {
            await pause()
            try Task.checkCancellation()
            if snapshot.directories[next.path] != nil {
                snapshot.pending.removeFirst()
                continue
            }
            let entries: [RemoteEntry]
            do {
                entries = try await retrying(delays: retryDelays) { try await reader.listDirectory(next.path) }
            } catch {
                try Task.checkCancellation()
                if case WebDAVError.unauthorized = error, snapshot.directories.isEmpty {
                    throw SourceIndexError.unauthorized
                }
                snapshot.pending.removeFirst()
                // Gone since its parent was listed: nothing to keep either.
                if case WebDAVError.notFound = error, !next.path.isEmpty { continue }
                failuresInARow.append(next)
                if next.path.isEmpty || failuresInARow.count >= 5 {
                    // The server is away rather than one folder broken. Put the
                    // folders back so the next pass asks for them again.
                    snapshot.pending.insert(contentsOf: failuresInARow, at: 0)
                    snapshot.failedPaths.removeAll { path in failuresInARow.contains { $0.path == path } }
                    await checkpoint(snapshot)
                    throw SourceIndexError.unavailable
                }
                snapshot.failedPaths.append(next.path)
                continue
            }
            failuresInARow = []
            snapshot.pending.removeFirst()

            var files: [SourceIndexSnapshot.File] = []
            for entry in entries where !entry.name.hasPrefix(".") {
                if entry.isDirectory {
                    guard next.depth < maxDepth, !ignoredNames.contains(entry.name.lowercased()) else { continue }
                    snapshot.pending.append(.init(path: entry.path, depth: next.depth + 1))
                    continue
                }
                let file = SourceIndexSnapshot.File(
                    path: entry.path, name: entry.name, size: entry.size, modifiedAt: entry.modifiedAt
                )
                if file.isVideo {
                    guard videos < maxVideos else { continue }
                    videos += 1
                    files.append(file)
                } else if file.isImage || file.isNFO {
                    files.append(file)
                }
            }
            for file in files where file.isNFO {
                if let known = snapshot.nfo[file.path], known.size == file.size, known.modifiedAt == file.modifiedAt {
                    continue
                }
                try Task.checkCancellation()
                do {
                    let data = try await reader.readFile(file.path)
                    snapshot.nfo[file.path] = .init(
                        size: file.size,
                        modifiedAt: file.modifiedAt,
                        value: NFOReader.parse(data: data, baseURL: reader.remoteURL(for: next.path, isDirectory: true))
                    )
                } catch {
                    // Unread, so the resolver tries once more when it needs it.
                    snapshot.nfo[file.path] = nil
                }
            }
            snapshot.directories[next.path] = files
            sinceCheckpoint += 1
            if sinceCheckpoint >= checkpointInterval {
                sinceCheckpoint = 0
                await checkpoint(snapshot)
            }
            if spacing > 0 { try await Task.sleep(nanoseconds: UInt64(spacing * 1_000_000_000)) }
        }
        let present = Set(snapshot.directories.values.joined().map(\.path))
        snapshot.nfo = snapshot.nfo.filter { path, _ in
            present.contains(path) || snapshot.failedPaths.contains { path.hasPrefix($0 + "/") }
        }
        snapshot.listedAt = Date()
        await checkpoint(snapshot)
        return snapshot
    }

    private static func retrying<T>(delays: [TimeInterval], _ operation: () async throws -> T) async throws -> T {
        for delay in delays {
            do {
                return try await operation()
            } catch WebDAVError.unauthorized {
                throw WebDAVError.unauthorized
            } catch WebDAVError.notFound {
                throw WebDAVError.notFound
            } catch {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        return try await operation()
    }

    /// The library rows for a listing: the same grouping, IDs, NFO and poster
    /// rules as the full scan. What only a full scan can know about a file is
    /// carried over from the rows it left.
    public static func library(
        from snapshot: SourceIndexSnapshot,
        source: WebDAVSource,
        reader: any RemoteDirectoryReading,
        known: [String: KnownRemoteFile] = [:],
        rejectedPaths: Set<String> = [],
        posterCacheDirectory: URL? = nil
    ) -> ScannedLibrary {
        var candidates: [LibraryScanner.FileCandidate] = []
        for (directory, files) in snapshot.directories.sorted(by: { $0.key < $1.key }) {
            let parent = (directory as NSString).deletingLastPathComponent
            let above = parent == directory ? [] : snapshot.directories[parent] ?? []
            func nfo(_ name: String, in listing: [SourceIndexSnapshot.File]) -> NFOMetadata? {
                listing.first { $0.name.lowercased() == name }.flatMap { snapshot.nfo[$0.path]?.value }
            }
            let showNFO = nfo("tvshow.nfo", in: files) ?? nfo("tvshow.nfo", in: above)
            let movieNFO = nfo("movie.nfo", in: files)
            let folderPoster = files.last(where: \.isFolderPoster) ?? above.last(where: \.isFolderPoster)
            for file in files where file.isVideo && !rejectedPaths.contains(file.path) {
                let base = file.baseName
                let picture = files.last { $0.isImage && $0.baseName == base } ?? folderPoster
                let cached = picture.flatMap { cachedPoster($0.path, in: posterCacheDirectory) }
                let fileInfo = known[file.path]
                candidates.append(LibraryScanner.FileCandidate(
                    relativePath: file.path,
                    name: file.name,
                    fileURL: nil,
                    remotePath: file.path,
                    posterPath: cached,
                    posterURL: cached == nil
                        ? picture.map { reader.remoteURL(for: $0.path, isDirectory: false).absoluteString } : nil,
                    nfo: nfo(base + ".nfo", in: files) ?? movieNFO,
                    showNFO: showNFO,
                    modifiedAt: file.modifiedAt ?? fileInfo?.addedAt,
                    resolution: fileInfo?.resolution,
                    dynamicRange: fileInfo?.dynamicRange,
                    contentKey: fileInfo?.contentKey
                ))
            }
        }
        return LibraryScanner.buildLibrary(
            candidates: candidates,
            sourceKind: "webdav",
            sourceID: source.id,
            sourceName: source.name,
            failedPaths: snapshot.failedPaths + snapshot.pending.map(\.path)
        )
    }

    /// Where the full scan stores a downloaded poster.
    private static func cachedPoster(_ remotePath: String, in directory: URL?) -> String? {
        guard let directory else { return nil }
        let ext = (remotePath as NSString).pathExtension.lowercased()
        let path = directory.appendingPathComponent(LibraryID.hash(remotePath) + "." + ext).path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
}

/// Facts a full scan read from the file itself.
public struct KnownRemoteFile: Equatable, Sendable {
    public var resolution: String?
    public var dynamicRange: String?
    public var contentKey: String?
    public var addedAt: Date?

    public init(resolution: String? = nil, dynamicRange: String? = nil, contentKey: String? = nil, addedAt: Date? = nil) {
        self.resolution = resolution
        self.dynamicRange = dynamicRange
        self.contentKey = contentKey
        self.addedAt = addedAt
    }
}

extension SourceIndexSnapshot.File {
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var baseName: String { (name as NSString).deletingPathExtension.lowercased() }
    var isVideo: Bool { VideoNaming.videoExtensions.contains(fileExtension) }
    var isImage: Bool { LibraryScanner.imageExtensions.contains(fileExtension) }
    var isNFO: Bool { fileExtension == "nfo" }
    var isFolderPoster: Bool {
        isImage && (["poster", "folder", "cover"].contains(baseName) || name.lowercased().contains("poster"))
    }
}

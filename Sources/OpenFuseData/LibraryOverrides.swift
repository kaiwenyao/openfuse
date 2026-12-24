import Foundation

public struct LibraryOverride: Codable, Hashable, Sendable {
    public var workID: String
    public var title: String?
    public var year: Int?
    public var overview: String?
    public var poster: String?
    /// Manual grouping key. When set, the work joins this group instead of
    /// its heuristic kind+title key; "split:<id>" forces it out of a group.
    public var mergeGroupID: String?
    public var updatedAt: Date

    public init(
        workID: String,
        title: String? = nil,
        year: Int? = nil,
        overview: String? = nil,
        poster: String? = nil,
        mergeGroupID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.workID = workID
        self.title = title
        self.year = year
        self.overview = overview
        self.poster = poster
        self.mergeGroupID = mergeGroupID
        self.updatedAt = updatedAt
    }
}

public final class LibraryOverrideStore: @unchecked Sendable {
    private struct Snapshot: Codable {
        var version: Int = 1
        var overrides: [LibraryOverride] = []
    }

    private let fileURL: URL
    private var snapshot: Snapshot
    private let lock = NSLock()

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("library-overrides.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder.openFuse.decode(Snapshot.self, from: data) {
            self.snapshot = decoded
        } else {
            self.snapshot = Snapshot()
        }
    }

    public var all: [String: LibraryOverride] {
        lock.lock(); defer { lock.unlock() }
        return Dictionary(uniqueKeysWithValues: snapshot.overrides.map { ($0.workID, $0) })
    }

    public func upsert(_ override: LibraryOverride) throws {
        lock.lock(); defer { lock.unlock() }
        if let index = snapshot.overrides.firstIndex(where: { $0.workID == override.workID }) {
            snapshot.overrides[index] = override
        } else {
            snapshot.overrides.append(override)
        }
        try flushLocked()
    }

    public func remove(workID: String) throws {
        lock.lock(); defer { lock.unlock() }
        snapshot.overrides.removeAll { $0.workID == workID }
        try flushLocked()
    }

    private func flushLocked() throws {
        let data = try JSONEncoder.openFuse.encode(snapshot)
        let temporary = fileURL.appendingPathExtension("tmp")
        try data.write(to: temporary, options: .atomic)
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary)
    }
}

public extension LibraryEpisode {
    /// The work this file is when nothing else is in its folder.
    var filmID: String? {
        guard let end = id.range(of: "-s", options: .backwards)?.lowerBound, id[..<end] != workID else { return nil }
        return String(id[..<end])
    }

    /// A correction made while this file was still listed as a film of its own;
    /// see `LibraryScanner.buildLibrary` for the ID.
    func applyingFilmOverride(_ overrides: [String: LibraryOverride]) -> LibraryEpisode {
        guard !overrides.isEmpty, let filmID, let override = overrides[filmID] else { return self }
        var episode = self
        if let title = override.title, !title.isEmpty { episode.title = title }
        if let overview = override.overview, !overview.isEmpty { episode.overview = overview }
        if let poster = override.poster, !poster.isEmpty { episode.poster = poster }
        return episode
    }
}

public extension LibraryOverride {
    func apply(to work: LibraryWork) -> LibraryWork {
        var result = work
        if let title, !title.isEmpty {
            result.title = title
            result.sortTitle = title
        }
        if let year { result.year = year }
        if let overview, !overview.isEmpty { result.overview = overview }
        if let poster, !poster.isEmpty { result.poster = poster }
        return result
    }
}

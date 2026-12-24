import Foundation

/// The videos of one folder that share a cache entry: one season of a show, or
/// one film.
public struct MetadataPrefetchUnit: Equatable, Sendable {
    public var directory: String
    public var paths: [String]
    /// Search title for a folder that mixes shows, where the folder name says
    /// nothing about the work.
    public var matchTitle: String?

    public init(directory: String, paths: [String], matchTitle: String? = nil) {
        self.directory = directory
        self.paths = paths
        self.matchTitle = matchTitle
    }
}

/// One work: what the progress counts, and what is looked up one after another
/// so the seasons of a show share a single search.
public struct MetadataPrefetchJob: Equatable, Sendable {
    public var key: String
    public var units: [MetadataPrefetchUnit]
}

public struct MetadataPrefetchPlan: Equatable, Sendable {
    public var jobs: [MetadataPrefetchJob] = []
    /// Files with no title to search for, like "01.mp4" in a folder that does
    /// not name a show either. They count as not matched without asking anyone.
    public var unsearchable = 0
}

public enum MetadataPrefetchPlanner {
    public static func plan(directories: [String: [String]]) -> MetadataPrefetchPlan {
        var plan = MetadataPrefetchPlan()
        var series: [String: [(season: Int, unit: MetadataPrefetchUnit)]] = [:]
        var movies: [String: [MetadataPrefetchUnit]] = [:]
        for (directory, paths) in directories.sorted(by: { $0.key < $1.key }) {
            let positions = BareEpisodeNames.positions(
                fileNames: paths.map { ($0 as NSString).lastPathComponent }, folder: directory
            )
            for (key, season, unit) in units(directory: directory, paths: paths) {
                if let season {
                    series[key, default: []].append((season, unit))
                } else if isSearchable(key, path: unit.paths[0], positions: positions) {
                    movies[key, default: []].append(unit)
                } else {
                    plan.unsearchable += 1
                }
            }
        }
        // Shows first: they gain the most, and season 1 names the work.
        plan.jobs = series.sorted { $0.key < $1.key }.map { key, units in
            MetadataPrefetchJob(key: "series|" + key, units: units.sorted { $0.season < $1.season }.map(\.unit))
        } + movies.sorted { $0.key < $1.key }.map { MetadataPrefetchJob(key: "movie|" + $0.key, units: $0.value) }
        return plan
    }

    /// `season` is nil for a film; `key` is the title both are grouped by.
    static func units(directory: String, paths: [String]) -> [(key: String, season: Int?, unit: MetadataPrefetchUnit)] {
        var episodes: [String: [Int: [String]]] = [:]
        var titles: [String: String] = [:]
        var result: [(key: String, season: Int?, unit: MetadataPrefetchUnit)] = []
        let bare = BareEpisodeNames(fileNames: paths.map { ($0 as NSString).lastPathComponent }, folder: directory)
        for path in paths.sorted() {
            let name = (path as NSString).lastPathComponent
            let parsed = VideoNaming.parse(fileName: name, parentFolder: directory, bare: bare)
            if let season = parsed.season, parsed.episode != nil {
                let title = bare.episode(in: name) != nil
                    ? parsed.showTitle ?? ""
                    : MediaNameParser.parse(fileURL: URL(fileURLWithPath: "/" + path), relativePath: path).showTitle
                let key = title.lowercased()
                titles[key] = titles[key] ?? title
                episodes[key, default: [:]][season, default: []].append(path)
            } else {
                let title = parsed.movieTitle ?? ""
                let year = parsed.year.map { "|\($0)" } ?? ""
                result.append((title.lowercased() + year, nil, MetadataPrefetchUnit(directory: directory, paths: [path])))
            }
        }
        // One show per folder is looked up by folder name, exactly like opening
        // that folder does. Several shows in one folder need their own titles.
        let isMixed = VideoNaming.seasonNumber(fromFolder: (directory as NSString).lastPathComponent) == nil
            && namesSeveralShows(Array(episodes.keys), folder: VideoNaming.showName(parentFolder: directory))
        if !isMixed {
            let merged = episodes.values.reduce(into: [Int: [String]]()) { $0.merge($1) { $0 + $1 } }
            let key = VideoNaming.showName(parentFolder: directory).lowercased()
            for (season, files) in merged {
                result.append((key, season, MetadataPrefetchUnit(directory: directory, paths: files.sorted())))
            }
        } else {
            for (key, seasons) in episodes {
                for (season, files) in seasons {
                    result.append((key, season, MetadataPrefetchUnit(directory: directory, paths: files, matchTitle: titles[key])))
                }
            }
        }
        return result
    }

    /// Files of one show are often named inconsistently ("Show", "Show 2019"),
    /// so different titles count only when none of them is the folder's.
    private static func namesSeveralShows(_ titles: [String], folder: String) -> Bool {
        func bare(_ text: String) -> String {
            text.lowercased().replacingOccurrences(
                of: #"(?<!\d)(19|20)\d{2}(?!\d)|[^\p{L}\p{N}]+"#, with: "", options: .regularExpression
            )
        }
        let names = Set(titles.map(bare)).filter { !$0.isEmpty }
        let folder = bare(folder)
        guard names.count > 1 else { return false }
        return folder.isEmpty || !names.contains { $0.contains(folder) || folder.contains($0) }
    }

    /// "01", "第3集" and "EP12" are positions, not titles. "300.mkv" is a film
    /// unless its folder counts through.
    static func isSearchable(_ key: String, path: String, positions: BareEpisodeNames) -> Bool {
        let title = key.split(separator: "|").first.map(String.init) ?? ""
        guard !title.isEmpty else { return false }
        if title.range(of: #"^(第\s*\d+\s*[集话話期]|(ep?|episode)\s*\d+)$"#, options: .regularExpression) != nil { return false }
        return positions.episode(in: (path as NSString).lastPathComponent) == nil
    }
}

public struct MetadataPrefetchProgress: Equatable, Sendable {
    public var total = 0
    public var matched = 0
    public var unmatched = 0
    /// Could not be asked because a site or the server did not answer.
    public var failed = 0
    public var done: Int { matched + unmatched }

    public init(total: Int = 0, matched: Int = 0, unmatched: Int = 0, failed: Int = 0) {
        self.total = total
        self.matched = matched
        self.unmatched = unmatched
        self.failed = failed
    }
}

/// Works through the jobs with bounded concurrency. Knows nothing about where
/// metadata comes from, so the queue rules are tested on their own.
public struct MetadataPrefetchRunner: Sendable {
    public enum Outcome: Sendable { case matched, unmatched, failed }

    public var concurrency = 2
    /// Waits between rounds; one more round than delays. Whatever still fails
    /// after the last one is left for the next pass.
    public var roundDelays: [TimeInterval] = [30, 120, 300]
    /// This many failures in a row mean an outage: stop asking until the next
    /// round instead of running every work into a timeout.
    public var outageLimit = 6

    public init() {}

    public func run(
        jobs: [MetadataPrefetchJob],
        unsearchable: Int = 0,
        resolve: @escaping @Sendable (MetadataPrefetchUnit) async -> Outcome,
        progress: @escaping @Sendable (MetadataPrefetchProgress) async -> Void
    ) async throws -> MetadataPrefetchProgress {
        var state = MetadataPrefetchProgress(total: jobs.count + unsearchable, unmatched: unsearchable)
        var remaining = jobs
        await progress(state)
        for round in 0...roundDelays.count {
            var failed: [MetadataPrefetchJob] = []
            var failuresInARow = 0
            var next = 0
            await withTaskGroup(of: (Int, Outcome).self) { group in
                func start() {
                    guard next < remaining.count, failuresInARow < outageLimit, !Task.isCancelled else { return }
                    let index = next
                    let job = remaining[index]
                    next += 1
                    group.addTask { (index, await Self.outcome(of: job, resolve: resolve)) }
                }
                for _ in 0..<max(1, concurrency) { start() }
                while let (index, outcome) = await group.next() {
                    switch outcome {
                    case .matched: state.matched += 1; failuresInARow = 0
                    case .unmatched: state.unmatched += 1; failuresInARow = 0
                    case .failed: failed.append(remaining[index]); failuresInARow += 1
                    }
                    if !Task.isCancelled { await progress(state) }
                    start()
                }
            }
            try Task.checkCancellation()
            remaining = Array(remaining[next...]) + failed
            guard !remaining.isEmpty, round < roundDelays.count else { break }
            try await Task.sleep(nanoseconds: UInt64(roundDelays[round] * 1_000_000_000))
        }
        state.failed = remaining.count
        await progress(state)
        return state
    }

    private static func outcome(
        of job: MetadataPrefetchJob,
        resolve: @Sendable (MetadataPrefetchUnit) async -> Outcome
    ) async -> Outcome {
        var result = Outcome.unmatched
        var hasFailure = false
        for unit in job.units {
            if Task.isCancelled { return .failed }
            switch await resolve(unit) {
            case .matched: result = .matched
            case .unmatched: break
            case .failed: hasFailure = true
            }
        }
        // A season that failed is asked for again; the finished ones are then
        // answered from the cache.
        return hasFailure ? .failed : result
    }
}

/// One pass over a WebDAV or SMB source: resolves each unit through the shared
/// directory resolver and writes the result to the library.
public struct MetadataPrefetchPass: Sendable {
    /// What the user decided for a folder; it wins over any lookup.
    public struct Correction: Equatable, Sendable {
        public var title: String?
        public var year: Int?
        public var override: LibraryOverride?
        public init(title: String? = nil, year: Int? = nil, override: LibraryOverride? = nil) {
            self.title = title
            self.year = year
            self.override = override
        }
    }

    public var resolver: DirectoryMetadataResolver
    public var library: LibraryStore
    public var sourceKind: String
    public var refresh: MetadataRefresh
    public var rejectedPaths: Set<String>
    /// Asked for each folder when its turn comes: a pass runs for a long time
    /// and the user may correct a folder meanwhile.
    public var correction: @Sendable (String) async -> Correction
    public var runner = MetadataPrefetchRunner()

    public init(
        resolver: DirectoryMetadataResolver,
        library: LibraryStore,
        sourceKind: String,
        refresh: MetadataRefresh = .whenStale,
        rejectedPaths: Set<String> = [],
        correction: @escaping @Sendable (String) async -> Correction = { _ in Correction() }
    ) {
        self.resolver = resolver
        self.library = library
        self.sourceKind = sourceKind
        self.refresh = refresh
        self.rejectedPaths = rejectedPaths
        self.correction = correction
    }

    /// Library rows for a folder the user opened. A folder that mixes shows is
    /// resolved as one work there, which says nothing about its rows.
    public static func save(
        _ metadata: DirectoryMetadata,
        directory: String,
        entries: [RemoteEntry],
        library: LibraryStore,
        sourceID: String,
        language: String
    ) {
        guard metadata.matchState != "networkFailure" else { return }
        let paths = entries.filter { !$0.isDirectory && $0.isPlayableVideo }.map(\.path)
        for (_, _, unit) in MetadataPrefetchPlanner.units(directory: directory, paths: paths) where unit.matchTitle == nil {
            try? library.saveMetadata(
                metadata, sourceKind: "webdav", sourceID: sourceID, paths: unit.paths, language: language
            )
        }
    }

    public func run(
        snapshot: SourceIndexSnapshot,
        pause: @escaping @Sendable () async -> Void = {},
        progress: @escaping @Sendable (MetadataPrefetchProgress) async -> Void
    ) async throws -> MetadataPrefetchProgress {
        let entries = snapshot.directories.mapValues { files in
            files.map { file in
                RemoteEntry(
                    path: file.path, name: file.name,
                    url: resolver.reader.remoteURL(for: file.path, isDirectory: false),
                    isDirectory: false, size: file.size, modifiedAt: file.modifiedAt
                )
            }
        }
        let videos = snapshot.directories.mapValues { files in
            files.filter { $0.isVideo && !rejectedPaths.contains($0.path) }.map(\.path)
        }
        let knownNFO = snapshot.knownNFO
        let plan = MetadataPrefetchPlanner.plan(directories: videos.filter { !$0.value.isEmpty })
        let language = resolver.service.language.identifier
        let context = MetadataRequestContext(isBackground: true, waitWhilePaused: pause)
        return try await MetadataRequestContext.$current.withValue(context) {
            try await runner.run(jobs: plan.jobs, unsearchable: plan.unsearchable, resolve: { unit in
                await pause()
                let listing = entries[unit.directory] ?? []
                let wanted = Set(unit.paths)
                let parent = (unit.directory as NSString).deletingLastPathComponent
                var known = await correction(unit.directory)
                var found: DirectoryMetadata?
                while !Task.isCancelled {
                    found = await resolver.metadata(
                        path: unit.directory,
                        entries: listing,
                        videos: listing.filter { wanted.contains($0.path) },
                        parentEntries: parent == unit.directory ? [] : entries[parent] ?? [],
                        knownNFO: knownNFO,
                        override: known.override,
                        matchTitle: known.title ?? unit.matchTitle,
                        matchYear: known.year,
                        refresh: refresh
                    )
                    // Corrected during the lookup: this answer is not wanted.
                    let latest = await correction(unit.directory)
                    if latest == known { break }
                    known = latest
                }
                guard let metadata = found, !Task.isCancelled else { return .failed }
                if metadata.matchState == "networkFailure" { return .failed }
                try? library.saveMetadata(
                    metadata, sourceKind: sourceKind, sourceID: resolver.sourceID,
                    paths: unit.paths, language: language
                )
                return metadata.isResolved ? .matched : .unmatched
            }, progress: progress)
        }
    }
}

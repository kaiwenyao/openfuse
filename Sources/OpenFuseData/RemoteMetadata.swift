import Foundation

public struct DirectoryEpisodeMetadata: Codable, Hashable, Sendable {
    public var season: Int
    public var number: Int
    public var title: String
    public var overview: String?
    public var stillURL: String?
    public var runtime: Double
    /// TMDB episode vote average, 0–10. Only shown when present.
    public var rating: Double?
    /// Languages actually used for this field after per-field fallback.
    public var titleLanguage: String?
    public var overviewLanguage: String?

    public var label: String {
        String(format: "S%02dE%02d", season, number)
    }

    public var key: String {
        String(format: "S%02dE%02d", season, number)
    }
}

public struct DirectoryPerson: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    /// Character name for cast, job title (e.g. "导演") for crew.
    public var role: String
    public var profileURL: String?

    public var id: String { "\(name)|\(role)" }

    public init(name: String, role: String, profileURL: String? = nil) {
        self.name = name
        self.role = role
        self.profileURL = profileURL
    }
}

public struct DirectoryWorkMetadata: Codable, Hashable, Sendable {
    public var kind: LibraryKind
    public var title: String
    public var year: Int?
    public var overview: String?
    public var posterURL: String?
    public var backdropURL: String?
    /// TMDB vote average and its label.
    public var tmdbRating: Double?
    public var tmdbVotes: Int?
    public var imdbID: String?
    /// Pre-formatted third-party ratings, e.g. "IMDb 8.7/10".
    public var externalRatings: [String]
    public var seasonNumbers: [Int]
    /// Ratings from non-TMDB public sources, e.g. "TVmaze 8.4/10".
    public var ratingLabels: [String]?
    /// Languages actually used for this field after per-field fallback.
    public var titleLanguage: String?
    public var overviewLanguage: String?
    public var releaseDate: String? = nil
    /// Movie runtime in minutes (TMDB `runtime`).
    public var runtimeMinutes: Int? = nil
    public var genres: [String]? = nil
    public var people: [DirectoryPerson]? = nil
    /// Set once a build that queries non-free Wikipedia posters has resolved
    /// this movie, even if no poster exists. Older caches have nil.
    public var posterVersion: Int? = nil

    public var tmdbLabel: String? {
        guard let tmdbRating else { return nil }
        return "TMDB \(String(format: "%.1f", tmdbRating))/10"
    }

    public var allRatings: [String] {
        (ratingLabels ?? []) + ([tmdbLabel].compactMap { $0 }) + externalRatings
    }
}

public struct DirectoryMetadata: Codable, Hashable, Sendable {
    public var work: DirectoryWorkMetadata
    public var episodes: [DirectoryEpisodeMetadata]
    public var sourceLabel: String
    public var updatedAt: Date
    /// Per-file movie metadata so a folder with several movies does not reuse
    /// the first title for every row.
    public var movieWorks: [String: DirectoryWorkMetadata]?
    /// matched / noCandidates / networkFailure / localOnly / partial.
    public var matchState: String?
    public var matchNote: String?

    public func episode(season: Int, number: Int) -> DirectoryEpisodeMetadata? {
        episodes.first { $0.season == season && $0.number == number }
    }

    public func episode(forKey key: String) -> DirectoryEpisodeMetadata? {
        episodes.first { $0.key == key }
    }

    public func work(for path: String) -> DirectoryWorkMetadata {
        movieWorks?[path] ?? work
    }

    /// Something was found, as opposed to the file and folder names being
    /// shown back.
    public var isResolved: Bool {
        matchState == "matched" || matchState == "partial"
    }

    /// False when a film was added to the folder after this was put together.
    public func covers(_ videos: [RemoteEntry]) -> Bool {
        guard let movieWorks else { return true }
        return videos.allSatisfy { movieWorks[$0.path] != nil }
    }

    /// One folder of films, put together from the entry of each film.
    static func combining(_ movies: [DirectoryMetadata]) -> DirectoryMetadata? {
        guard var result = movies.first, movies.count > 1 else { return movies.first }
        result.movieWorks = movies.reduce(into: [:]) { works, movie in
            works.merge(movie.movieWorks ?? [:]) { first, _ in first }
        }
        let resolved = movies.filter(\.isResolved)
        guard let first = resolved.first else {
            if let failed = movies.first(where: { $0.matchState == "networkFailure" }) {
                result.matchState = failed.matchState
                result.matchNote = failed.matchNote
            }
            return result
        }
        result.sourceLabel = first.sourceLabel
        let missing = movies.count - resolved.count
        if missing > 0 {
            result.matchState = "partial"
            result.matchNote = "\(missing) 部影片未匹配，显示本地资料"
        } else if resolved.contains(where: { $0.matchState == "partial" }) {
            result.matchState = "partial"
            result.matchNote = "匹配成功，部分字段缺失"
        }
        return result
    }
}

/// How old a cached entry may be before it is resolved again.
public enum MetadataRefresh: Sendable {
    /// Opening a folder and the automatic pass.
    case whenStale
    /// 「更新影视资料」: everything not resolved within the last hour, and every
    /// work that had no match.
    case update
    /// The user asked for this folder again.
    case force
}

private struct MetadataCacheEnvelope: Codable {
    var savedAt: Date
    var value: DirectoryMetadata
    /// Which resolver wrote the entry. 0.9.15 added per-episode summaries in
    /// the user's language; entries written before that (no version field) are
    /// re-resolved on first read instead of serving a season without them.
    var resolverVersion: Int?
    /// Some request failed while this was resolved, so a field may be missing
    /// or in the fallback language although the sources have it.
    var incomplete: Bool?

    static let current = 2

    private static let hour: TimeInterval = 60 * 60
    private static let day: TimeInterval = 24 * hour

    /// Fresh entries are served without a request. Older ones stay on disk and
    /// are still shown when the sources cannot be reached.
    func isFresh(now: Date, refresh: MetadataRefresh, episodes: Set<String> = []) -> Bool {
        if value.work.kind == .movie, value.work.posterVersion == nil { return false }
        let age = now.timeIntervalSince(savedAt)
        let lifetime: TimeInterval
        switch (refresh, value.matchState) {
        case (.force, _):
            return false
        case (.update, "matched"), (.update, "partial"):
            lifetime = Self.hour
        case (.update, _):
            lifetime = 60
        case (.whenStale, _) where incomplete == true:
            lifetime = 6 * Self.hour
        case (.whenStale, "matched"):
            // A season still airing: the folder has an episode the listing did
            // not know yet.
            let known = Set(value.episodes.map(\.key))
            lifetime = known.isEmpty || episodes.isSubset(of: known) ? 7 * Self.day : Self.day
        case (.whenStale, _):
            lifetime = 3 * Self.day
        }
        return age < lifetime
    }
}

/// Resolves one WebDAV directory to TMDB work + season data. Only the title,
/// year and public IDs leave the machine; paths and credentials never do.
public actor RemoteMetadataService {
    private let tmdb: TMDBClient?
    private let omdb: OMDbClient?
    private let publicResolver: any PublicMetadataProviding
    /// Read from the main actor without a hop, so the app can tell when the
    /// Settings language no longer matches the service it cached.
    public nonisolated let language: MetadataLanguage
    private let cacheDirectory: URL

    public init(
        tmdb: TMDBClient?,
        omdb: OMDbClient?,
        cacheDirectory: URL,
        publicResolver: any PublicMetadataProviding = PublicMetadataService(),
        language: MetadataLanguage = .current()
    ) {
        self.tmdb = tmdb
        self.omdb = omdb
        self.publicResolver = publicResolver
        self.language = language
        self.cacheDirectory = cacheDirectory
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    public func metadata(
        sourceID: String,
        directoryPath: String,
        entries: [RemoteEntry],
        nfo: NFOMetadata? = nil,
        override: LibraryOverride? = nil,
        matchTitle: String? = nil,
        matchYear: Int? = nil,
        directoryPosterURL: String? = nil,
        refresh: MetadataRefresh = .whenStale,
        persist: Bool = true
    ) async -> DirectoryMetadata? {
        // Failures are counted for this resolve alone; see MetadataRequestContext.
        await MetadataRequestContext.$current.withValue(.child()) {
            await resolve(
                sourceID: sourceID, directoryPath: directoryPath, entries: entries, nfo: nfo,
                override: override, matchTitle: matchTitle, matchYear: matchYear,
                directoryPosterURL: directoryPosterURL, refresh: refresh, persist: persist
            )
        }
    }

    private func resolve(
        sourceID: String,
        directoryPath: String,
        entries: [RemoteEntry],
        nfo: NFOMetadata?,
        override: LibraryOverride?,
        matchTitle: String?,
        matchYear: Int?,
        directoryPosterURL: String?,
        refresh: MetadataRefresh,
        persist: Bool
    ) async -> DirectoryMetadata? {
        let playable = entries.filter { !$0.isDirectory && $0.isPlayableVideo }
        guard !playable.isEmpty else { return nil }

        let parsed = VideoNaming.parse(playable, in: directoryPath)
        let episodic = parsed.filter { $0.1.season != nil && $0.1.episode != nil }
        let kind: LibraryKind = episodic.isEmpty ? .movie : .series
        if kind == .movie, playable.count > 1 {
            // Every film has its own cache entry: a folder of 500 films keeps
            // what is done when the app quits, and a new film costs one lookup.
            var movies: [DirectoryMetadata] = []
            for entry in playable {
                guard let movie = await metadata(
                    sourceID: sourceID, directoryPath: directoryPath, entries: [entry], nfo: nfo,
                    override: override, matchTitle: matchTitle, matchYear: matchYear,
                    directoryPosterURL: directoryPosterURL, refresh: refresh, persist: persist
                ) else { return nil }
                movies.append(movie)
            }
            return DirectoryMetadata.combining(movies)
        }
        let folder = (directoryPath as NSString).lastPathComponent

        let titleHint: String
        let yearHint: Int?
        let seasonHint: Int?
        var titleCandidates: [String] = []
        if let first = episodic.first {
            titleHint = first.1.showTitle?.isEmpty == false
                ? (first.1.showTitle ?? "")
                : VideoNaming.showName(parentFolder: directoryPath)
            yearHint = first.1.year
            seasonHint = first.1.season ?? VideoNaming.seasonNumber(fromFolder: folder)
            titleCandidates.append(titleHint)
            // "Shingeki no Kyojin - S01E01 - ..." supplies the romanized name.
            let base = (first.0.name as NSString).deletingPathExtension
            if let range = base.range(of: #"(?i)[\s._-]*S\d{1,2}[ ._-]?E\d{1,3}.*$"#, options: .regularExpression) {
                let prefix = String(base[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
                if !prefix.isEmpty, !titleCandidates.contains(where: { $0.caseInsensitiveCompare(prefix) == .orderedSame }) {
                    titleCandidates.append(prefix)
                }
            }
        } else {
            let first = parsed[0].1
            titleHint = first.movieTitle?.isEmpty == false ? (first.movieTitle ?? folder) : folder
            yearHint = first.year
            seasonHint = nil
        }
        if let nfoTitle = nfo?.title, !nfoTitle.isEmpty {
            titleCandidates.insert(nfoTitle, at: 0)
        }
        if let overrideTitle = override?.title, !overrideTitle.isEmpty {
            titleCandidates.insert(overrideTitle, at: 0)
        }
        if let matchTitle, !matchTitle.isEmpty {
            titleCandidates.insert(matchTitle, at: 0)
        }
        let cacheKey = cacheKeys(
            sourceID: sourceID, directoryPath: directoryPath, parsed: parsed, language: language.identifier,
            matchTitle: matchTitle, matchYear: matchYear
        )[0]
        let stored = readCache(cacheKey)
        let episodeKeys = Set(episodic.map { String(format: "S%02dE%02d", $0.1.season ?? 0, $0.1.episode ?? 0) })
        if let stored, stored.isFresh(now: Date(), refresh: refresh, episodes: episodeKeys) { return stored.value }

        let fallbackTitle = matchTitle?.isEmpty == false
            ? (matchTitle ?? titleHint)
            : (override?.title?.isEmpty == false ? (override?.title ?? titleHint) : (nfo?.title ?? titleHint))
        let fallbackYear = matchYear ?? override?.year ?? nfo?.year ?? yearHint
        let fallbackOverview = override?.overview ?? nfo?.overview
        let fallbackPoster = (override?.poster.flatMap(URL.init(string:)) ?? nfo?.posterURL)?.absoluteString
            ?? directoryPosterURL
        var episodes: [DirectoryEpisodeMetadata] = []
        var movieWorks: [String: DirectoryWorkMetadata] = [:]
        var primaryWork: DirectoryWorkMetadata?
        var sourceLabel = "本地资料"
        var usedPublic = false
        var resolvedRemote = false

        if kind == .series {
            var resolved: DirectoryWorkMetadata?
            if let tmdb, let match = await bestTMDBMatch(
                client: tmdb,
                candidates: titleCandidates,
                year: yearHint,
                kind: .series
            ), let details = await tmdb.details(kind: .series, id: match.id) {
                var seasonEpisodes: [TMDBEpisodeDetails] = []
                if let seasonHint {
                    seasonEpisodes = await tmdb.season(tvID: match.id, season: seasonHint)
                }
                episodes = seasonEpisodes.map { ep in
                    DirectoryEpisodeMetadata(
                        season: ep.season,
                        number: ep.number,
                        title: ep.title,
                        overview: ep.overview,
                        stillURL: tmdb.imageURL(path: ep.stillPath)?.absoluteString,
                        runtime: ep.runtime,
                        rating: ep.rating
                    )
                }
                var externalRatings: [String] = []
                if let imdbID = details.imdbID, let omdb, let ratings = await omdb.ratings(imdbID: imdbID) {
                    externalRatings = ratings.labels
                }
                resolved = DirectoryWorkMetadata(
                    kind: .series,
                    title: details.title,
                    year: details.year,
                    overview: details.overview,
                    posterURL: tmdb.imageURL(path: details.posterPath)?.absoluteString,
                    backdropURL: tmdb.imageURL(path: details.backdropPath)?.absoluteString,
                    tmdbRating: details.rating,
                    tmdbVotes: details.voteCount,
                    imdbID: details.imdbID,
                    externalRatings: externalRatings,
                    seasonNumbers: details.seasons.map(\.seasonNumber),
                    ratingLabels: [],
                    titleLanguage: language.identifier,
                    overviewLanguage: language.identifier
                )
                sourceLabel = "TMDB"
            } else {
                usedPublic = true
                if let publicResult = await publicResolver.series(
                    titleCandidates: titleCandidates,
                    year: yearHint,
                    season: seasonHint
                ) {
                    resolved = publicResult.work
                    episodes = publicResult.episodes
                    sourceLabel = "TVmaze / Wikipedia"
                }
            }
            resolvedRemote = resolved != nil
            primaryWork = resolved ?? DirectoryWorkMetadata(
                kind: .series,
                title: fallbackTitle,
                year: fallbackYear,
                overview: fallbackOverview,
                posterURL: fallbackPoster,
                backdropURL: nil,
                tmdbRating: nil,
                tmdbVotes: nil,
                imdbID: nil,
                externalRatings: [],
                seasonNumbers: [],
                ratingLabels: nil
            )
        } else {
            // Resolve every movie file separately so a folder with several
            // films never copies the first film's metadata onto all rows.
            for (entry, info) in parsed {
                let title = matchTitle ?? override?.title ?? nfo?.title ?? info.movieTitle ?? folder
                let year = matchYear ?? override?.year ?? nfo?.year ?? info.year
                var work: DirectoryWorkMetadata?
                if let tmdb, let match = await bestTMDBMatch(
                    client: tmdb,
                    candidates: [title],
                    year: year,
                    kind: .movie
                ), let details = await tmdb.details(kind: .movie, id: match.id) {
                    var externalRatings: [String] = []
                    if let imdbID = details.imdbID, let omdb, let ratings = await omdb.ratings(imdbID: imdbID) {
                        externalRatings = ratings.labels
                    }
                    work = DirectoryWorkMetadata(
                        kind: .movie,
                        title: details.title,
                        year: details.year,
                        overview: details.overview,
                        posterURL: tmdb.imageURL(path: details.posterPath)?.absoluteString,
                        backdropURL: tmdb.imageURL(path: details.backdropPath)?.absoluteString,
                        tmdbRating: details.rating,
                        tmdbVotes: details.voteCount,
                        imdbID: details.imdbID,
                        externalRatings: externalRatings,
                        seasonNumbers: [],
                        ratingLabels: [],
                        titleLanguage: language.identifier,
                        overviewLanguage: language.identifier,
                        releaseDate: details.releaseDate,
                        runtimeMinutes: details.runtimeMinutes,
                        genres: details.genres,
                        people: details.people
                    )
                    sourceLabel = "TMDB"
                } else {
                    usedPublic = true
                    if let publicWork = await publicResolver.movie(
                        titleCandidates: [title, info.movieTitle ?? ""],
                        year: year
                    ) {
                        work = publicWork
                        sourceLabel = "Wikipedia / Wikidata"
                    }
                }
                if work != nil { resolvedRemote = true }
                let finalWork = work ?? DirectoryWorkMetadata(
                    kind: .movie,
                    title: title,
                    year: year,
                    overview: fallbackOverview,
                    posterURL: fallbackPoster,
                    backdropURL: nil,
                    tmdbRating: nil,
                    tmdbVotes: nil,
                    imdbID: nil,
                    externalRatings: [],
                    seasonNumbers: [],
                    ratingLabels: nil
                )
                movieWorks[entry.path] = finalWork
                if primaryWork == nil { primaryWork = finalWork }
            }
        }

        guard var work = primaryWork else { return nil }
        // NFO and manual corrections win field by field; remote sources fill gaps.
        work.title = matchTitle?.isEmpty == false
            ? (matchTitle ?? work.title)
            : (override?.title?.isEmpty == false ? (override?.title ?? work.title) : (nfo?.title ?? work.title))
        work.year = matchYear ?? override?.year ?? nfo?.year ?? work.year
        work.overview = override?.overview ?? nfo?.overview ?? work.overview
        if let poster = override?.poster.flatMap(URL.init(string:)) ?? nfo?.posterURL {
            work.posterURL = poster.absoluteString
        }
        // A picture shipped inside the directory is the last resort, so it
        // never hides a poster the matched work already provides.
        if work.posterURL == nil { work.posterURL = directoryPosterURL }
        if kind == .movie { work.posterVersion = 1 }
        if !movieWorks.isEmpty {
            for key in movieWorks.keys {
                guard var item = movieWorks[key] else { continue }
                item.title = work.title
                item.year = work.year
                item.overview = override?.overview ?? nfo?.overview ?? item.overview
                if let poster = override?.poster.flatMap(URL.init(string:)) ?? nfo?.posterURL {
                    item.posterURL = poster.absoluteString
                }
                if item.posterURL == nil { item.posterURL = directoryPosterURL }
                item.posterVersion = 1
                movieWorks[key] = item
            }
        }
        var matchState = "matched"
        var matchNote: String?
        if usedPublic {
            let networkFailed = await publicResolver.lastFailure()
            if !resolvedRemote {
                matchState = networkFailed ? "networkFailure" : "noCandidates"
                matchNote = networkFailed ? "网络不可用，显示本地资料" : "未找到公开候选，显示本地资料"
            } else if work.overview == nil || work.posterURL == nil || work.year == nil {
                matchState = "partial"
                matchNote = "匹配成功，部分字段缺失"
            } else {
                matchState = "matched"
                matchNote = sourceLabel
            }
        } else if sourceLabel == "本地资料" {
            matchState = "localOnly"
            matchNote = "仅本地/NFO 资料"
        } else {
            matchNote = sourceLabel
        }
        // A cancelled resolve is an unfinished one, not an answer.
        if Task.isCancelled { return nil }
        let failures = MetadataRequestContext.current?.failures ?? 0
        if let stored, stored.value.isResolved,
           !(resolvedRemote && (failures == 0 || stored.incomplete == true)) {
            // The sources are down, or answered worse than last time. What was
            // found before is still the best there is to show. Touching the file
            // keeps `pruneCache` from taking it for an abandoned one.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: cacheDirectory.appendingPathComponent(cacheKey + ".json").path
            )
            return stored.value
        }
        let metadata = DirectoryMetadata(
            work: work,
            episodes: episodes,
            sourceLabel: sourceLabel,
            updatedAt: Date(),
            movieWorks: movieWorks.isEmpty ? nil : movieWorks,
            matchState: matchState,
            matchNote: matchNote
        )
        if persist { writeCache(cacheKey, metadata, incomplete: failures > 0) }
        return metadata
    }

    private func bestTMDBMatch(
        client: TMDBClient,
        candidates: [String],
        year: Int?,
        kind: LibraryKind
    ) async -> TMDBMatch? {
        for candidate in candidates where !candidate.isEmpty {
            if let year {
                let results = await client.candidates(title: candidate, year: year, kind: kind, limit: 8)
                if let exact = results.first(where: { $0.year == year }) { return exact }
                if let first = results.first { return first }
            }
            if let match = await client.match(title: candidate, year: year, kind: kind) {
                return match
            }
        }
        return nil
    }

    /// The cached answer for these videos when every entry is still fresh.
    public func freshMetadata(
        sourceID: String,
        directoryPath: String,
        entries: [RemoteEntry],
        matchTitle: String? = nil,
        matchYear: Int? = nil,
        refresh: MetadataRefresh = .whenStale
    ) -> DirectoryMetadata? {
        let parsed = VideoNaming.parse(entries.filter { !$0.isDirectory && $0.isPlayableVideo }, in: directoryPath)
        let episodic = parsed.filter { $0.1.season != nil && $0.1.episode != nil }
        let keys = cacheKeys(
            sourceID: sourceID, directoryPath: directoryPath, parsed: parsed, language: language.identifier,
            matchTitle: matchTitle, matchYear: matchYear
        )
        let episodeKeys = Set(episodic.map { String(format: "S%02dE%02d", $0.1.season ?? 0, $0.1.episode ?? 0) })
        var results: [DirectoryMetadata] = []
        for key in keys {
            guard let stored = readCache(key),
                  stored.isFresh(now: Date(), refresh: refresh, episodes: episodeKeys) else { return nil }
            results.append(stored.value)
        }
        return DirectoryMetadata.combining(results)
    }

    /// Reads the persisted enrichment for a directory without network access,
    /// however old it is. `fileName` names the video asked about; without it
    /// only a season folder can be found, because films are stored one by one.
    public func cachedMetadata(
        sourceID: String,
        directoryPath: String,
        fileName: String? = nil,
        matchTitle: String? = nil,
        matchYear: Int? = nil,
        season: Int? = nil
    ) -> DirectoryMetadata? {
        let key: String?
        // "01.mp4" is an episode when its folder was resolved as a show.
        if let fileName, BareEpisodeNames.all.episode(in: fileName) != nil,
           let show = cachedMetadata(
               sourceID: sourceID, directoryPath: directoryPath, matchTitle: matchTitle, matchYear: matchYear,
               season: VideoNaming.seasonNumber(fromFolder: (directoryPath as NSString).lastPathComponent) ?? 1
           ), show.work.kind == .series { return show }
        if let fileName {
            let path = directoryPath.isEmpty ? fileName : directoryPath + "/" + fileName
            let entry = RemoteEntry(path: path, name: fileName, url: URL(fileURLWithPath: "/"), isDirectory: false)
            key = cacheKeys(
                sourceID: sourceID, directoryPath: directoryPath,
                parsed: [(entry, VideoNaming.parse(fileName: fileName, parentFolder: directoryPath))],
                language: language.identifier, matchTitle: matchTitle, matchYear: matchYear
            ).first
        } else {
            key = Self.cacheKey(
                sourceID: sourceID,
                kind: .series,
                title: VideoNaming.showName(parentFolder: directoryPath),
                season: season ?? VideoNaming.seasonNumber(fromFolder: (directoryPath as NSString).lastPathComponent),
                year: VideoNaming.year(in: directoryPath),
                language: language.identifier,
                matchTitle: matchTitle,
                matchYear: matchYear,
                moviePath: nil
            )
        }
        return key.flatMap { readCache($0)?.value }
    }

    /// One key for a folder of episodes, one per file for films.
    private func cacheKeys(
        sourceID: String,
        directoryPath: String,
        parsed: [(RemoteEntry, VideoNaming.Parsed)],
        language: String,
        matchTitle: String?,
        matchYear: Int?
    ) -> [String] {
        let folder = (directoryPath as NSString).lastPathComponent
        if let first = parsed.first(where: { $0.1.season != nil && $0.1.episode != nil })?.1 {
            return [Self.cacheKey(
                sourceID: sourceID, kind: .series, title: Self.showTitle(first, directoryPath: directoryPath),
                season: first.season, year: first.year, language: language,
                matchTitle: matchTitle, matchYear: matchYear, moviePath: nil
            )]
        }
        return parsed.map { entry, info in
            Self.cacheKey(
                sourceID: sourceID, kind: .movie, title: Self.movieTitle(info, folder: folder),
                season: nil, year: info.year, language: language,
                matchTitle: matchTitle, matchYear: matchYear, moviePath: entry.path
            )
        }
    }

    private static func showTitle(_ parsed: VideoNaming.Parsed, directoryPath: String) -> String {
        guard let title = parsed.showTitle, !title.isEmpty else {
            return VideoNaming.showName(parentFolder: directoryPath)
        }
        return title
    }

    /// Everything stored for a source the user removed.
    public func removeSource(sourceID: String) {
        removeFiles { $0.lastPathComponent.hasPrefix(sourceID + "-") }
    }

    /// Entries of files that no longer exist are never read again; everything
    /// still in use is rewritten or touched by the regular passes.
    public func pruneCache(olderThan age: TimeInterval = 60 * 24 * 60 * 60) {
        let limit = Date().addingTimeInterval(-age)
        removeFiles {
            let modified = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return modified.map { $0 < limit } ?? false
        }
    }

    private func removeFiles(where condition: (URL) -> Bool) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where condition(file) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The user pressed 重试: ask even a site that failed a moment ago.
    public func retryNow() async {
        await publicResolver.retryNow()
        await tmdb?.retryNow()
    }

    /// Start of a refresh: do not answer from what this session already knows.
    public func forgetSessionResults() async {
        await publicResolver.forgetResults()
        await tmdb?.forgetResults()
    }

    private static func movieTitle(_ parsed: VideoNaming.Parsed?, folder: String) -> String {
        guard let title = parsed?.movieTitle, !title.isEmpty else { return folder }
        return title
    }

    /// File name of one entry. Titles are reduced to ASCII and Chinese
    /// characters; a title that loses letters that way (Cyrillic, kana, …) or
    /// is cut gets a digest, or two shows would share one entry. The year tells
    /// remakes apart, and a manual match has an entry of its own.
    private static func cacheKey(
        sourceID: String,
        kind: LibraryKind,
        title: String,
        season: Int?,
        year: Int?,
        language: String,
        matchTitle: String?,
        matchYear: Int?,
        moviePath: String?
    ) -> String {
        var clean = title.replacingOccurrences(of: #"[^A-Za-z0-9\u4e00-\u9fa5]+"#, with: "-", options: .regularExpression)
        let losesLetters = title.range(of: #"[\p{L}\p{N}&&[^A-Za-z0-9\u4e00-\u9fa5]]"#, options: .regularExpression) != nil
        if losesLetters || clean.count > 48 {
            clean = String(clean.prefix(48)) + "-" + String(LibraryID.hash(title).prefix(8))
        }
        var key = "\(sourceID)-\(language)-\(kind.rawValue)-\(clean)-\(season ?? 0)"
        if let year { key += "-y\(year)" }
        if let moviePath { key += "-f" + String(LibraryID.hash(moviePath).prefix(12)) }
        if let matchTitle, !matchTitle.isEmpty {
            key += "-m" + String(LibraryID.hash("\(matchTitle)|\(matchYear ?? 0)").prefix(8))
        }
        return key
    }

    /// An entry this build can read, of any age. Builds up to 0.9.8 also
    /// persisted `networkFailure` results; those are deleted on sight so one
    /// flaky request never blanks a directory. Entries written by an older
    /// resolver (or without a version) are dropped as well, so an upgrade
    /// re-reads the directory with the current sources.
    private func readCache(_ key: String) -> MetadataCacheEnvelope? {
        let url = cacheDirectory.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder.openFuse.decode(MetadataCacheEnvelope.self, from: data) else { return nil }
        guard envelope.resolverVersion == MetadataCacheEnvelope.current,
              envelope.value.matchState != "networkFailure" else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return envelope
    }

    private func writeCache(_ key: String, _ value: DirectoryMetadata, incomplete: Bool) {
        // An offline result is a placeholder for the UI, not an answer.
        guard value.matchState != "networkFailure" else { return }
        let url = cacheDirectory.appendingPathComponent(key + ".json")
        let envelope = MetadataCacheEnvelope(
            savedAt: Date(), value: value, resolverVersion: MetadataCacheEnvelope.current,
            incomplete: incomplete ? true : nil
        )
        guard let data = try? JSONEncoder.openFuse.encode(envelope) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

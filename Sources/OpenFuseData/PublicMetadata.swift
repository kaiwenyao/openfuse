import Foundation

/// Zero-configuration public metadata: TVmaze for TV, Wikipedia + Wikidata for
/// movies and localized summaries. No API key is required; only titles, years
/// and public IDs are sent.
public protocol PublicMetadataProviding: Sendable {
    func series(
        titleCandidates: [String],
        year: Int?,
        season: Int?
    ) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])?
    func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata?
    func lastFailure() async -> Bool
    /// The user asked to try again: drop the pause after an outage.
    func retryNow() async
    /// Forget what this session already resolved, so a refresh asks again.
    func forgetResults() async
}

public extension PublicMetadataProviding {
    func retryNow() async {}
    func forgetResults() async {}
}

public actor PublicMetadataService: PublicMetadataProviding {
    private let session: URLSession
    private var seriesCache: [String: (DirectoryWorkMetadata, [DirectoryEpisodeMetadata])] = [:]
    private var movieCache: [String: DirectoryWorkMetadata] = [:]
    private var wikiCache: [String: WikipediaSummary?] = [:]
    private var requestFailed = false
    private var failureTotal = 0
    private let gate = MetadataGatekeeper()
    /// Successful answers of this session. Seasons of one show ask for the same
    /// search, listing and article, which is one request instead of one each.
    private var responses: [URL: Data] = [:]
    private static let maxResponses = 200
    private static let maxResponseBytes = 512 * 1024
    private let language: MetadataLanguage
    /// Acceptance seam: when set, every public request goes to this origin
    /// with its path and query intact, so a local fixture server can stand in
    /// for TVmaze, Wikipedia and Bangumi with the real response shapes.
    private let baseURL: URL?

    public func lastFailure() async -> Bool {
        MetadataRequestContext.current.map { $0.failures > 0 } ?? requestFailed
    }

    public func retryNow() async { await gate.forgetOutages() }

    public func forgetResults() async {
        seriesCache.removeAll()
        movieCache.removeAll()
        wikiCache.removeAll()
        responses.removeAll()
    }

    private func noteFailure() {
        requestFailed = true
        failureTotal += 1
        MetadataRequestContext.current?.recordFailure()
    }

    /// Grows with every failed request of the current resolve; comparing two
    /// readings tells whether an empty answer in between can be trusted.
    private var failureMarker: Int { MetadataRequestContext.current?.failures ?? failureTotal }

    /// Rewrites `https://api.tvmaze.com/x` to `<base>/x` when a fixture origin
    /// is configured; the host travels in the path so one server can serve all.
    private func rerouted(_ url: URL) -> URL {
        guard let baseURL else { return url }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/" + url.host! + url.path
        // Keep the query exactly as encoded on the original URL: assigning
        // `query` would re-encode the percent signs of a Chinese title into
        // `%25`, and a decoded query with spaces would be mangled.
        components?.percentEncodedQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        return components?.url ?? url
    }

    private func fetch(_ url: URL) async -> Data? {
        // Test seam for acceptance runs: pretend the public sources are unreachable.
        if ProcessInfo.processInfo.environment["OPENFUSE_PUBLIC_METADATA_OFFLINE"] == "1" {
            noteFailure()
            return nil
        }
        if let known = responses[url] { return known }
        let host = url.host ?? ""
        guard await gate.admit(host) else {
            noteFailure()
            return nil
        }
        // The same request may have been answered while this one waited.
        if let known = responses[url] { return known }
        let target = rerouted(url)
        if ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_METADATA"] == "1" {
            FileHandle.standardError.write("[metadata] GET \(target.absoluteString)\n".data(using: .utf8)!)
        }
        do {
            var request = URLRequest(url: target)
            request.setValue("OpenFuse/1.0 (https://github.com/kaiwenyao/openfuse)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard await gate.accept(response, host: host) else {
                noteFailure()
                return nil
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if status == 200 || status == 404, data.count <= Self.maxResponseBytes {
                if responses.count >= Self.maxResponses { responses.removeAll() }
                responses[url] = data
            }
            return data
        } catch {
            await gate.noAnswer(from: host)
            noteFailure()
            return nil
        }
    }

    public convenience init(language: MetadataLanguage = .current()) {
        self.init(
            language: language,
            session: nil,
            baseURL: ProcessInfo.processInfo.environment["OPENFUSE_PUBLIC_METADATA_BASE_URL"].flatMap(URL.init(string:))
        )
    }

    init(language: MetadataLanguage, session: URLSession?, baseURL: URL?) {
        self.language = language
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 20
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: - Series

    public func series(
        titleCandidates: [String],
        year: Int?,
        season: Int?
    ) async -> (work: DirectoryWorkMetadata, episodes: [DirectoryEpisodeMetadata])? {
        requestFailed = false
        let key = titleCandidates.joined(separator: "|") + "|\(year ?? 0)|\(season ?? 0)|\(language.identifier)"
        if let cached = seriesCache[key] { return cached }
        let failuresBefore = failureMarker
        var best: TVmazeShow?
        var bestScore = -1
        for candidate in titleCandidates where !candidate.isEmpty {
            for show in await tvmazeSearch(candidate) {
                var score = 0
                if let year, let premiered = show.premiered, premiered.hasPrefix(String(year)) {
                    score += 100
                }
                if show.name.localizedCaseInsensitiveContains(candidate) { score += 20 }
                if show.type?.lowercased() == "animation" { score += 5 }
                if score > bestScore {
                    best = show
                    bestScore = score
                }
            }
        }
        guard let show = best else { return nil }

        let wiki = await wikipediaSummary(
            queries: [show.name] + titleCandidates + ["\(show.name) 动画", "\(show.name) TV series"],
            preferredLanguages: language.wikipedia
        )
        var episodes: [DirectoryEpisodeMetadata] = []
        if let season {
            episodes = await tvmazeEpisodes(showID: show.id, season: season)
        }
        var title = wiki.map { language.localizedTitle($0.title) } ?? show.name
        let wikiOverview = wiki?.extract
        let disambiguation = wikiOverview?.lowercased().contains("usually refers to") == true
            || wikiOverview?.lowercased().contains("may refer to") == true
            || wikiOverview?.contains("可以指") == true
        var overview = disambiguation ? Self.stripHTML(show.summary) : (wikiOverview ?? Self.stripHTML(show.summary))
        var titleLanguage = wiki.map { language.recordedLanguage($0.language) }
        var overviewLanguage = wiki?.extract != nil ? titleLanguage : "en"
        // Per-episode text in the user's language, merged field by field onto
        // the TVmaze listing (which always supplies the numbering and stills).
        var localizedEpisodes: [WikipediaEpisode] = []
        var localizedEpisodeLanguage: String?
        if let season, !episodes.isEmpty {
            if let page = await wikipediaEpisodeList(
                titleCandidates: [show.name] + titleCandidates + [wiki?.title].compactMap { $0 },
                preferredLanguages: language.wikipedia,
                season: season,
                matching: episodes
            ) {
                localizedEpisodes = page.episodes
                localizedEpisodeLanguage = language.recordedLanguage(page.language)
            }
        }
        var bangumi: BangumiSubject?
        if language.isChinese || language.identifier == "ja" {
            bangumi = await bangumiSubject(candidates: [show.name] + titleCandidates)
        }
        if let bangumi {
            let localizedTitle = language.identifier == "ja"
                ? bangumi.name
                : language.convert(bangumi.nameCN ?? bangumi.name)
            if !localizedTitle.isEmpty {
                title = localizedTitle
                titleLanguage = language.identifier
            }
            if language.isChinese, let summary = bangumi.summary, Self.isChineseText(summary) {
                overview = language.convert(summary)
                overviewLanguage = language.identifier
            }
        }
        var bangumiEpisodeList: [Int: BangumiEpisode] = [:]
        if bangumi != nil, let season, !episodes.isEmpty {
            bangumiEpisodeList = await bangumiEpisodes(subjectID: bangumi!.id)
        }
        episodes = Self.mergeEpisodes(
            base: episodes,
            localized: localizedEpisodes,
            localizedLanguage: localizedEpisodeLanguage,
            bangumi: bangumiEpisodeList,
            language: language
        )
        let work = DirectoryWorkMetadata(
            kind: .series,
            title: title,
            year: show.premiered.flatMap { Int($0.prefix(4)) } ?? year,
            overview: overview,
            posterURL: show.image?.original ?? wiki?.thumbnail,
            backdropURL: nil,
            tmdbRating: nil,
            tmdbVotes: nil,
            imdbID: show.externals?.imdb,
            externalRatings: [],
            seasonNumbers: Array(Set(episodes.map(\.season))).sorted(),
            ratingLabels: show.rating?.average.map { [String(format: "TVmaze %.1f/10", $0)] } ?? [],
            titleLanguage: titleLanguage,
            overviewLanguage: overviewLanguage
        )
        let result = (work, episodes)
        if failureMarker == failuresBefore { seriesCache[key] = result }
        return result
    }

    // MARK: - Movies

    public func movie(titleCandidates: [String], year: Int?) async -> DirectoryWorkMetadata? {
        requestFailed = false
        let key = titleCandidates.joined(separator: "|") + "|\(year ?? 0)|\(language.identifier)"
        if let cached = movieCache[key] { return cached }
        let failuresBefore = failureMarker
        let queries = titleCandidates.flatMap { candidate -> [String] in
            var values = [candidate]
            if let year {
                values.append("\(candidate) \(year) 电影")
                values.append("\(candidate) \(year) film")
            }
            return values
        }
        var picked: (WikipediaSummary, (isFilm: Bool, year: Int?, sitelinks: [String: String]))?
        outer: for lang in language.wikipedia {
            for query in queries {
                guard let candidate = await lookupSummary(query: query, language: lang) else { continue }
                if let year, let summaryYear = candidate.year, abs(summaryYear - year) > 1 { continue }
                let candidateVerified = await wikidataVerifyMovie(candidate.wikibaseItem, year: year)
                if let year, let verifiedYear = candidateVerified.year, abs(verifiedYear - year) > 1 { continue }
                guard candidateVerified.isFilm || Self.looksLikeFilm(candidate) else { continue }
                picked = (candidate, candidateVerified)
                break outer
            }
        }
        guard var (summary, verified) = picked else { return nil }
        if let verifiedYear = verified.year, summary.year == nil {
            summary.year = verifiedYear
        }
        var posterURL = summary.thumbnail
        // A Chinese Wikipedia article may expose no pageimage even with
        // pilicense=any. Ask the linked article in another language on the
        // same Wikidata entity before looking at Bangumi.
        if posterURL == nil {
            var otherLanguages = language.wikipedia.filter { $0 != summary.language }
            if !otherLanguages.contains("en") { otherLanguages.append("en") }
            for wikiLang in otherLanguages {
                guard let linkedTitle = verified.sitelinks[wikiLang] else { continue }
                if let alt = await pageSummary(title: linkedTitle, language: wikiLang), let thumb = alt.thumbnail {
                    posterURL = thumb
                    break
                }
            }
        }
        // Bangumi search ranks partial-word matches first; only use a cover
        // whose title and year actually match the film.
        if posterURL == nil,
           let bangumi = await bangumiSubject(candidates: titleCandidates + [summary.title], year: year),
           let cover = bangumi.posterURL {
            posterURL = cover.replacingOccurrences(of: "http://", with: "https://", options: .anchored)
        }
        let work = DirectoryWorkMetadata(
            kind: .movie,
            title: language.localizedTitle(summary.title),
            year: summary.year ?? verified.year ?? year,
            overview: summary.extract,
            posterURL: posterURL,
            backdropURL: nil,
            tmdbRating: nil,
            tmdbVotes: nil,
            imdbID: nil,
            externalRatings: [],
            seasonNumbers: [],
            ratingLabels: [],
            titleLanguage: language.recordedLanguage(summary.language),
            overviewLanguage: language.recordedLanguage(summary.language)
        )
        if failureMarker == failuresBefore { movieCache[key] = work }
        return work
    }

    // MARK: - Per-episode merge

    /// Combines, episode by episode, the TVmaze listing with text in the user's
    /// language. Each field falls back on its own, so an episode with a
    /// translated title but no translated synopsis keeps the English synopsis
    /// and is marked as such.
    ///
    /// - Localized title: the wiki row's title when the row is aligned, else the
    ///   Bangumi title when the Bangumi entry is in the user's language.
    /// - Synopsis: the wiki row's summary, else a Bangumi `desc` that really is
    ///   in the user's language, else the TVmaze English text, else nothing.
    ///
    /// Bangumi `desc` is only trusted after a script check: a Japanese staff
    /// list or an English plot must never be presented as a Chinese synopsis.
    static func mergeEpisodes(
        base: [DirectoryEpisodeMetadata],
        localized: [WikipediaEpisode],
        localizedLanguage: String?,
        bangumi: [Int: BangumiEpisode],
        language: MetadataLanguage
    ) -> [DirectoryEpisodeMetadata] {
        // A page numbers each season separately, so rows are keyed by episode
        // number; the first row for a number wins.
        var rows: [Int: WikipediaEpisode] = [:]
        for episode in localized where rows[episode.number] == nil { rows[episode.number] = episode }
        let bangumiLanguage: String? = language.identifier == "ja" ? "ja" : (language.isChinese ? language.identifier : nil)
        return base.map { episode in
            var result = episode
            let wiki = rows[episode.number]
            let wikiTitle = wiki?.title.flatMap { $0.isEmpty ? nil : $0 }
            let wikiSummary = wiki?.summary.flatMap { $0.isEmpty ? nil : $0 }
            let bangumiRow = bangumi[episode.number]
            // Bangumi title: only in the entry's own language (`name` is
            // Japanese, `name_cn` Chinese). A Chinese page under a Japanese
            // setting is not a Japanese title.
            let bangumiTitle: String? = bangumiRow.flatMap { row -> String? in
                switch language.identifier {
                case "ja": return row.name.isEmpty ? nil : row.name
                default:
                    guard let nameCN = row.nameCN, Self.containsHanCharacters(nameCN) else { return nil }
                    return language.convert(nameCN)
                }
            }
            let bangumiSummary: String? = bangumiRow.flatMap { row -> String? in
                guard let desc = row.desc else { return nil }
                let text = Self.cleanBangumiDescription(desc)
                guard language.isChinese ? Self.isChineseText(text) : Self.isJapaneseText(text) else { return nil }
                return language.convert(text)
            }
            if bangumiLanguage != nil, let bangumiTitle {
                result.title = bangumiTitle
                result.titleLanguage = bangumiLanguage
            }
            if let wikiTitle, let localizedLanguage {
                result.title = language.localizedTitle(wikiTitle)
                result.titleLanguage = localizedLanguage
            }
            if let wikiSummary, let localizedLanguage {
                result.overview = language.convert(wikiSummary)
                result.overviewLanguage = localizedLanguage
            } else if let bangumiSummary, let bangumiLanguage {
                result.overview = bangumiSummary
                result.overviewLanguage = bangumiLanguage
            }
            // else: keep the TVmaze English synopsis and its recorded language.
            return result
        }
    }

    static func cleanBangumiDescription(_ desc: String) -> String {
        var lines = desc.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && (trimmed.range(of: #"^[^：:]{1,12}[：:]"#, options: .regularExpression) != nil)
                && (trimmed.contains("シナリオ") || trimmed.contains("作画") || trimmed.contains("演出") || trimmed.contains("監督") || trimmed.contains("脚本") || trimmed.contains("絵コンテ"))
        }) {
            lines = Array(lines[..<first])
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isJapaneseText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
    }

    // MARK: - Wikipedia episode lists

    /// Finds a Wikipedia episode-list page for the matched show in the user's
    /// preferred language and returns the rows of `season`, but only when the
    /// page can be trusted to describe that show and season: its rows have to
    /// line up with the TVmaze listing by number, and at least one `AltTitle`
    /// (original title) has to match a TVmaze title. Without that confirmation
    /// the result is nil and the English listing stands.
    func wikipediaEpisodeList(
        titleCandidates: [String],
        preferredLanguages: [String],
        season: Int,
        matching episodes: [DirectoryEpisodeMetadata]
    ) async -> (episodes: [WikipediaEpisode], language: String)? {
        for wikiLanguage in preferredLanguages where wikiLanguage != "en" {
            let queries = titleCandidates.flatMap { [$0, "\($0) 剧集列表", "\($0) 集数列表", "\($0) episodes", "List of \($0) episodes", "\($0) Épisodes"] }
            var seen: Set<String> = []
            for query in queries where !query.isEmpty && seen.insert(query.lowercased()).inserted {
                guard let page = await searchEpisodeListPage(query: query, language: wikiLanguage) else { continue }
                let rows = WikipediaEpisodeList.episodesBySeason(fromWikitext: page.wikitext)[season] ?? []
                guard !rows.isEmpty else { continue }
                guard Self.episodeListMatches(rows, against: episodes) else { continue }
                return (rows, wikiLanguage)
            }
        }
        return nil
    }

    /// A page is trusted when its season covers most of the TVmaze episode
    /// numbers and, when the rows carry original titles, those titles are the
    /// TVmaze titles. A page about another show with the same season shape
    /// fails the title check; a page without `AltTitle` is accepted only when
    /// every TVmaze number has a row (a complete 1:1 numbering).
    static func episodeListMatches(_ rows: [WikipediaEpisode], against episodes: [DirectoryEpisodeMetadata]) -> Bool {
        guard !rows.isEmpty, !episodes.isEmpty else { return false }
        let numbers = Set(rows.map(\.number))
        let covered = episodes.filter { numbers.contains($0.number) }.count
        guard Double(covered) / Double(episodes.count) >= 0.8 else { return false }
        let tvmazeTitles = Set(episodes.map { Self.normalizeTitle($0.title) })
        let originals = rows.compactMap(\.originalTitle).map(Self.normalizeTitle)
        let comparable = originals.filter { !$0.isEmpty }
        if comparable.isEmpty {
            return numbers.count >= episodes.count
        }
        let hits = comparable.filter { tvmazeTitles.contains($0) }.count
        return Double(hits) / Double(comparable.count) >= 0.6
    }

    static func normalizeTitle(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: "", options: .regularExpression)
    }

    private struct EpisodeListPage {
        var title: String
        var wikitext: String
    }

    /// Searches for an episode-list page and returns its wikitext. A search hit
    /// whose title does not look like an episode list is skipped, so the main
    /// article (which only has the lead extract) is never parsed for rows.
    private func searchEpisodeListPage(query: String, language: String) async -> EpisodeListPage? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://\(language).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(encoded)&format=json&srlimit=5"),
              let data = await fetch(searchURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObject = object["query"] as? [String: Any],
              let results = queryObject["search"] as? [[String: Any]] else {
            return nil
        }
        for result in results {
            guard let title = result["title"] as? String, Self.looksLikeEpisodeList(title) else { continue }
            var components = URLComponents(string: "https://\(language).wikipedia.org/w/api.php")!
            components.queryItems = [
                URLQueryItem(name: "action", value: "parse"),
                URLQueryItem(name: "page", value: title),
                URLQueryItem(name: "prop", value: "wikitext"),
                // The wikitext in the user's variant: zh serves Hans/Hant as asked.
                URLQueryItem(name: "variant", value: languageVariant),
                URLQueryItem(name: "format", value: "json"),
            ]
            guard let url = components.url,
                  let pageData = await fetch(url),
                  let page = try? JSONSerialization.jsonObject(with: pageData) as? [String: Any],
                  let parse = page["parse"] as? [String: Any],
                  let wikitext = parse["wikitext"] as? [String: Any],
                  let text = wikitext["*"] as? String else { continue }
            if WikipediaEpisodeList.episodesBySeason(fromWikitext: text).isEmpty { continue }
            return EpisodeListPage(title: title, wikitext: text)
        }
        return nil
    }

    /// Titles like "疑犯追蹤集數列表", "List of Person of Interest episodes",
    /// "Person of Interest/Episodenliste", "Episodios de Person of Interest".
    static func looksLikeEpisodeList(_ title: String) -> Bool {
        let lower = title.lowercased()
        let markers = ["episode", "episoden", "épisode", "episodio", "episódio", "集数列表", "集數列表", "剧集列表", "分集", "各話", "エピソード"]
        return markers.contains { lower.contains($0) }
    }

    struct BangumiSubject {
        var id: Int
        var name: String
        var nameCN: String?
        var summary: String?
        var posterURL: String? = nil
    }

    struct BangumiEpisode {
        var sort: Int
        var name: String
        var nameCN: String?
        var desc: String?

        init(sort: Int, name: String, nameCN: String?, desc: String?) {
            self.sort = sort
            self.name = name
            self.nameCN = nameCN
            self.desc = desc
        }
    }

    private func bangumiSubject(candidates: [String], year: Int? = nil) async -> BangumiSubject? {
        let candidateKeys = Set(candidates.map(Self.matchTitleKey).filter { !$0.isEmpty })
        guard !candidateKeys.isEmpty else { return nil }
        for candidate in candidates where !candidate.isEmpty {
            guard let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://api.bgm.tv/search/subject/\(encoded)?type=2&responseGroup=large"),
                  let data = await fetch(url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = root["list"] as? [[String: Any]] else {
                continue
            }
            for item in list {
                guard let id = item["id"] as? Int, let name = item["name"] as? String else { continue }
                let nameCN = item["name_cn"] as? String ?? ""
                let titleKeys = [name, nameCN].map(Self.matchTitleKey).filter { !$0.isEmpty }
                guard !titleKeys.isEmpty, titleKeys.contains(where: { candidateKeys.contains($0) }) else { continue }
                if let year, let airDate = item["air_date"] as? String, airDate.count >= 4,
                   let subjectYear = Int(airDate.prefix(4)), subjectYear >= 1900,
                   abs(subjectYear - year) > 1 {
                    continue
                }
                let images = item["images"] as? [String: Any]
                let poster = (images?["large"] as? String) ?? (images?["common"] as? String)
                return BangumiSubject(
                    id: id,
                    name: name,
                    nameCN: item["name_cn"] as? String,
                    summary: item["summary"] as? String,
                    posterURL: poster
                )
            }
        }
        return nil
    }

    /// Title comparison key: traditional→simplified Chinese, lowercased,
    /// 4-digit years and punctuation/whitespace removed.
    static func matchTitleKey(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hant-Hans" as CFString, false)
        let withoutYear = (mutable as String).replacingOccurrences(
            of: #"(19|20)\d{2}"#, with: "", options: .regularExpression
        )
        return normalizeTitle(withoutYear)
    }

    private func bangumiEpisodes(subjectID: Int) async -> [Int: BangumiEpisode] {
        guard let url = URL(string: "https://api.bgm.tv/v0/episodes?subject_id=\(subjectID)&type=0&limit=200"),
              let data = await fetch(url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            return [:]
        }
        var result: [Int: BangumiEpisode] = [:]
        for item in list {
            let sortValue = (item["sort"] as? Double) ?? (item["sort"] as? Int).map(Double.init)
            guard let sortValue, let name = item["name"] as? String else { continue }
            let number = Int(sortValue)
            guard number > 0 else { continue }
            result[number] = BangumiEpisode(
                sort: number,
                name: name,
                nameCN: item["name_cn"] as? String,
                desc: item["desc"] as? String
            )
        }
        return result
    }

    private static func isChineseText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let scalars = text.unicodeScalars
        var han = 0
        var kana = 0
        for scalar in scalars {
            if (0x4E00...0x9FFF).contains(scalar.value) { han += 1 }
            if (0x3040...0x30FF).contains(scalar.value) { kana += 1 }
        }
        return han >= 12 && Double(kana) / Double(max(1, scalars.count)) < 0.18
    }

    /// Any Han characters and no kana: a Chinese title, however short.
    static func containsHanCharacters(_ text: String) -> Bool {
        var han = false
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) { han = true }
            if (0x3040...0x30FF).contains(scalar.value) { return false }
        }
        return han
    }

    // MARK: - TVmaze

    private struct TVmazeShow: Decodable {
        var id: Int
        var name: String
        var type: String?
        var premiered: String?
        var summary: String?
        var image: Image?
        var rating: Rating?
        var externals: Externals?
        struct Image: Decodable { var original: String? }
        struct Rating: Decodable { var average: Double? }
        struct Externals: Decodable { var imdb: String? }
    }

    private struct TVmazeEpisode: Decodable {
        var name: String
        var season: Int
        var number: Int?
        var summary: String?
        var image: TVmazeShow.Image?
    }

    private struct TVmazeSearchResult: Decodable {
        var show: TVmazeShow
    }

    private func tvmazeSearch(_ query: String) async -> [TVmazeShow] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.tvmaze.com/search/shows?q=\(encoded)"),
              let data = await fetch(url),
              let results = try? JSONDecoder().decode([TVmazeSearchResult].self, from: data) else {
            return []
        }
        return results.map(\.show)
    }

    private func tvmazeEpisodes(showID: Int, season: Int) async -> [DirectoryEpisodeMetadata] {
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showID)/episodes?specials=1"),
              let data = await fetch(url),
              let episodes = try? JSONDecoder().decode([TVmazeEpisode].self, from: data) else {
            return []
        }
        return episodes.compactMap { episode in
            guard episode.season == season, let number = episode.number else { return nil }
            return DirectoryEpisodeMetadata(
                season: episode.season,
                number: number,
                title: episode.name,
                overview: Self.stripHTML(episode.summary),
                stillURL: episode.image?.original,
                runtime: 0,
                rating: nil,
                titleLanguage: "en",
                overviewLanguage: episode.summary == nil ? nil : "en"
            )
        }.sorted { $0.number < $1.number }
    }

    // MARK: - Wikipedia / Wikidata

    private struct WikipediaSummary {
        var title: String
        var extract: String?
        var description: String?
        var thumbnail: String?
        var wikibaseItem: String?
        var year: Int?
        var language: String
    }

    private func wikipediaSummary(queries: [String], preferredLanguages: [String]) async -> WikipediaSummary? {
        for language in preferredLanguages {
            for query in queries {
                if let summary = await lookupSummary(query: query, language: language) { return summary }
            }
        }
        return nil
    }

    private func lookupSummary(query: String, language: String) async -> WikipediaSummary? {
        let key = "\(language)|\(query)"
        if let cached = wikiCache[key] { return cached }
        let failuresBefore = failureMarker
        if let summary = await searchWikipedia(query: query, language: language) {
            wikiCache[key] = summary
            return summary
        }
        // Only a real "nothing found" is remembered, never an outage.
        if failureMarker == failuresBefore { wikiCache[key] = WikipediaSummary?.none }
        return nil
    }

    private func searchWikipedia(query: String, language: String) async -> WikipediaSummary? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchURL = URL(string: "https://\(language).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(encoded)&format=json&srlimit=4"),
              let data = await fetch(searchURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObject = object["query"] as? [String: Any],
              let results = queryObject["search"] as? [[String: Any]] else {
            return nil
        }
        for result in results {
            guard let title = result["title"] as? String else { continue }
            guard let summary = await pageSummary(title: title, language: language) else { continue }
            guard Self.wikipediaTitleMatches(query: query, title: summary.title, extract: summary.extract) else { continue }
            return summary
        }
        return nil
    }

    /// Strips trailing disambiguation parentheses like "(2016年电影)" before
    /// normalizing, so "你的名字。(2016年电影)" keys to "你的名字".
    static func bareTitleKey(_ text: String) -> String {
        var cleaned = text
        for _ in 0..<4 {
            let next = cleaned.replacingOccurrences(
                of: #"\s*[\(（【\[][^\)）】\]]*[\)）】\]]\s*$"#, with: "", options: .regularExpression
            )
            if next == cleaned { break }
            cleaned = next
        }
        return matchTitleKey(cleaned)
    }

    /// Short CJK titles like "你的名字" must equal the article title; substring
    /// or lead-paragraph matches wrongly pick longer titles that merely contain
    /// them ("请以你的名字呼唤我"). Long titles may match a title prefix or lead.
    static func wikipediaTitleMatches(query: String, title: String, extract: String?) -> Bool {
        let coreKey = searchCoreKey(query)
        if coreKey.isEmpty { return true }
        let titleKey = bareTitleKey(title)
        if titleKey == coreKey { return true }
        guard coreKey.count >= 8 else { return false }
        if titleKey.hasPrefix(coreKey) { return true }
        return extract.map { matchTitleKey($0).contains(coreKey) } ?? false
    }

    private static func searchCoreKey(_ query: String) -> String {
        let cleaned = query.replacingOccurrences(
            of: #"(19|20)\d{2}|\b(film|movie)\b|电影|電影"#,
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
        return matchTitleKey(cleaned)
    }

    private func pageSummary(title: String, language: String) async -> WikipediaSummary? {
        var components = URLComponents(string: "https://\(language).wikipedia.org/w/api.php")!
        var items = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "prop", value: "extracts|pageimages|pageprops"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "pithumbsize", value: "600"),
            // Movie posters on Wikipedia are usually non-free fair-use images,
            // which MediaWiki omits unless pilicense=any is requested.
            URLQueryItem(name: "pilicense", value: "any"),
            URLQueryItem(name: "titles", value: title),
            URLQueryItem(name: "format", value: "json"),
        ]
        if language == "zh" {
            items.append(URLQueryItem(name: "variant", value: languageVariant))
            items.append(URLQueryItem(name: "converttitles", value: "1"))
        }
        components.queryItems = items
        guard let url = components.url,
              let data = await fetch(url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any],
              let page = pages.values.first as? [String: Any],
              page["missing"] == nil else {
            return nil
        }
        let extract = page["extract"] as? String
        let pageTitle = page["title"] as? String ?? title
        let thumbnail = (page["thumbnail"] as? [String: Any])?["source"] as? String
        let pageprops = page["pageprops"] as? [String: Any]
        let wikibase = pageprops?["wikibase_item"] as? String
        let year = (extract ?? "").range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression)
            .flatMap { Int((extract ?? "")[$0]) }
        var resolvedTitle = self.language.localizedTitle(pageTitle)
        if self.language.isChinese, let extract,
           let range = extract.range(of: #"《[^》]+》"#, options: .regularExpression) {
            resolvedTitle = String(extract[range]).trimmingCharacters(in: CharacterSet(charactersIn: "《》"))
        }
        return WikipediaSummary(
            title: resolvedTitle,
            extract: extract,
            description: nil,
            thumbnail: thumbnail,
            wikibaseItem: wikibase,
            year: year,
            language: language
        )
    }

    private var languageVariant: String {
        language.isTraditionalChinese ? "zh-hant" : "zh-hans"
    }

    private func wikidataVerifyMovie(_ entityID: String?, year: Int?) async -> (isFilm: Bool, year: Int?, sitelinks: [String: String]) {
        guard let entityID,
              let url = URL(string: "https://www.wikidata.org/wiki/Special:EntityData/\(entityID).json"),
              let data = await fetch(url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entities = root["entities"] as? [String: Any],
              let entity = entities[entityID] as? [String: Any],
              let claims = entity["claims"] as? [String: Any] else {
            return (false, nil, [:])
        }
        let filmTypes: Set<String> = ["Q11424", "Q202866", "Q506240", "Q93204", "Q24869", "Q29168811"]
        var isFilm = false
        if let instances = claims["P31"] as? [[String: Any]] {
            for claim in instances {
                if let main = claim["mainsnak"] as? [String: Any],
                   let value = main["datavalue"] as? [String: Any],
                   let inner = value["value"] as? [String: Any],
                   let id = inner["id"] as? String, filmTypes.contains(id) {
                    isFilm = true
                }
            }
        }
        var publishedYear: Int?
        if let dates = claims["P577"] as? [[String: Any]] {
            for claim in dates {
                if let main = claim["mainsnak"] as? [String: Any],
                   let value = main["datavalue"] as? [String: Any],
                   let inner = value["value"] as? [String: Any],
                   let time = inner["time"] as? String {
                    publishedYear = Int(time.dropFirst().prefix(4))
                    break
                }
            }
        }
        var sitelinks: [String: String] = [:]
        if let links = entity["sitelinks"] as? [String: Any] {
            for (key, value) in links where key.hasSuffix("wiki") {
                let lang = String(key.dropLast(4))
                guard !lang.contains("_"), let title = (value as? [String: Any])?["title"] as? String else { continue }
                sitelinks[lang] = title
            }
        }
        return (isFilm, publishedYear, sitelinks)
    }

    private static func looksLikeFilm(_ summary: WikipediaSummary) -> Bool {
        let text = "\(summary.description ?? "") \(summary.extract ?? "")".lowercased()
        return text.contains("film") || text.contains("电影") || text.contains("影片")
    }

    private static func stripHTML(_ html: String?) -> String? {
        guard let html else { return nil }
        let text = html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

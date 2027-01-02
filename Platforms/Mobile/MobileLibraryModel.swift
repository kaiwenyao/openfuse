import AVFoundation
import Foundation
import OpenFuseData

struct MobilePlaybackItem: Identifiable, Hashable {
    var id: String { url.absoluteString + "|\(isTranscoded)" }
    var url: URL
    var title: String
    var subtitle: String?
    var fingerprint: MediaFingerprint
    var resumePosition: TimeInterval?
    var sourceKind: String
    var sourceID: String
    var remotePath: String?
    var remoteURL: String?
    var httpHeaders: [String: String] = [:]
    var sidecarSubtitles: [SubtitleTrack] = []
    var serverAudioLabel: String?
    var serverSubtitleLabel: String?
    var workID: String?
    var episodeID: String?
    var seasonNumber: Int = 0
    var episodeNumber: Int = 0
    var versionLabel: String?
    var isTranscoded: Bool = false

    /// Containers or subtitle formats AVPlayer cannot handle are played by libmpv.
    var requiresMPV: Bool {
        if ProcessInfo.processInfo.environment["OPENFUSE_FORCE_MPV"] == "1" { return true }
        let preferred = UserDefaults.standard.string(forKey: "openfuse.playbackEngine") ?? "auto"
        return MobileLibraryPolicy.requiresMPV(
            url: url, sidecarSubtitles: sidecarSubtitles, preferredEngine: preferred
        )
    }
}

private struct DirectoryMatch: Codable {
    var title: String
    var year: Int?
}

@MainActor
final class MobileLibraryModel: ObservableObject {
    @Published var works: [LibraryWork] = []
    @Published var groups: [LibraryGroup] = []
    @Published var recent: [PlaybackRecord] = []
    @Published var recordsByKey: [String: PlaybackRecord] = [:]
    @Published var overrides: [String: LibraryOverride] = [:]
    @Published var status: String?
    @Published var metadataStatus: String?
    @Published var metadataFraction: Double?
    @Published var isWorking = false
    @Published var scanProgressText: String?
    @Published var isPlayerPresented = false
    @Published var webdavSources: [WebDAVSource] = []
    @Published var jellyfinSources: [JellyfinSource] = []
    @Published var browserPlayback: MobilePlaybackItem?
    var acceptanceContext: [String: String] = [:]

    let supportDirectory: URL
    let autoplaySample = ProcessInfo.processInfo.arguments.contains("--autoplay-sample")
        || ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] == "1"
    let libraryStore: LibraryStore
    let playbackStore: PlaybackStore
    private let sourceStore: SourceStore
    private let jellyfinStore: JellyfinSourceStore
    private let overrideStore: LibraryOverrideStore
    private let indexStore: SourceIndexStore
    private var ephemeralPasswords: [String: String] = [:]
    private var ephemeralTokens: [String: String] = [:]
    private var rawWorks: [LibraryWork] = []
    private var metadataServiceInstance: RemoteMetadataService?
    private var directoryMetadataCache: [String: DirectoryMetadata] = [:]
    private var directoryMatches: [String: DirectoryMatch] = [:]
    private var metadataTask: Task<Void, Never>?
    private var activeScanToken: ScanCancellationToken?
    private var cachedEpisodesByWork: [String: [LibraryEpisode]] = [:]
    private var cachedVersionsByItem: [String: [LibraryVersion]] = [:]
    private var cachedMergedByGroupKey: [String: [MergedLibraryEpisode]] = [:]

    private static let directoryMatchesKey = "openfuse.mobile.directoryMatches"

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        supportDirectory = base.appendingPathComponent("OpenFuse", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            libraryStore = try LibraryStore(directory: supportDirectory)
            playbackStore = try PlaybackStore(directory: supportDirectory)
            sourceStore = try SourceStore(directory: supportDirectory)
            jellyfinStore = try JellyfinSourceStore(directory: supportDirectory)
            overrideStore = try LibraryOverrideStore(directory: supportDirectory)
            indexStore = SourceIndexStore(directory: supportDirectory.appendingPathComponent("SourceIndex", isDirectory: true))
        } catch {
            fatalError("OpenFuse mobile store init failed: \(error)")
        }
        webdavSources = sourceStore.sources
        jellyfinSources = jellyfinStore.sources
        if let data = UserDefaults.standard.data(forKey: Self.directoryMatchesKey),
           let decoded = try? JSONDecoder().decode([String: DirectoryMatch].self, from: data) {
            directoryMatches = decoded
        }
        if autoplaySample || ProcessInfo.processInfo.environment["OPENFUSE_SEED_SAMPLE"] == "1" {
            seedBundledSampleIfNeeded()
        }
        reload()
        // Remove legacy rows whose baseURL lacks an http(s) scheme: those cannot
        // produce valid requests and would fail every browse attempt.
        for source in sourceStore.sources where (source.baseURL.scheme ?? "").lowercased() != "http" && (source.baseURL.scheme ?? "").lowercased() != "https" {
            removeWebDAV(source)
        }
    }

    var countsText: String {
        "\(groups.count) 个作品 · \(works.reduce(0) { $0 + $1.episodeCount }) 集"
    }

    var sourceLabelForEmptyState: String {
        webdavSources.isEmpty && jellyfinSources.isEmpty ? "添加 WebDAV、Jellyfin 或 Emby 来源" : "扫描来源以整理媒体库"
    }

    func reload() {
        cachedEpisodesByWork.removeAll()
        cachedVersionsByItem.removeAll()
        cachedMergedByGroupKey.removeAll()
        do {
            rawWorks = try libraryStore.works()
            overrides = overrideStore.all
            let metadata = (try? libraryStore.workMetadata(language: MetadataLanguage.current().identifier)) ?? [:]
            works = rawWorks.map { work -> LibraryWork in
                let localized = metadata[work.id].map(work.applying) ?? work
                return overrides[work.id]?.apply(to: localized) ?? localized
            }
            groups = MobileLibraryPolicy.groups(works: rawWorks, overrides: overrides, metadata: metadata)
            refreshRecords()
        } catch {
            status = "读取媒体库失败：\(error.localizedDescription)"
        }
    }

    private func refreshRecords() {
        let records = playbackStore.allRecords()
        recordsByKey = Dictionary(records.map { ($0.mediaPath, $0) }, uniquingKeysWith: { $1 })
        recent = records.filter { !$0.isFinished && ResumePolicy.resumePosition(for: $0) != nil }
    }

    // MARK: - Library reads and grouping

    func work(forID id: String) -> LibraryWork? {
        works.first { $0.id == id } ?? rawWorks.first { $0.id == id }
    }

    func group(containing workID: String) -> LibraryGroup? {
        groups.first { group in group.works.contains { $0.id == workID } }
            ?? groups.first { $0.key == workID }
    }

    func group(for work: LibraryWork) -> LibraryGroup? {
        group(containing: work.id)
    }

    func episodes(for workID: String) -> [LibraryEpisode] {
        if let cached = cachedEpisodesByWork[workID] { return cached }
        let language = MetadataLanguage.current().identifier
        let metadata = (try? libraryStore.episodeMetadata(workID: workID, language: language)) ?? [:]
        let result = ((try? libraryStore.episodes(workID: workID)) ?? []).map { episode in
            (metadata[episode.id].map(episode.applying) ?? episode).applyingFilmOverride(overrides)
        }
        cachedEpisodesByWork[workID] = result
        return result
    }

    func seasons(for workID: String) -> [LibrarySeason] {
        (try? libraryStore.seasons(workID: workID)) ?? []
    }

    func versions(itemID: String) -> [LibraryVersion] {
        if let cached = cachedVersionsByItem[itemID] { return cached }
        let result = (try? libraryStore.versions(itemID: itemID)) ?? []
        cachedVersionsByItem[itemID] = result
        return result
    }

    func mergedEpisodes(for group: LibraryGroup) -> [MergedLibraryEpisode] {
        if let cached = cachedMergedByGroupKey[group.key] { return cached }
        let result = (try? LibraryAggregation.mergedEpisodes(
            group: group, store: libraryStore,
            metadataLanguage: MetadataLanguage.current().identifier,
            overrides: overrides
        )) ?? []
        cachedMergedByGroupKey[group.key] = result
        return result
    }

    private func record(for episode: LibraryEpisode, versions: [LibraryVersion]? = nil) -> PlaybackRecord? {
        for version in versions ?? self.versions(itemID: episode.id) {
            if let key = resumeKey(for: version, work: nil, episode: episode),
               let found = recordsByKey[key] { return found }
        }
        if let file = episode.fileURL {
            let path = URL(string: file)?.path ?? file
            if let found = recordsByKey[path] { return found }
        }
        if let remote = episode.remotePath {
            let keyKind = (episode.sourceKind == "jellyfin" || episode.sourceKind == "emby") ? "jellyfin" : episode.sourceKind
            let prefix = episode.sourceKind == "webdav"
                ? "webdav://\(episode.sourceID)/\(remote)"
                : "\(keyKind)://\(episode.sourceID)/\(episode.serverID ?? remote)/"
            if let found = recordsByKey.values.filter({ $0.mediaPath.hasPrefix(prefix) }).max(by: { $0.lastPlayedAt < $1.lastPlayedAt }) {
                return found
            }
        }
        return nil
    }

    private func resumeKey(for version: LibraryVersion, work: LibraryWork?, episode: LibraryEpisode) -> String? {
        let kind = version.sourceKind
        if let file = version.fileURL {
            let rawPath = URL(string: file)?.path ?? file
            return URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
        }
        if kind == "webdav", let path = version.remotePath ?? episode.remotePath {
            return "webdav://\(version.sourceID)/\(path)"
        }
        if kind == "jellyfin" || kind == "emby" {
            let itemID = episode.serverID ?? version.remotePath ?? episode.remotePath ?? ""
            let media = version.mediaSourceID ?? ""
            return "jellyfin://\(version.sourceID)/\(itemID)/\(media)"
        }
        return nil
    }

    func record(for episode: MergedLibraryEpisode) -> PlaybackRecord? {
        episode.versions.compactMap { record(for: $0.episode, versions: [$0.version].compactMap { $0 }) }.max {
            $0.lastPlayedAt < $1.lastPlayedAt
        } ?? episode.versions.compactMap { record(for: $0.episode) }.max { $0.lastPlayedAt < $1.lastPlayedAt }
    }

    func watchState(for group: LibraryGroup) -> MobileWatchState {
        let merged = mergedEpisodes(for: group)
        if !merged.isEmpty {
            return MobileLibraryPolicy.watchState(records: merged.map { record(for: $0) })
        }
        return MobileLibraryPolicy.watchState(records: group.works.flatMap { episodes(for: $0.id) }.map { record(for: $0) })
    }

    func resolutionHeight(for group: LibraryGroup) -> Int? {
        MobileLibraryPolicy.resolutionHeight(
            group.works.flatMap { episodes(for: $0.id) }.flatMap { versions(itemID: $0.id).map(\.resolution) }
        )
    }

    func resumePosition(for work: LibraryWork) -> TimeInterval? {
        guard let episode = episodes(for: work.id).first else { return nil }
        return record(for: episode).flatMap(ResumePolicy.resumePosition(for:))
    }

    func progress(for work: LibraryWork) -> Double? {
        guard let episode = episodes(for: work.id).first, let record = record(for: episode), record.duration > 0 else { return nil }
        return record.isFinished ? 1 : min(max(record.position / record.duration, 0), 1)
    }

    func progress(for episode: LibraryEpisode) -> Double? {
        guard let record = record(for: episode), record.duration > 0 else { return nil }
        return record.isFinished ? 1 : min(max(record.position / record.duration, 0), 1)
    }

    func progress(for merged: MergedLibraryEpisode) -> Double? {
        guard let record = record(for: merged), record.duration > 0 else { return nil }
        return record.isFinished ? 1 : min(max(record.position / record.duration, 0), 1)
    }

    /// Most recently played unfinished episode in the group, falling back to the first episode.
    func continuePlaybackItem(for group: LibraryGroup) async -> MobilePlaybackItem? {
        let merged = mergedEpisodes(for: group)
        if let latest = merged.compactMap({ mergedEpisode -> (MergedLibraryVersion, PlaybackRecord)? in
            guard let record = record(for: mergedEpisode),
                  ResumePolicy.resumePosition(for: record) != nil else { return nil }
            return (mergedEpisode.versions.first!, record)
        }).max(by: { $0.1.lastPlayedAt < $1.1.lastPlayedAt }) {
            let chosen = latest.0
            var version = chosen.version
            if version == nil {
                version = versions(itemID: chosen.episode.id).first
            }
            if let item = await playbackItem(
                work: chosen.work, episode: chosen.episode, version: version, versionLabel: chosen.label
            ) { return item }
        }
        let primary = group.primary
        return await playbackItemAsync(for: primary, episode: episodes(for: primary.id).first)
    }

    func removePlaybackRecord(_ record: PlaybackRecord) {
        playbackStore.remove(path: record.mediaPath)
        refreshRecords()
    }

    // MARK: - Overrides

    func setOverride(workID: String, title: String?, year: Int?, overview: String?, poster: String?) {
        let existing = overrides[workID]
        func clean(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        func posterRef(_ value: String?) -> String? {
            guard let value = clean(value) else { return nil }
            if value.hasPrefix("file:") || value.hasPrefix("remote:") || value.hasPrefix("jellyfin:") { return value }
            if value.hasPrefix("http://") || value.hasPrefix("https://") { return PosterRef.remote(value) }
            if FileManager.default.fileExists(atPath: value) { return PosterRef.file(value) }
            return nil
        }
        let entry = LibraryOverride(
            workID: workID,
            title: clean(title),
            year: year,
            overview: clean(overview),
            poster: posterRef(poster),
            mergeGroupID: existing?.mergeGroupID
        )
        do {
            if entry.title == nil, entry.year == nil, entry.overview == nil, entry.poster == nil, entry.mergeGroupID == nil {
                try overrideStore.remove(workID: workID)
            } else {
                try overrideStore.upsert(entry)
            }
            reload()
        } catch { status = "保存修改失败：\(error.localizedDescription)" }
    }

    func clearOverride(workID: String) {
        try? overrideStore.remove(workID: workID)
        reload()
    }

    func mergeWork(_ work: LibraryWork, into target: LibraryWork) {
        guard work.kind == target.kind else {
            status = "只能合并同类型作品（电影合并电影、剧集合并剧集）"
            return
        }
        let targetKey = overrides[target.id]?.mergeGroupID ?? target.mergeKey
        upsertMergeGroup(workID: work.id, key: targetKey == work.mergeKey ? nil : targetKey)
    }

    func splitWork(_ work: LibraryWork) {
        upsertMergeGroup(workID: work.id, key: "split:\(work.id)")
    }

    func resetGrouping(_ work: LibraryWork) {
        upsertMergeGroup(workID: work.id, key: nil)
    }

    private func upsertMergeGroup(workID: String, key: String?) {
        let old = overrides[workID]
        let entry = LibraryOverride(
            workID: workID, title: old?.title, year: old?.year, overview: old?.overview,
            poster: old?.poster, mergeGroupID: key
        )
        try? overrideStore.upsert(entry)
        reload()
    }

    // MARK: - Playback construction

    func playbackItem(for work: LibraryWork) -> MobilePlaybackItem? {
        guard let episode = episodes(for: work.id).first else { return nil }
        return syncPlaybackItem(work: work, episode: episode, version: versions(itemID: episode.id).first)
    }

    func playbackItem(work: LibraryWork, episode: LibraryEpisode) -> MobilePlaybackItem? {
        syncPlaybackItem(work: work, episode: episode, version: versions(itemID: episode.id).first)
    }

    private func syncPlaybackItem(
        work: LibraryWork, episode: LibraryEpisode, version: LibraryVersion?, versionLabel: String? = nil
    ) -> MobilePlaybackItem? {
        let kind = version?.sourceKind ?? episode.sourceKind
        let sourceID = version?.sourceID ?? episode.sourceID
        if let file = version?.fileURL ?? episode.fileURL {
            let url = URL(string: file) ?? URL(fileURLWithPath: file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let fingerprint = (try? MediaFingerprint(url: url)) ?? MediaFingerprint(path: url.path, fileSize: 0, modifiedAt: nil)
            let record = playbackStore.record(forPath: fingerprint.resumeKey)
            return MobilePlaybackItem(
                url: url, title: work.title, subtitle: episode.episodeLabel ?? episode.title,
                fingerprint: fingerprint, resumePosition: record.flatMap(ResumePolicy.resumePosition(for:)),
                sourceKind: kind, sourceID: sourceID, remotePath: episode.remotePath,
                sidecarSubtitles: SubtitleCatalog.discover(for: url), workID: work.id, episodeID: episode.id,
                seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber, versionLabel: versionLabel
            )
        }
        guard kind == "webdav", let path = version?.remotePath ?? episode.remotePath,
              let source = webdavSources.first(where: { $0.id == sourceID }),
              let password = webdavPassword(for: source) else { return nil }
        let client = WebDAVClient(source: source, password: password)
        let url = client.url(for: path)
        let key = "webdav://\(source.id)/\(path)"
        let fingerprint = MediaFingerprint(path: key, fileSize: 0, modifiedAt: nil)
        let record = playbackStore.record(forPath: key)
        let credential = Data("\(source.username):\(password)".utf8).base64EncodedString()
        return MobilePlaybackItem(
            url: url, title: work.title, subtitle: episode.episodeLabel ?? episode.title,
            fingerprint: fingerprint, resumePosition: record.flatMap(ResumePolicy.resumePosition(for:)),
            sourceKind: "webdav", sourceID: source.id, remotePath: path, remoteURL: url.absoluteString,
            httpHeaders: ["Authorization": "Basic \(credential)"], workID: work.id, episodeID: episode.id,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber, versionLabel: versionLabel
        )
    }

    func playbackItemAsync(for work: LibraryWork, episode: LibraryEpisode? = nil) async -> MobilePlaybackItem? {
        let chosen = episode ?? episodes(for: work.id).first
        guard let chosen else { return nil }
        let version = versions(itemID: chosen.id).first
        if chosen.sourceKind == "jellyfin" || chosen.sourceKind == "emby" || work.sourceKind == "jellyfin" || work.sourceKind == "emby" {
            return await jellyfinLibraryPlaybackItem(work: work, episode: chosen, version: version)
        }
        guard let base = syncPlaybackItem(work: work, episode: chosen, version: version) else { return nil }
        return await enrichWebDAVItem(base)
    }

    func playbackItem(for mergedVersion: MergedLibraryVersion) async -> MobilePlaybackItem? {
        await playbackItem(
            work: mergedVersion.work, episode: mergedVersion.episode, version: mergedVersion.version,
            versionLabel: mergedVersion.label
        )
    }

    func playbackItem(work: LibraryWork, episode: LibraryEpisode, version: LibraryVersion?, versionLabel: String? = nil) async -> MobilePlaybackItem? {
        guard let version else { return await playbackItemAsync(for: work, episode: episode) }
        if version.sourceKind == "jellyfin" || version.sourceKind == "emby" {
            return await jellyfinLibraryPlaybackItem(work: work, episode: episode, version: version, versionLabel: versionLabel)
        }
        guard let base = syncPlaybackItem(work: work, episode: episode, version: version, versionLabel: versionLabel) else { return nil }
        return await enrichWebDAVItem(base)
    }

    private func jellyfinLibraryPlaybackItem(
        work: LibraryWork, episode: LibraryEpisode, version: LibraryVersion?, versionLabel: String? = nil
    ) async -> MobilePlaybackItem? {
        guard let source = jellyfinSources.first(where: { $0.id == episode.sourceID }),
              let itemID = episode.serverID ?? episode.remotePath else { return nil }
        return await jellyfinPlaybackItem(
            source: source, itemID: itemID, title: work.title,
            subtitle: episode.episodeLabel ?? episode.title, workID: work.id, episodeID: episode.id,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber,
            preferredMediaSourceID: version?.mediaSourceID, versionLabel: versionLabel
        )
    }

    private func enrichWebDAVItem(_ item: MobilePlaybackItem) async -> MobilePlaybackItem {
        guard item.sourceKind == "webdav", let remotePath = item.remotePath,
              let source = webdavSources.first(where: { $0.id == item.sourceID }),
              let password = webdavPassword(for: source) else { return item }
        let client = WebDAVClient(source: source, password: password)
        let directory = (remotePath as NSString).deletingLastPathComponent
        var enriched = item
        if let siblings = try? await client.list(path: directory) {
            let video = RemoteEntry(path: remotePath, name: (remotePath as NSString).lastPathComponent, url: item.url, isDirectory: false)
            enriched.sidecarSubtitles = await cacheRemoteSubtitles(client: client, video: video, siblings: siblings)
        }
        return enriched
    }

    /// Jellyfin / Emby playback from either a library episode or a direct server browse item.
    func jellyfinPlaybackItem(
        source: JellyfinSource,
        itemID: String,
        title: String,
        subtitle: String?,
        workID: String? = nil,
        episodeID: String? = nil,
        seasonNumber: Int = 0,
        episodeNumber: Int = 0,
        preferredMediaSourceID: String? = nil,
        versionLabel: String? = nil,
        forceHLS: Bool = false
    ) async -> MobilePlaybackItem? {
        guard let token = jellyfinToken(for: source) else {
            status = "缺少 \(source.name) 的登录凭据，请重新登录"
            return nil
        }
        let client = JellyfinClient(source: source, token: token)
        guard let info = try? await client.playbackInfo(itemID: itemID), !info.mediaSources.isEmpty else {
            status = "\(title) 没有可播放媒体源"
            return nil
        }
        let media: JellyfinMediaSource
        if let preferredMediaSourceID, let found = info.mediaSources.first(where: { $0.id == preferredMediaSourceID }) {
            media = found
        } else {
            media = info.mediaSources[0]
        }
        let container = (media.container ?? "").lowercased()
        let containers = Set(container.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let mp4Container = !containers.isDisjoint(with: ["mp4", "m4v", "mov"])
        // libmpv plays MKV directly (embedded ASS / HEVC / E-AC-3), so HLS is an
        // explicit fallback rather than the default quality ceiling.
        let useHLS = forceHLS || (ProcessInfo.processInfo.environment["OPENFUSE_FORCE_MPV"] != "1" && UserDefaults.standard.string(forKey: "openfuse.jellyfinMode") == "transcode")
        let url: URL?
        var headers: [String: String] = [
            "X-Emby-Token": token,
            "Authorization": "MediaBrowser Token=\"\(token)\"",
        ]
        if !useHLS, let stream = client.streamURL(itemID: itemID, mediaSource: media),
           var components = URLComponents(url: stream, resolvingAgainstBaseURL: false) {
            var query = components.queryItems ?? []
            query.append(URLQueryItem(name: "api_key", value: token))
            components.queryItems = query
            url = components.url
            if !mp4Container {
                // mpv receives headers itself; AVPlayer only handles HLS or MP4.
                headers = [
                    "X-Emby-Token": token,
                    "Authorization": "MediaBrowser Token=\"\(token)\"",
                ]
            }
        } else {
            url = client.hlsURL(itemID: itemID, mediaSourceID: media.id, token: token)
                ?? client.streamURL(itemID: itemID, mediaSource: media)
        }
        guard let url else { return nil }

        let cache = supportDirectory.appendingPathComponent("SubtitleCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let externalStreams = (media.mediaStreams ?? []).enumerated().filter { $0.element.type == "Subtitle" && $0.element.isExternal == true }
        let sidecarResults: [(Int, SubtitleTrack)] = await withTaskGroup(of: (Int, SubtitleTrack?).self) { group in
            for (order, entry) in externalStreams {
                group.addTask {
                    let stream = entry
                    let codec = (stream.codec ?? "ass").lowercased()
                    let delivery = stream.deliveryURL
                        ?? "/Videos/\(itemID)/\(media.id)/Subtitles/\(stream.index)/Stream.\(codec)"
                    guard var components = URLComponents(
                        url: URL(string: delivery, relativeTo: source.normalizedBaseURL)?.absoluteURL ?? source.normalizedBaseURL,
                        resolvingAgainstBaseURL: false
                    ) else { return (order, nil) }
                    var query = components.queryItems ?? []
                    query.append(URLQueryItem(name: "api_key", value: token))
                    components.queryItems = query
                    guard let remote = components.url else { return (order, nil) }
                    var request = URLRequest(url: remote)
                    request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
                    request.setValue("MediaBrowser Token=\"\(token)\"", forHTTPHeaderField: "Authorization")
                    guard let (data, _) = try? await URLSession.shared.data(for: request), !data.isEmpty else { return (order, nil) }
                    let suffix = codec.isEmpty ? "srt" : codec
                    let target = cache.appendingPathComponent(LibraryID.hash("\(itemID)|subtitle|\(stream.index)") + "." + suffix)
                    try? data.write(to: target, options: .atomic)
                    let track = SubtitleTrack(
                        id: "jellyfin-ext:\(itemID):\(stream.index)",
                        displayName: SubtitleLabel.make(
                            language: LanguageTag.normalizeISO(stream.language),
                            format: SubtitleFormat(fileExtension: suffix), forced: stream.isForced ?? false, includeFormat: true
                        ),
                        language: LanguageTag.normalizeISO(stream.language),
                        format: SubtitleFormat(fileExtension: suffix), source: .downloaded, url: target
                    )
                    return (order, track)
                }
            }
            var collected: [(Int, SubtitleTrack)] = []
            for await (order, track) in group {
                if let track { collected.append((order, track)) }
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        let sidecars = sidecarResults.map(\.1)

        let key = "jellyfin://\(source.id)/\(itemID)/\(media.id)"
        let fingerprint = MediaFingerprint(path: key, fileSize: 0, modifiedAt: nil)
        let localRecord = playbackStore.record(forPath: key)
        var serverResume: TimeInterval?
        if localRecord == nil || forceHLS, let detail = try? await client.item(id: itemID),
           let ticks = detail.userData?.playbackPositionTicks, ticks > 0 {
            serverResume = Double(ticks) / 10_000_000
        }
        // ResumeMerge.startPosition(local: nil, ...) also validates server positions.
        let resume = localRecord.flatMap(ResumePolicy.resumePosition(for:)) ?? serverResume
        let audioStream = media.mediaStreams?.first(where: { $0.type == "Audio" && $0.isDefault == true })
            ?? media.mediaStreams?.first(where: { $0.type == "Audio" })
        let audioLabel = audioStream.map { stream in
            let base = stream.displayTitle ?? "\(stream.codec?.uppercased() ?? "AUDIO") \(stream.channels ?? 2)ch"
            return useHLS ? base + "（转码）" : base
        }
        let subtitleStream = media.mediaStreams?.first(where: { $0.type == "Subtitle" && $0.isDefault == true })
            ?? media.mediaStreams?.first(where: { $0.type == "Subtitle" })
        let videoStream = media.mediaStreams?.first(where: { $0.type == "Video" })
        let resolutionLabel: String? = {
            if let height = videoStream?.height, height >= 2000 { return "4K" }
            if let height = videoStream?.height, height >= 1000 { return "\(height)p" }
            return nil
        }()
        let mediaLabel = versionLabel ?? "\(LibraryAggregation.sourceLabel(source.kind)) · \((media.container ?? "MP4").uppercased())\(resolutionLabel.map { " · \($0)" } ?? "")"
        return MobilePlaybackItem(
            url: url, title: title, subtitle: subtitle, fingerprint: fingerprint, resumePosition: resume,
            sourceKind: source.kind, sourceID: source.id, remotePath: "\(itemID)|\(media.id)",
            remoteURL: url.absoluteString, httpHeaders: headers, sidecarSubtitles: sidecars,
            serverAudioLabel: audioLabel, serverSubtitleLabel: subtitleStream?.displayTitle,
            workID: workID, episodeID: episodeID, seasonNumber: seasonNumber, episodeNumber: episodeNumber,
            versionLabel: mediaLabel, isTranscoded: useHLS
        )
    }

    func remotePlaybackItem(for work: LibraryWork, episode: LibraryEpisode? = nil) async -> MobilePlaybackItem? {
        await playbackItemAsync(for: work, episode: episode)
    }

    func remotePlaybackItem(
        source: WebDAVSource, entry: RemoteEntry, siblings: [RemoteEntry],
        titleOverride: String? = nil, subtitleOverride: String? = nil
    ) async -> MobilePlaybackItem? {
        guard entry.isPlayableVideo else { return nil }
        guard let password = webdavPassword(for: source) else {
            status = "缺少 \(source.name) 的密码，请更新密码"
            return nil
        }
        let client = WebDAVClient(source: source, password: password)
        let url = client.url(for: entry.path)
        let key = "webdav://\(source.id)/\(entry.path)"
        let fingerprint = MediaFingerprint(path: key, fileSize: 0, modifiedAt: nil)
        let record = playbackStore.record(forPath: key)
        let credential = Data("\(source.username):\(password)".utf8).base64EncodedString()
        let sidecars = await cacheRemoteSubtitles(client: client, video: entry, siblings: siblings)
        return MobilePlaybackItem(
            url: url, title: titleOverride ?? entry.baseName, subtitle: subtitleOverride,
            fingerprint: fingerprint, resumePosition: record.flatMap(ResumePolicy.resumePosition(for:)),
            sourceKind: "webdav", sourceID: source.id, remotePath: entry.path, remoteURL: url.absoluteString,
            httpHeaders: ["Authorization": "Basic \(credential)"], sidecarSubtitles: sidecars
        )
    }

    private func cacheRemoteSubtitles(
        client: WebDAVClient, video: RemoteEntry, siblings: [RemoteEntry]
    ) async -> [SubtitleTrack] {
        let tracks = WebDAVClient.subtitleTracks(for: video, siblings: siblings)
        guard !tracks.isEmpty else { return [] }
        let cache = supportDirectory.appendingPathComponent("SubtitleCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        // Download sidecars concurrently; sequential ASS downloads made tapping
        // Play look unresponsive for 10+ seconds.
        let results: [(Int, SubtitleTrack)] = await withTaskGroup(of: (Int, SubtitleTrack?).self) { group in
            for (index, track) in tracks.enumerated() {
                group.addTask {
                    let remoteSubtitle = String(track.id.dropFirst("remote:".count))
                    guard let (data, _) = try? await client.fetch(path: remoteSubtitle), !data.isEmpty else {
                        return (index, nil)
                    }
                    let ext = (remoteSubtitle as NSString).pathExtension.lowercased()
                    let target = cache.appendingPathComponent(LibraryID.hash(remoteSubtitle) + "." + (ext.isEmpty ? "srt" : ext))
                    try? data.write(to: target, options: .atomic)
                    var local = track
                    local.id = "remote:" + remoteSubtitle
                    local.url = target
                    local.source = .downloaded
                    return (index, local)
                }
            }
            var collected: [(Int, SubtitleTrack)] = []
            for await (index, item) in group {
                if let item { collected.append((index, item)) }
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        return results.map(\.1)
    }

    func loadWebDAVDirectory(source: WebDAVSource, path: String) async throws -> [RemoteEntry] {
        guard let password = webdavPassword(for: source) else { throw WebDAVError.missingCredential(sourceName: source.name) }
        return try await WebDAVClient(source: source, password: password).list(path: path)
    }

    func webdavPassword(for source: WebDAVSource) -> String? {
        ephemeralPasswords[source.id] ?? CredentialStore.load(account: source.id)
    }

    func updateWebDAVPassword(_ source: WebDAVSource, password: String, remember: Bool = true) async -> Bool {
        guard !password.isEmpty else { status = "密码不能为空"; return false }
        let client = WebDAVClient(source: source, password: password)
        do {
            _ = try await client.list(path: "")
            ephemeralPasswords[source.id] = password
            var keychainOK = true
            if remember {
                do { try CredentialStore.save(password: password, account: source.id) } catch { keychainOK = false }
            }
            status = keychainOK ? "已更新 \(source.name) 的密码" : "密码已生效（钥匙串不可写，仅在本次会话保留）"
            return true
        } catch {
            status = "密码验证失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Adjacent episodes and progress

    func recordProgress(
        item: MobilePlaybackItem, duration: TimeInterval, position: TimeInterval,
        finished: Bool? = nil, audioTrackID: String? = nil, subtitleTrackID: String? = nil
    ) {
        guard duration > 0, position.isFinite else { return }
        playbackStore.update(
            fingerprint: item.fingerprint, duration: duration, position: position,
            displayTitle: item.title, audioTrackID: audioTrackID, subtitleTrackID: subtitleTrackID,
            finished: finished, sourceKind: item.sourceKind, sourceID: item.sourceID,
            remotePath: item.remotePath, remoteURL: item.remoteURL, episodeLabel: item.subtitle
        )
        refreshRecords()
    }

    func playbackRecord(for item: MobilePlaybackItem) -> PlaybackRecord? {
        playbackStore.record(forPath: item.fingerprint.resumeKey)
    }

    func makePlayer(for item: MobilePlaybackItem) -> (AVPlayer, AuthenticatedAssetLoader?) {
        let forwardBuffer = TimeInterval(PlaybackCacheConfiguration.current(isMobile: true).seconds)
        let isRemote = item.url.scheme == "http" || item.url.scheme == "https" || !item.httpHeaders.isEmpty
        if item.httpHeaders.isEmpty {
            let player = AVPlayer(url: item.url)
            if isRemote { player.currentItem?.preferredForwardBufferDuration = forwardBuffer }
            return (player, nil)
        }
        if item.url.scheme == "http" || item.url.scheme == "https" {
            let asset = AVURLAsset(url: item.url, options: ["AVURLAssetHTTPHeaderFieldsKey": item.httpHeaders])
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.preferredForwardBufferDuration = forwardBuffer
            return (AVPlayer(playerItem: playerItem), nil)
        }
        let loader = AuthenticatedAssetLoader(url: item.url, headers: item.httpHeaders)
        let playerItem = AVPlayerItem(asset: loader.makeAsset())
        playerItem.preferredForwardBufferDuration = forwardBuffer
        return (AVPlayer(playerItem: playerItem), loader)
    }

    func reportPlaybackStart(_ item: MobilePlaybackItem, position: Double) {
        guard let context = jellyfinPlaybackContext(item) else { return }
        let (client, itemID, mediaID) = context
        Task.detached { await client.reportStart(itemID: itemID, mediaSourceID: mediaID, playSessionID: nil, position: position, isPaused: false) }
    }

    func reportPlaybackProgress(_ item: MobilePlaybackItem, position: Double, isPaused: Bool) {
        guard let context = jellyfinPlaybackContext(item) else { return }
        let (client, itemID, mediaID) = context
        Task.detached { await client.reportProgress(itemID: itemID, mediaSourceID: mediaID, playSessionID: nil, position: position, isPaused: isPaused) }
    }

    func reportPlaybackStopped(_ item: MobilePlaybackItem, position: Double) {
        guard let context = jellyfinPlaybackContext(item) else { return }
        let (client, itemID, mediaID) = context
        Task.detached { await client.reportStopped(itemID: itemID, mediaSourceID: mediaID, playSessionID: nil, position: position) }
    }

    private func jellyfinPlaybackContext(_ item: MobilePlaybackItem) -> (JellyfinClient, String, String)? {
        guard item.sourceKind == "jellyfin" || item.sourceKind == "emby",
              let source = jellyfinSources.first(where: { $0.id == item.sourceID }),
              let token = jellyfinToken(for: source), let remote = item.remotePath else { return nil }
        let parts = remote.split(separator: "|", maxSplits: 1).map(String.init)
        guard !parts.isEmpty else { return nil }
        return (JellyfinClient(source: source, token: token), parts[0], parts.count > 1 ? parts[1] : parts[0])
    }

    func nextEpisodeItem(after item: MobilePlaybackItem) async -> MobilePlaybackItem? {
        await adjacentEpisodeItem(from: item, offset: 1)
    }

    func previousEpisodeItem(before item: MobilePlaybackItem) async -> MobilePlaybackItem? {
        await adjacentEpisodeItem(from: item, offset: -1)
    }

    func adjacentEpisodeItems(for item: MobilePlaybackItem) -> [MergedLibraryEpisode] {
        guard let workID = item.workID, let group = group(containing: workID) else { return [] }
        return mergedEpisodes(for: group)
    }

    private func adjacentEpisodeItem(from item: MobilePlaybackItem, offset: Int) async -> MobilePlaybackItem? {
        let list = adjacentEpisodeItems(for: item)
        guard !list.isEmpty else { return nil }
        let index = list.firstIndex(where: {
            $0.seasonNumber == item.seasonNumber && $0.episodeNumber == item.episodeNumber
        }) ?? (item.episodeNumber > 1 ? item.episodeNumber - 1 : 0)
        let targetIndex = index + offset
        guard list.indices.contains(targetIndex), let version = list[targetIndex].versions.first else { return nil }
        return await playbackItem(for: version)
    }

    // MARK: - Artwork

    func posterURL(for work: LibraryWork) -> URL? {
        if let poster = work.poster, poster.hasPrefix("http://") || poster.hasPrefix("https://") {
            return URL(string: poster)
        }
        guard let parsed = PosterRef.parse(work.poster) else { return nil }
        if parsed.kind == "remote" { return URL(string: parsed.value) }
        if parsed.kind == "file" { return URL(fileURLWithPath: parsed.value) }
        guard parsed.kind == "jellyfin" else { return nil }
        let parts = parsed.value.split(separator: "|", maxSplits: 1).map(String.init)
        guard let itemID = parts.first else { return nil }
        for source in jellyfinSources {
            if let token = jellyfinToken(for: source),
               let url = JellyfinClient(source: source, token: token).imageURL(
                   itemID: itemID, tag: parts.count > 1 ? parts[1] : nil
               ) { return url }
        }
        return nil
    }

    func episodeStillURL(episode: LibraryEpisode, work: LibraryWork) -> URL? {
        if let file = episode.fileURL {
            let path = URL(string: file)?.path ?? file
            let stem = ((path as NSString).deletingPathExtension) + "-thumb.jpg"
            if FileManager.default.fileExists(atPath: stem) { return URL(fileURLWithPath: stem) }
        }
        if let poster = episode.poster {
            if let parsed = PosterRef.parse(poster) {
                if parsed.kind == "remote", let url = URL(string: parsed.value) { return url }
                if parsed.kind == "file" { return URL(fileURLWithPath: parsed.value) }
            }
            if poster.hasPrefix("http") { return URL(string: poster) }
            if poster.hasPrefix("/") { return URL(fileURLWithPath: poster) }
        }
        if (episode.sourceKind == "jellyfin" || episode.sourceKind == "emby"),
           let serverID = episode.serverID,
           let source = jellyfinSources.first(where: { $0.id == episode.sourceID }),
           let token = jellyfinToken(for: source) {
            return JellyfinClient(source: source, token: token).imageURL(itemID: serverID, tag: nil, type: "Thumb", maxWidth: 640)
        }
        return posterURL(for: work)
    }

    // MARK: - Source management and scans

    func loadJellyfinViews(_ source: JellyfinSource) async throws -> [JellyfinItem] {
        guard let token = jellyfinToken(for: source) else { throw JellyfinError.unauthorized }
        return try await JellyfinClient(source: source, token: token).views()
    }

    func loadJellyfinItems(_ source: JellyfinSource, parentID: String?) async throws -> [JellyfinItem] {
        guard let token = jellyfinToken(for: source) else { throw JellyfinError.unauthorized }
        return try await JellyfinClient(source: source, token: token).items(parentID: parentID)
    }

    func loadJellyfinItem(_ source: JellyfinSource, id: String) async throws -> JellyfinItem {
        guard let token = jellyfinToken(for: source) else { throw JellyfinError.unauthorized }
        return try await JellyfinClient(source: source, token: token).item(id: id)
    }

    func jellyfinClient(for source: JellyfinSource) -> JellyfinClient? {
        guard let token = jellyfinToken(for: source) else { return nil }
        return JellyfinClient(source: source, token: token)
    }

    @discardableResult
    func addWebDAV(name: String, urlText: String, username: String, password: String) async -> WebDAVSource? {
        let normalizedText = WebDAVURLInput.normalized(urlText)
        guard let rawURL = URL(string: normalizedText), let scheme = rawURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            status = "服务器地址无效，请填写完整地址（例如 https://域名/dav）"
            return nil
        }
        let url = WebDAVURLInput.canonicalBaseURL(rawURL)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        isWorking = true
        defer { isWorking = false }
        let source = WebDAVSource(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (url.host ?? "WebDAV") : name,
            baseURL: url, username: cleanUser
        )
        do {
            _ = try await WebDAVClient(source: source, password: password).list(path: "")
            ephemeralPasswords[source.id] = password
            var keychainOK = true
            do { try CredentialStore.save(password: password, account: source.id) }
            catch { keychainOK = false }
            try sourceStore.upsert(source)
            webdavSources = sourceStore.sources
            status = keychainOK ? "已添加 \(source.name)，凭据已存入 Keychain" : "已添加 \(source.name)（钥匙串暂不可写，密码仅保留到本次会话结束）"
            return source
        } catch WebDAVError.unauthorized {
            status = "用户名或密码不正确（用户名已自动去空格；请点密码框右侧眼睛图标核对大小写、# & ! @ 等符号，密码不要带首尾空格）"
            return nil
        } catch {
            status = "WebDAV 连接失败：\(error.localizedDescription)（请求地址：\(source.normalizedBaseURL.absoluteString)）"
            return nil
        }
    }

    func cancelActiveScan() {
        activeScanToken?.cancel()
    }

    func scanWebDAV(_ source: WebDAVSource) async throws {
        guard let password = webdavPassword(for: source) else {
            status = "缺少 \(source.name) 的密码，请先更新密码"
            throw WebDAVError.missingCredential(sourceName: source.name)
        }
        if isWorking { return }
        isWorking = true
        scanProgressText = "正在扫描 \(source.name)…"
        let token = ScanCancellationToken()
        activeScanToken = token
        defer {
            isWorking = false
            scanProgressText = nil
            if activeScanToken === token { activeScanToken = nil }
        }
        let client = WebDAVClient(source: source, password: password)
        do {
            let scanned = try await withTaskCancellationHandler {
                try await LibraryScanner.scanWebDAV(
                    source: source, client: client,
                    posterCacheDirectory: supportDirectory.appendingPathComponent("PosterCache", isDirectory: true),
                    token: token,
                    progress: { count in
                        Task { @MainActor [weak self] in
                            self?.scanProgressText = "正在扫描 \(source.name)… 已读取 \(count) 项（点取消可停止）"
                        }
                    }
                )
            } onCancel: { token.cancel() }
            try Task.checkCancellation()
            try libraryStore.replace(source: scanned, preservingRemotePrefixes: scanned.failedPaths)
            reload()
            status = "WebDAV \(source.name)：\(scanned.works.count) 个作品" +
                (scanned.failedPaths.isEmpty ? "" : "，\(scanned.failedPaths.count) 个目录失败，已保留旧条目") +
                "（云盘根目录较慢时，下次可把地址直接填到具体影片目录）"
            // Metadata pass reuses scanned paths; never re-walks the whole cloud root right after scanning.
            startMetadataPrefetchIfNeeded(force: false)
        } catch LibraryScanError.cancelled {
            status = "WebDAV 扫描已取消，媒体库保持原样"
        } catch is CancellationError {
            status = "WebDAV 扫描已取消，媒体库保持原样"
        } catch {
            status = "WebDAV 扫描未完成：\(error.localizedDescription)。云挂载目录可能较慢，可把来源地址指到具体剧集目录或先按目录浏览播放。"
            throw error
        }
    }

    @discardableResult
    func addJellyfin(name: String, urlText: String, username: String, password: String, serverKind: String? = nil) async -> Bool {
        guard let url = URL(string: WebDAVURLInput.normalized(urlText)), url.scheme != nil else {
            status = "服务器地址无效"
            return false
        }
        isWorking = true
        defer { isWorking = false }
        let fallback = serverKind == "emby" ? "Emby" : "Jellyfin"
        var source = JellyfinSource(
            name: name.isEmpty ? (url.host ?? fallback) : name, baseURL: url,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines), serverKind: serverKind
        )
        do {
            let session = try await JellyfinClient.authenticate(source: source, password: password)
            source.userID = session.userID
            source.serverID = session.serverID
            try jellyfinStore.upsert(source)
            ephemeralTokens[source.id] = session.accessToken
            do { try CredentialStore.save(password: session.accessToken, account: source.id, service: "com.openfuse.jellyfin") } catch {}
            jellyfinSources = jellyfinStore.sources
            try await scanJellyfin(source)
            return true
        } catch {
            status = "添加 \(fallback) 失败：\(error.localizedDescription)"
            return false
        }
    }

    func switchJellyfinUser(_ source: JellyfinSource, username: String, password: String) async -> JellyfinSource? {
        isWorking = true
        defer { isWorking = false }
        var updated = source
        updated.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let session = try await JellyfinClient.authenticate(source: updated, password: password)
            updated.userID = session.userID
            updated.serverID = session.serverID
            try jellyfinStore.upsert(updated)
            ephemeralTokens[updated.id] = session.accessToken
            do { try CredentialStore.save(password: session.accessToken, account: updated.id, service: "com.openfuse.jellyfin") } catch {}
            jellyfinSources = jellyfinStore.sources
            try await scanJellyfin(updated)
            return updated
        } catch {
            status = "切换用户失败：\(error.localizedDescription)"
            return nil
        }
    }

    func scanJellyfin(_ source: JellyfinSource) async throws {
        guard let token = jellyfinToken(for: source) else {
            status = "\(source.name) 缺少登录凭据"
            return
        }
        isWorking = true
        defer { isWorking = false }
        let client = JellyfinClient(source: source, token: token)
        do {
            let result = try await LibraryScanner.scanJellyfin(source: source, client: client)
            if result.hasTransientFailure {
                let names = result.transientFailures.map(\.libraryName).joined(separator: "、")
                status = "\(source.name)：\(names) 读取不完整，已保留上次完整索引"
                return
            }
            try libraryStore.replace(source: result.library)
            reload()
            var text = "\(source.name)：\(result.library.works.count) 个作品"
            if !result.revokedLibraryNames.isEmpty {
                text += "，已移除无权访问的 \(result.revokedLibraryNames.joined(separator: "、"))"
            }
            status = text
        } catch LibraryScanError.cancelled {
            status = "扫描已取消，媒体库保持原样"
        } catch JellyfinError.unauthorized {
            try? libraryStore.removeSource(kind: source.kind, sourceID: source.id)
            reload()
            status = "\(source.name)：服务器撤回了访问权限，请重新登录"
        } catch {
            status = "扫描失败：\(error.localizedDescription)，媒体库保持原样"
        }
    }

    func removeWebDAV(_ source: WebDAVSource) {
        try? sourceStore.remove(id: source.id)
        CredentialStore.delete(account: source.id)
        ephemeralPasswords.removeValue(forKey: source.id)
        try? libraryStore.removeSource(kind: "webdav", sourceID: source.id)
        indexStore.remove(sourceID: source.id)
        Task { await metadataServiceInstance?.removeSource(sourceID: source.id) }
        webdavSources = sourceStore.sources
        reload()
    }

    func removeJellyfin(_ source: JellyfinSource) {
        try? jellyfinStore.remove(id: source.id)
        CredentialStore.delete(account: source.id, service: "com.openfuse.jellyfin")
        ephemeralTokens.removeValue(forKey: source.id)
        try? libraryStore.removeSource(kind: source.kind, sourceID: source.id)
        try? libraryStore.removeSource(kind: "jellyfin", sourceID: source.id)
        try? libraryStore.removeSource(kind: "emby", sourceID: source.id)
        jellyfinSources = jellyfinStore.sources
        reload()
    }

    func jellyfinToken(for source: JellyfinSource) -> String? {
        ephemeralTokens[source.id] ?? CredentialStore.load(account: source.id, service: "com.openfuse.jellyfin")
    }

    func importVideo(from url: URL) {
        importVideos(from: [url])
    }

    func importVideos(from urls: [URL]) {
        isWorking = true
        defer { isWorking = false }
        let imports = documentsDirectory.appendingPathComponent("Imports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: imports, withIntermediateDirectories: true)
            var imported = 0
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let folder = imports.appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: url, to: destination)
                imported += 1
            }
            let scanned = try LibraryScanner.scanLocal(directory: documentsDirectory)
            try libraryStore.replace(source: scanned)
            reload()
            status = imported > 0 ? "已导入 \(imported) 个视频" : "没有可导入的视频"
        } catch {
            status = "导入失败：\(error.localizedDescription)"
        }
    }

    func scanLocalFiles() {
        isWorking = true
        defer { isWorking = false }
        do {
            let scanned = try LibraryScanner.scanLocal(directory: documentsDirectory)
            try libraryStore.replace(source: scanned)
            reload()
            status = "本机文件：\(scanned.works.count) 个作品（也可在「文件」App 直接拷入 OpenFuse）"
        } catch {
            status = "本机扫描失败：\(error.localizedDescription)"
        }
    }

    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    private func seedBundledSampleIfNeeded() {
        guard (try? libraryStore.counts().works) == 0,
              let video = Bundle.main.url(forResource: "openfuse-mobile", withExtension: "mp4") else { return }
        let sample = documentsDirectory.appendingPathComponent("OpenFuse Mobile Sample (2026)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
            let target = sample.appendingPathComponent("OpenFuse Mobile Sample.mp4")
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: video, to: target) }
            if let poster = Bundle.main.url(forResource: "openfuse-mobile", withExtension: "jpg") {
                let dest = sample.appendingPathComponent("poster.jpg")
                if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: poster, to: dest) }
            }
            for suffix in ["zh-Hans", "zh-Hant"] {
                if let subtitle = Bundle.main.url(forResource: "openfuse-mobile.\(suffix)", withExtension: "srt") {
                    let dest = sample.appendingPathComponent("OpenFuse Mobile Sample.\(suffix).srt")
                    if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.copyItem(at: subtitle, to: dest) }
                }
            }
            let scanned = try LibraryScanner.scanLocal(directory: sample)
            try libraryStore.replace(source: scanned)
        } catch { status = "示例入库失败：\(error.localizedDescription)" }
    }

    func bootstrapTestSourcesIfRequested() async {
        let env = ProcessInfo.processInfo.environment
        if let urlText = env["OPENFUSE_TEST_WEBDAV_URL"],
           let user = env["OPENFUSE_TEST_WEBDAV_USER"],
           let password = env["OPENFUSE_TEST_WEBDAV_PASSWORD"], let url = URL(string: urlText) {
            let source = WebDAVSource(name: "测试 WebDAV", baseURL: url, username: user)
            ephemeralPasswords[source.id] = password
            try? sourceStore.upsert(source)
            webdavSources = sourceStore.sources
            try? await scanWebDAV(source)
        }
        if let urlText = env["OPENFUSE_TEST_JELLYFIN_URL"],
           let user = env["OPENFUSE_TEST_JELLYFIN_USER"],
           let password = env["OPENFUSE_TEST_JELLYFIN_PASSWORD"], let url = URL(string: urlText) {
            var source = JellyfinSource(name: "测试 Jellyfin", baseURL: url, username: user)
            if let session = try? await JellyfinClient.authenticate(source: source, password: password) {
                source.userID = session.userID
                source.serverID = session.serverID
                ephemeralTokens[source.id] = session.accessToken
                try? jellyfinStore.upsert(source)
                jellyfinSources = jellyfinStore.sources
                try? await scanJellyfin(source)
            }
        }
    }

    // MARK: - Directory metadata and background downloads

    private func metadataService() -> RemoteMetadataService {
        let language = MetadataLanguage.current()
        if let service = metadataServiceInstance, service.language == language { return service }
        let env = ProcessInfo.processInfo.environment
        let defaults = UserDefaults.standard
        let tmdbKey = env["OPENFUSE_TMDB_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (defaults.string(forKey: "openfuse.tmdbAPIKey").flatMap { $0.isEmpty ? nil : $0 })
        let omdbKey = env["OPENFUSE_OMDB_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (defaults.string(forKey: "openfuse.omdbAPIKey").flatMap { $0.isEmpty ? nil : $0 })
        let tmdb = tmdbKey.map {
            TMDBClient(apiKey: $0, language: language.tmdb)
        }
        let omdb = omdbKey.map { OMDbClient(apiKey: $0) }
        let service = RemoteMetadataService(
            tmdb: tmdb, omdb: omdb,
            cacheDirectory: supportDirectory.appendingPathComponent("MetadataCache", isDirectory: true),
            publicResolver: PublicMetadataService(language: language), language: language
        )
        metadataServiceInstance = service
        directoryMetadataCache.removeAll()
        return service
    }

    func directoryMetadata(
        source: WebDAVSource, path: String, entries: [RemoteEntry],
        force: Bool = false, refresh: MetadataRefresh = .whenStale
    ) async -> DirectoryMetadata? {
        let language = MetadataLanguage.current().identifier
        let key = "\(source.id)|\(path)|\(language)"
        if !force, let cached = directoryMetadataCache[key], cached.covers(entries.filter { !$0.isDirectory && $0.isPlayableVideo }) {
            return cached
        }
        guard let client = webdavPassword(for: source).map({ WebDAVClient(source: source, password: $0) }) else { return nil }
        let service = metadataService()
        if force { await service.retryNow() }
        let match = directoryMatches[key]
        let metadata = await DirectoryMetadataResolver(service: service, reader: client, sourceID: source.id).metadata(
            path: path, entries: entries, override: overrides["webdav:\(source.id):\(path)"],
            matchTitle: match?.title, matchYear: match?.year, refresh: refresh
        )
        if let metadata {
            directoryMetadataCache[key] = metadata
            let library = libraryStore
            Task.detached(priority: .utility) {
                MetadataPrefetchPass.save(
                    metadata, directory: path, entries: entries, library: library,
                    sourceID: source.id, language: service.language.identifier
                )
            }
        }
        return metadata
    }

    func setDirectoryMatch(source: WebDAVSource, path: String, title: String, year: Int?) async {
        let key = "\(source.id)|\(path)|\(MetadataLanguage.current().identifier)"
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        directoryMatches[key] = trimmed.isEmpty ? nil : DirectoryMatch(title: trimmed, year: year)
        if let data = try? JSONEncoder().encode(directoryMatches) {
            UserDefaults.standard.set(data, forKey: Self.directoryMatchesKey)
        }
        directoryMetadataCache.removeValue(forKey: key)
        if !trimmed.isEmpty {
            if let entries = try? await loadWebDAVDirectory(source: source, path: path) {
                _ = await directoryMetadata(source: source, path: path, entries: entries, force: true, refresh: .force)
            }
        }
        reload()
    }

    func startMetadataPrefetchIfNeeded(force: Bool = false) {
        let enabled = UserDefaults.standard.object(forKey: "openfuse.metadataPrefetch") as? Bool ?? true
        guard force || enabled else { return }
        guard metadataTask == nil else { return }
        metadataTask = Task { [weak self] in
            guard let self else { return }
            await self.runMetadataPrefetch(force: force)
            self.metadataTask = nil
        }
    }

    func stopMetadataPrefetch() {
        metadataTask?.cancel()
        metadataTask = nil
        metadataStatus = nil
        metadataFraction = nil
    }

    func metadataLanguageDidChange() {
        stopMetadataPrefetch()
        metadataServiceInstance = nil
        directoryMetadataCache.removeAll()
        reload()
        startMetadataPrefetchIfNeeded(force: true)
    }

    private func runMetadataPrefetch(force: Bool) async {
        let service = metadataService()
        let language = service.language.identifier
        let store = indexStore
        let pause: @Sendable () async -> Void = { [weak self] in
            while !Task.isCancelled {
                let playing = await MainActor.run { self?.isPlayerPresented ?? false }
                if !playing { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        for source in webdavSources {
            if Task.isCancelled { return }
            guard let password = webdavPassword(for: source) else { continue }
            let state = indexStore.state(sourceID: source.id)
            guard force || state.needsPass(language: language) else { continue }
            let client = WebDAVClient(source: source, password: password)
            do {
                var snapshot = store.load(sourceID: source.id) ?? SourceIndexSnapshot()
                if !force, !snapshot.isListed {
                    // Never start an hours-long cloud-directory crawl just because a
                    // source was added or rescanned. Enrich already-scanned rows;
                    // full directory crawling runs only when explicitly requested.
                    let known = (try? libraryStore.knownRemoteFiles(kind: "webdav", sourceID: source.id)) ?? [:]
                    guard !known.isEmpty else { continue }
                    snapshot.directories = Dictionary(grouping: known.keys.sorted().map {
                        SourceIndexSnapshot.File(path: $0, name: ($0 as NSString).lastPathComponent, size: 0)
                    }) { ($0.path as NSString).deletingLastPathComponent }
                }
                if force { snapshot.restartListing() }
                if !snapshot.isListed, snapshot.directories.isEmpty {
                    metadataStatus = "正在读取「\(source.name)」的目录…"
                    metadataFraction = nil
                    snapshot = try await SourceIndexer.list(snapshot, reader: client, pause: pause) { partial in
                        store.save(partial, sourceID: source.id)
                    }
                }
                let library = libraryStore
                let posters = supportDirectory.appendingPathComponent("PosterCache", isDirectory: true)
                let rejected = state.rejectedPaths
                let index = await Task.detached(priority: .utility) {
                    SourceIndexer.library(from: snapshot, source: source, reader: client, known: (try? library.knownRemoteFiles(kind: "webdav", sourceID: source.id)) ?? [:], rejectedPaths: rejected, posterCacheDirectory: posters)
                }.value
                if !index.works.isEmpty {
                    try library.replace(source: index, preservingRemotePrefixes: index.failedPaths)
                }
                reload()
                let pass = MetadataPrefetchPass(
                    resolver: DirectoryMetadataResolver(service: service, reader: client, sourceID: source.id),
                    library: library, sourceKind: "webdav", refresh: force ? .update : .whenStale,
                    rejectedPaths: rejected, correction: { _ in .init() }
                )
                let result = try await pass.run(snapshot: snapshot, pause: pause) { [weak self] progress in
                    await MainActor.run {
                        guard let self else { return }
                        self.metadataStatus = "正在下载影视资料 \(progress.done)/\(progress.total)"
                        self.metadataFraction = progress.total > 0 ? Double(progress.done) / Double(progress.total) : nil
                        if progress.done % 5 == 0 { self.reload() }
                    }
                }
                directoryMetadataCache.removeAll()
                reload()
                store.update(sourceID: source.id) { $0.completedAt[language] = Date() }
                metadataStatus = "「\(source.name)」影视资料：\(result.matched) 部已匹配"
                metadataFraction = nil
            } catch is CancellationError {
                metadataStatus = nil
                return
            } catch {
                metadataStatus = "「\(source.name)」影视资料获取未完成，稍后可重试"
            }
        }
        for source in jellyfinSources {
            if Task.isCancelled { return }
            let languageKey = "server"
            guard force || indexStore.state(sourceID: source.id).needsPass(language: languageKey) else { continue }
            if force { try? await scanJellyfin(source) }
            indexStore.update(sourceID: source.id) { $0.completedAt[languageKey] = Date() }
        }
        if metadataFraction == nil { try? await Task.sleep(nanoseconds: 4_000_000_000) }
        if !Task.isCancelled {
            metadataStatus = nil
            metadataFraction = nil
        }
    }


    /// One-shot provisioning hook for USB installs (`devicectl launch -e`).
    /// Writes a non-secret receipt file so the Mac can verify Keychain persistence.
    @discardableResult
    func importWebDAVCredentialIfRequested() async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let rawURL = env["OPENFUSE_IMPORT_WEBDAV_URL"],
              let user = env["OPENFUSE_IMPORT_WEBDAV_USER"],
              let password = env["OPENFUSE_IMPORT_WEBDAV_PASSWORD"] else { return false }
        let name = env["OPENFUSE_IMPORT_WEBDAV_NAME"] ?? ""
        let receiptURL = supportDirectory.appendingPathComponent("webdav-import-receipt.json")
        guard let source = await addWebDAV(name: name, urlText: rawURL, username: user, password: password) else {
            let receipt: [String: Any] = ["ok": false, "status": status ?? "failed"]
            if let data = try? JSONSerialization.data(withJSONObject: receipt) { try? data.write(to: receiptURL) }
            return false
        }
        let keychainSaved = CredentialStore.load(account: source.id) == password
        let receipt: [String: Any] = [
            "ok": keychainSaved, "keychainSaved": keychainSaved,
            "sourceID": source.id, "name": source.name, "baseURL": source.baseURL.absoluteString,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: receipt) { try? data.write(to: receiptURL) }
        status = keychainSaved ? "已添加 \(source.name)，凭据已存入 Keychain" : status
        return keychainSaved
    }

    // Test-source bootstrap is kept for simulator acceptance scripts only.
}

extension MobileLibraryModel {
    func jellyfinImageURL(source: JellyfinSource, itemID: String, tag: String?, type: String = "Primary", maxWidth: Int = 640) -> URL? {
        guard let token = jellyfinToken(for: source) else { return nil }
        return JellyfinClient(source: source, token: token).imageURL(itemID: itemID, tag: tag, type: type, maxWidth: maxWidth)
    }

    func webdavCachedPosterURL(for work: LibraryWork) -> URL? {
        guard let parsed = PosterRef.parse(work.poster), parsed.kind == "file" else { return nil }
        return URL(fileURLWithPath: parsed.value)
    }
}

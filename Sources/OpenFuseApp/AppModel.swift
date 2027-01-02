import AppKit
import Combine
import Foundation
import OpenFuseCore
import UniformTypeIdentifiers

struct DirectoryMatchOverride: Codable, Hashable, Sendable {
    var title: String?
    var year: Int?
}

enum AppRoute: Equatable {
    case home
    case player
    case loading
    case browser(WebDAVSource)
    case jellyfinBrowser(JellyfinSource)
    case plexBrowser(PlexSource)
    case library(LibraryWork)

    /// Stable name for the acceptance route log.
    var debugName: String {
        switch self {
        case .home: return "home"
        case .player: return "player"
        case .loading: return "loading"
        case .browser: return "browser"
        case .jellyfinBrowser: return "jellyfinBrowser"
        case .plexBrowser: return "plexBrowser"
        case .library: return "library"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case title
    case year
    case added
    case episodes
    case recentlyPlayed

    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "标题"
        case .year: return "年份"
        case .added: return "最近添加"
        case .episodes: return "集数"
        case .recentlyPlayed: return "最近播放"
        }
    }
}

enum LibraryWatchFilter: String, CaseIterable, Identifiable {
    case all
    case unwatched
    case inProgress
    case watched

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部"
        case .unwatched: return "未看"
        case .inProgress: return "观看中"
        case .watched: return "已看"
        }
    }
}

enum LibraryResolutionFilter: String, CaseIterable, Identifiable {
    case all
    case uhd
    case hd1080
    case hd720

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部"
        case .uhd: return "4K"
        case .hd1080: return "1080p"
        case .hd720: return "720p"
        }
    }
}

enum LibraryWatchState: Sendable {
    case unwatched
    case inProgress
    case watched
}

struct JellyfinDetailSelection: Codable, Hashable, Sendable {
    var detailItemID: String
    var seasonID: String?
    var episodeID: String?
    var mediaSourceID: String?
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var route: AppRoute = .home
    @Published var recent: [PlaybackRecord] = []
    @Published var player: PlayerModel?
    /// Any transient message the shell shows in its toast. Every write clears the
    /// affordance from the previous message; `showKeychainNotice` re-adds it.
    @Published var statusMessage: String? {
        didSet {
            statusCredentialRetry = nil
            statusOffersCredentialRetry = false
        }
    }
    /// Set while `statusMessage` came from a Keychain authorization failure, so
    /// the toast can offer the 重试 button that reopens the system dialog.
    @Published private(set) var statusOffersCredentialRetry = false
    private var statusCredentialRetry: (account: String, service: String, action: () async -> Void)?
    @Published var sources: [WebDAVSource] = []
    @Published var browsingSource: WebDAVSource?
    /// Opens the WebDAV form. `showAddJellyfin` opens the Jellyfin / Emby form;
    /// both sheets hang off `MainShellView`, and `AddSourceMenu` sets either one.
    @Published var showAddSource = false
    /// Non-nil while the «更新密码…» form is up for that source.
    @Published var passwordUpdateSource: WebDAVSource?
    @Published var showSeekPrompt = false
    @Published var seekPromptText = ""
    @Published var credentialMigrationSummary: String?
    private var needsCredentialMigration = false
    private var didRunDeferredStartup = false
    @Published var showAddJellyfin = false
    @Published var showSettings = false
    @Published var jellyfinSources: [JellyfinSource] = []
    @Published var plexSources: [PlexSource] = []
    @Published var smbSources: [SMBSource] = []
    @Published var localRoots: [LocalRoot] = []
    @Published var libraryWorks: [LibraryWork] = []
    @Published var libraryGroups: [LibraryGroup] = []
    @Published var libraryWorkCount = 0
    @Published var libraryEpisodeCount = 0
    @Published var isScanningLibrary = false
    @Published var libraryStatus: String?
    /// Window management state (IINA-style Window menu).
    @Published var isPlayerFullScreen = false
    @Published var isAlwaysOnTop = false
    @Published var windowScaleLastAction = ""
    @Published var windowScaleContentSize = ""
    private var pendingMaximizeAfterFullscreen = false
    @Published var jellyfinDetailSelections: [String: JellyfinDetailSelection] = [:]
    @Published var loadingTitle = ""
    @Published var loadingSubtitle = ""
    var loadingSourceKind: String? { lastLoadingRecord?.sourceKind }
    /// Poster already associated with the record being resumed. The loading page
    /// paints it dimmed so the transition from the card keeps its visual anchor
    /// instead of cutting to a bare spinner. Only sources that can produce an
    /// image URL synchronously populate this.
    @Published var loadingPosterURL: URL?
    @Published var sidebarDestination: SidebarDestination = .home

    /// Human-readable page name. `RootView` announces it whenever the route
    /// changes; without it a screen-reader user stayed on the previous page.
    var routeDescription: String {
        switch route {
        case .home:
            switch sidebarDestination {
            case .home: return "首页"
            case .library: return "媒体库"
            case .files: return "文件"
            }
        case .player: return "播放器"
        case .loading: return "正在准备播放"
        case .browser(let source): return "浏览 \(source.name)"
        case .jellyfinBrowser(let source): return "浏览 \(source.name)"
        case .plexBrowser(let source): return "浏览 \(source.name)"
        case .library(let work): return work.title
        }
    }
    @Published var loadingError: String?
    /// What the loading page can offer besides 重试.
    @Published var loadingFailure: LoadingFailureKind = .generic
    @Published var isLoadingPlayback = false
    private var loadingGeneration = 0
    private var lastLoadingRecord: PlaybackRecord?
    private var windowStateObservers: [NSObjectProtocol] = []
    private var smbStreamServer: SMBStreamServer?
    private var windowRecordingTimer: Timer?
    private var windowRecordingDirectory: URL?
    private var windowRecordingIndex = 0
    private var windowRecordingIncludesPopovers = false
    @Published var librarySearch = ""
    @Published var librarySort: LibrarySort = .title
    @Published var libraryKindFilter: LibraryKind?
    @Published var libraryWatchFilter: LibraryWatchFilter = .all
    @Published var libraryResolutionFilter: LibraryResolutionFilter = .all
    @Published var scanProgress = 0
    /// Directory/episode position per source, so closing the player returns to
    /// the same folder or season instead of the home screen.
    @Published var webdavPaths: [String: [String]] = [:]
    @Published var webdavEpisodeSelections: [String: String] = [:]
    @Published var jellyfinPaths: [String: [JellyfinItem]] = [:]
    private var playerReturnRoute: AppRoute?
    private var metadataServiceInstance: RemoteMetadataService?
    private var directoryMetadataCache: [String: DirectoryMetadata] = [:]
    /// When a `networkFailure` entry entered `directoryMetadataCache`, so a
    /// momentary offline result is retried instead of shown for the whole session.
    private var directoryMetadataFailureDates: [String: Date] = [:]
    private var imageWebDAVClients: [String: WebDAVClient] = [:]
    /// Works whose details were downloaded; see `setOverride`.
    private var worksWithDownloads: Set<String> = []
    private var activeScanToken: ScanCancellationToken?
    private var activeScanTask: Task<Void, Never>?

    let supportDirectory: URL
    let subtitleOffsets: SubtitleOffsetStore?
    let store: PlaybackStore
    let sourceStore: SourceStore
    let jellyfinStore: JellyfinSourceStore
    let plexStore: PlexSourceStore
    let smbStore: SMBSourceStore
    let localRootStore: LocalRootStore
    let libraryStore: LibraryStore
    let libraryOverrideStore: LibraryOverrideStore
    @Published var libraryOverrides: [String: LibraryOverride] = [:]
    @Published var directoryMatchOverrides: [String: DirectoryMatchOverride] = [:]
    private var sessionJellyfinTokens: [String: String] = [:]
    private var sessionPlexTokens: [String: String] = [:]
    private var sessionSMBPasswords: [String: String] = [:]
    private var playerMenuObservation: AnyCancellable?
    /// Set when the item being played has a following episode/file. Cleared when
    /// a new player starts; consumed by the end-of-playback handler.
    private var pendingNextPlayback: (() -> Void)?
    /// Identifies the item the pending next-episode closure belongs to, so a
    /// stale lookup can never start the wrong file.
    private var pendingNextOwner: String?
    private var keychainPromptedAccounts: Set<String> = []
    /// The source whose credential lookup the Keychain prompt just blocked.
    private var lastKeychainDenial: (account: String, service: String)?
    /// Incremented whenever a playback intent starts or is cancelled. Async
    /// source lookups capture this token and drop their result if a newer
    /// session began meanwhile, so a slow PROPFIND/Jellyfin lookup cannot
    /// replace the video the user picked afterwards.
    private var sessionGeneration = 0

    @discardableResult
    private func beginPlaybackSession() -> Int {
        sessionGeneration &+= 1
        return sessionGeneration
    }

    private func sessionIsCurrent(_ token: Int) -> Bool {
        token == sessionGeneration
    }

    // MARK: - Shell status notice

    /// Publishes a message in the shell's toast. Used for failures that have no
    /// form to show them (opening a video, playing a Jellyfin item, …).
    func showStatus(_ message: String) {
        statusMessage = message
    }

    /// Publishes the Keychain authorization message together with the 重试 button
    /// and the action it should repeat once the user allows access.
    func showKeychainNotice(
        _ message: String,
        account: String,
        service: String,
        retry: @escaping () async -> Void
    ) {
        statusMessage = message
        statusCredentialRetry = (account, service, retry)
        statusOffersCredentialRetry = true
    }

    func dismissStatus() {
        statusMessage = nil
    }

    /// The toast's 重试 button: reopen the system Keychain dialog for the account
    /// that was denied, then repeat the action it interrupted.
    func retryCredentialAccess() {
        guard let retry = statusCredentialRetry else { return }
        dismissStatus()
        // Asking for the item is what makes the system show its dialog again.
        _ = CredentialStore.loadInteractive(account: retry.account, service: retry.service)
        Task { await retry.action() }
    }

    // MARK: - Acceptance route log

    private var routeLogHandle: FileHandle?
    private var routeLogStart: Date?
    private var routeLogTimer: Timer?
    private var routeLogLast: String?

    /// `--route-log <path>`: samples the navigation state ten times a second and
    /// appends one JSON line whenever it changes. The close-return-route
    /// acceptance reads it to assert the page the player came back to, and to see
    /// the loading route survive a cancel/retry, which a screenshot cannot pin to
    /// an exact moment.
    func startRouteLog(at url: URL) {
        guard routeLogHandle == nil else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: url.path, contents: nil)
        routeLogStart = Date()
        routeLogHandle = try? FileHandle(forWritingTo: url)
        appendRouteLog()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.appendRouteLog()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        routeLogTimer = timer
    }

    private func appendRouteLog() {
        guard let handle = routeLogHandle, let start = routeLogStart else { return }
        let state = [
            route.debugName,
            isLoadingPlayback ? "loading" : "idle",
            loadingError ?? "",
            player?.item.title ?? "",
        ].joined(separator: "|")
        // Only a real state change is written, so the log stays readable and a
        // consumer can take the last line as the settled state.
        guard state != routeLogLast else { return }
        routeLogLast = state
        let line: [String: Any] = [
            "t": (Date().timeIntervalSince(start) * 100).rounded() / 100,
            "route": route.debugName,
            "loading": isLoadingPlayback,
            "error": loadingError ?? "",
            "player": player?.item.title ?? "",
        ]
        guard JSONSerialization.isValidJSONObject(line),
              let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            return
        }
        handle.write(data)
        handle.write(Data("\n".utf8))
        try? handle.synchronize()
    }

    init(supportDirectory: URL? = nil) {
        let directory = supportDirectory ?? Self.defaultSupportDirectory()
        self.supportDirectory = directory
        self.subtitleOffsets = try? SubtitleOffsetStore(directory: directory)
        do {
            self.store = try PlaybackStore(directory: directory)
            self.sourceStore = try SourceStore(directory: directory)
            self.jellyfinStore = try JellyfinSourceStore(directory: directory)
            self.plexStore = try PlexSourceStore(directory: directory)
            self.smbStore = try SMBSourceStore(directory: directory)
            self.localRootStore = try LocalRootStore(directory: directory)
            self.libraryStore = try LibraryStore(directory: directory)
            self.libraryOverrideStore = try LibraryOverrideStore(directory: directory)
        } catch {
            fatalError("cannot open OpenFuse store: \(error)")
        }
        self.sources = sourceStore.sources
        self.jellyfinSources = jellyfinStore.sources
        purgeLegacySyncConfiguration()
        self.plexSources = plexStore.sources
        self.smbSources = smbStore.sources
        self.localRoots = localRootStore.roots
        self.libraryOverrides = libraryOverrideStore.all
        if let data = try? Data(contentsOf: directory.appendingPathComponent("webdav-matches.json")),
           let decoded = try? JSONDecoder().decode([String: DirectoryMatchOverride].self, from: data) {
            self.directoryMatchOverrides = decoded
        }
        // Old builds kept passwords in Application Support/OpenFuse/credentials.json.
        // The migration is one synchronous Keychain XPC round trip per
        // credential and used to run right here — i.e. before any window was on
        // screen. It is deferred to `performDeferredStartup()`.
        needsCredentialMigration = CredentialStore.defaultMode == .keychain
            && CredentialStore.legacyStoreExists
        refreshRecent()
        // `reloadLibrary()` decodes the whole library index; the first frame
        // paints an empty-but-correct library instead of waiting for it.
    }

    /// Post-first-frame work: library index load and legacy credential
    /// migration. Both are I/O that `init` has no business doing, since `init`
    /// runs while SwiftUI is still constructing the `App`.
    func performDeferredStartup() {
        guard !didRunDeferredStartup else { return }
        didRunDeferredStartup = true
        reloadLibrary()
        metadataPrefetch.startSchedule()
        guard needsCredentialMigration else { return }
        needsCredentialMigration = false
        // Entry by entry, dropping the plaintext only after each write has been
        // read back successfully.
        Task.detached(priority: .utility) {
            let report = CredentialStore.migrateLegacyStore()
            await MainActor.run {
                AppModel.shared.credentialMigrationSummary = report.summary
                if !report.summary.isEmpty {
                    AppModel.shared.statusMessage = report.summary
                }
            }
        }
    }

    static func defaultSupportDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["OPENFUSE_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("OpenFuse", isDirectory: true)
    }

    func refreshRecent() {
        recent = store.recentlyPlayed(limit: 200)
    }

    /// Lazily fills WebDAV metadata for an old history record without opening
    /// the video. Used by the home rail after an upgrade. No user action
    /// triggers it, so a denied Keychain lookup never opens the system dialog.
    func loadRecentMetadata(for record: PlaybackRecord) async -> DirectoryMetadata? {
        guard record.sourceKind == "webdav",
              let sourceID = record.sourceID,
              let path = record.remotePath,
              let source = sources.first(where: { $0.id == sourceID }),
              let client = webdavClient(for: source, prompting: false) else { return nil }
        let directory = (path as NSString).deletingLastPathComponent
        let key = "\(sourceID)|\(directory)|\(MetadataLanguage.current().identifier)"
        if let cached = directoryMetadataCache[key] { return cached }
        let match = directoryMatchOverrides["\(sourceID)|\(directory)"]
        if let cached = await metadataService().cachedMetadata(
            sourceID: sourceID, directoryPath: directory, fileName: (path as NSString).lastPathComponent,
            matchTitle: match?.title, matchYear: match?.year
        ) { return cached }
        guard let entries = try? await client.list(path: directory) else { return nil }
        return await loadDirectoryMetadata(source: source, path: directory, entries: entries)
    }

    /// Thumbnail for a home history card. Server Jellyfin stills are preferred;
    /// WebDAV uses the matched episode still, then (with `captureFrame`) the
    /// episode's own frame captured on first use — the same picture the season
    /// page shows — then the work poster; local uses a frame cached during
    /// playback. Without `captureFrame` nothing is read from the video, so a
    /// card can show its poster at once and swap in the frame later. A missing
    /// WebDAV credential yields no frame instead of a prompt.
    /// Cheap, synchronous sibling of `recentThumbnailURL(for:)`: only the cases
    /// that need no network round trip and no frame capture.
    private func posterURL(forLoadingRecord record: PlaybackRecord) -> URL? {
        switch record.sourceKind {
        case "jellyfin", "emby":
            guard let sourceID = record.sourceID,
                  let source = jellyfinSources.first(where: { $0.id == sourceID }),
                  let client = jellyfinClient(for: source),
                  let itemID = record.remotePath?.split(separator: "|").first.map(String.init)
            else { return nil }
            return client.imageURL(itemID: itemID, tag: nil, maxWidth: 640)
        default:
            return nil
        }
    }

    func recentThumbnailURL(for record: PlaybackRecord, captureFrame: Bool = true) async -> URL? {
        switch record.sourceKind {
        case "jellyfin", "emby":
            guard let sourceID = record.sourceID,
                  let source = jellyfinSources.first(where: { $0.id == sourceID }),
                  let client = jellyfinClient(for: source),
                  let itemID = record.remotePath?.split(separator: "|").first.map(String.init) else {
                return nil
            }
            return client.imageURL(itemID: itemID, tag: nil, maxWidth: 640)
        case "webdav":
            guard let sourceID = record.sourceID,
                  let path = record.remotePath else { return nil }
            let directory = (path as NSString).deletingLastPathComponent
            let match = directoryMatchOverrides["\(sourceID)|\(directory)"]
            let metadata = await metadataService().cachedMetadata(
                sourceID: sourceID, directoryPath: directory, fileName: (path as NSString).lastPathComponent,
                matchTitle: match?.title, matchYear: match?.year
            )
            let parsed = VideoNaming.parse(
                fileName: (path as NSString).lastPathComponent, parentFolder: directory,
                bare: metadata?.work.kind == .series ? .all : .none
            )
            if let season = parsed.season, let episode = parsed.episode,
               let found = metadata?.episode(season: season, number: episode),
               let still = found.stillURL {
                return URL(string: still)
            }
            // No still from the metadata service: the episode's own frame, as
            // the season page captures it, before the work poster. The poster
            // is portrait and every episode of a season would share it.
            if captureFrame,
               let source = sources.first(where: { $0.id == sourceID }),
               let client = webdavClient(for: source, prompting: false) {
                let entry = RemoteEntry(
                    path: path,
                    name: (path as NSString).lastPathComponent,
                    url: client.url(for: path),
                    isDirectory: false,
                    size: record.fileSize
                )
                if let frame = await episodeThumbnail(for: entry, source: source) {
                    return frame
                }
            }
            if let poster = metadata?.work(for: path).posterURL {
                return URL(string: poster)
            }
            return nil
        default:
            break
        }
        let mapping = UserDefaults.standard.dictionary(forKey: "openfuse.recentThumbMap") as? [String: String] ?? [:]
        if let path = mapping[record.mediaPath], FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Progress Sync was removed in 0.7.0. Only its dedicated settings,
    /// credential and CA file are cleaned up; local playback history, subtitle
    /// offsets and Jellyfin progress reporting stay untouched.
    private func purgeLegacySyncConfiguration() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "openfuse.sync.purged") else { return }
        for key in ["openfuse.sync.url", "openfuse.sync.ca", "openfuse.sync.token"] {
            defaults.removeObject(forKey: key)
        }
        CredentialStore.delete(account: "sync-token", service: "com.openfuse.sync")
        let directory = Self.defaultSupportDirectory()
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("sync-ca.pem"))
        defaults.set(true, forKey: "openfuse.sync.purged")
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        for ext in ["mkv", "mka", "m4v", "ts", "m2ts", "webm", "avi", "flv", "wmv", "iso", "mpg", "mpeg"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        panel.allowedContentTypes = types
        panel.message = "选择要播放的视频文件"
        panel.prompt = "打开"
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    func open(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            statusMessage = "文件不存在：\(url.lastPathComponent)"
            return
        }
        do {
            beginPlaybackSession()
            let item = try MediaItem.local(url: url, roots: localRoots.map(\.path))
            startPlayer(with: item)
        } catch {
            statusMessage = "无法读取文件：\(error.localizedDescription)"
        }
    }

    private func startPlayer(
        with item: MediaItem,
        serverStart: Double = 0,
        serverLastPlayedAt: Date? = nil,
        folderSiblings: [RemoteEntry]? = nil
    ) {
        PlaybackTrace.mark("startPlayer.begin \(item.title)")
        smbStreamServer?.stop()
        smbStreamServer = nil
        pendingNextPlayback = nil
        pendingNextOwner = nil
        if let current = player {
            current.stopAndClose()
        }
        let record = store.record(forPath: item.fingerprint.resumeKey)
        let startAt = ResumeMerge.startPosition(
            local: record,
            serverPosition: serverStart,
            serverLastPlayedAt: serverLastPlayedAt
        )
        if let serverLastPlayedAt {
            let runtime = item.jellyfinContext?.runtime ?? record?.duration ?? 0
            store.mergeRemotePosition(
                fingerprint: item.fingerprint,
                position: serverStart,
                duration: runtime,
                lastPlayedAt: serverLastPlayedAt,
                finished: ResumePolicy.isFinished(position: serverStart, duration: runtime)
            )
        }
        if route != .player {
            rememberPlayerReturnRoute()
        }
        let model = PlayerModel(
            item: item,
            startAt: startAt,
            store: store,
            subtitleOffsets: subtitleOffsets,
            supportDirectory: supportDirectory
        )
        PlaybackTrace.mark("startPlayer.modelReady")
        // Keep the menu bar's 播放/字幕/音轨 items in sync with the player without
        // republishing every position tick.
        playerMenuObservation = Publishers.Merge3(
            model.$subtitleTracks.map { $0.count },
            model.$audioTracks.map { $0.count },
            model.$selectedSubtitleID.map { _ in 0 }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.objectWillChange.send() }
        model.onClose = { [weak self] in
            self?.smbStreamServer?.stop()
            self?.smbStreamServer = nil
            self?.resetPlayerWindowBehavior()
            self?.player = nil
            self?.route = self?.playerReturnRoute ?? .home
            self?.refreshRecent()
        }
        model.onFinished = { [weak self] in
            guard let self else { return }
            self.refreshRecent()
            let autoplay = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] != "0"
            let currentOwner = self.player?.item.remotePath?.split(separator: "|").first.map(String.init)
            self.autoplayDebugLog("onFinished autoplay=\(autoplay) pending=\(self.pendingNextPlayback != nil) owner=\(self.pendingNextOwner ?? "-") current=\(currentOwner ?? "-")")
            guard autoplay,
                  let next = self.pendingNextPlayback,
                  self.pendingNextOwner == currentOwner
            else { return }
            self.pendingNextPlayback = nil
            self.pendingNextOwner = nil
            // Let the finished player tear down first; starting the next item
            // re-enters startPlayer(), which stops the old engine itself.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                next()
            }
        }
        configureFolderVideos(for: model, item: item, siblings: folderSiblings)
        player = model
        route = .player
        // The source resolved and the engine is up: the loading page is over, so
        // nothing may leave `isLoadingPlayback` set and show a fake spinner if
        // this route is ever reached again.
        isLoadingPlayback = false
        loadingError = nil
        loadingFailure = .generic
        playerWindow?.contentMinSize = NSSize(width: 320, height: 180)
        PlaybackTrace.mark("startPlayer.routeSet")
        model.start()
        refreshRecent()
        PlaybackTrace.mark("startPlayer.end")
    }

    // MARK: - WebDAV sources

    func webdavClientForUI(source: WebDAVSource) -> WebDAVClient? {
        webdavClient(for: source)
    }

    /// `prompting: false` is for reads that no user action triggered (home
    /// rail thumbnails): a denied Keychain lookup then only explains itself and
    /// never opens the blocking system dialog.
    func password(for source: WebDAVSource, prompting: Bool = true) -> String? {
        if let override = ProcessInfo.processInfo.environment["OPENFUSE_WEBDAV_PASSWORD"], !override.isEmpty {
            return override
        }
        return credential(account: source.id, service: CredentialStore.service, prompting: prompting)
    }

    /// Reads a source credential without ever freezing the UI behind a Keychain
    /// dialog. The first denied lookup explains what to do; the next user action
    /// retries with the system dialog enabled (where "Always Allow" is offered).
    private func credential(account: String, service: String, prompting: Bool = true) -> String? {
        switch CredentialStore.loadDetailed(account: account, service: service, interactive: false) {
        case .found(let value):
            lastKeychainDenial = nil
            return value
        case .missing:
            lastKeychainDenial = nil
            return nil
        case .needsAuthorization:
            if prompting, keychainPromptedAccounts.contains(account) {
                if let value = CredentialStore.loadInteractive(account: account, service: service) {
                    lastKeychainDenial = nil
                    return value
                }
                lastKeychainDenial = (account, service)
                return nil
            }
            // Background reads (no user action) explain a denial once per
            // source; a user action keeps getting the hint every time.
            let firstDenial = keychainPromptedAccounts.insert(account).inserted
            lastKeychainDenial = (account, service)
            if prompting || firstDenial {
                showStatus("Keychain 需要授权访问此来源的凭据：请在系统弹窗中允许 OpenFuse，然后再次操作")
            }
            return nil
        }
    }

    /// Explains why a source could not produce a client for playback or listing.
    /// A Keychain denial gets the toast's 重试 button; a lost credential gets the
    /// new `missingCredential` wording instead of blaming the account.
    private func reportMissingWebDAVPassword(
        _ source: WebDAVSource,
        retry: @escaping () async -> Void
    ) {
        if let denial = lastKeychainDenial, denial.account == source.id {
            showKeychainNotice(
                "Keychain 需要授权访问此来源的凭据：请在系统弹窗中允许 OpenFuse，然后点击重试",
                account: denial.account,
                service: denial.service,
                retry: retry
            )
        } else {
            showStatus(WebDAVError.missingCredential(sourceName: source.name).localizedDescription)
        }
    }

    func webdavClient(for source: WebDAVSource, prompting: Bool = true) -> WebDAVClient? {
        guard let password = password(for: source, prompting: prompting) else { return nil }
        return WebDAVClient(source: source, password: password)
    }

    /// Shared picture loader for posters, stills and avatars (`RemoteImage`).
    lazy var imageLoader: ImageLoader = {
        let loader = ImageLoader(
            directory: supportDirectory.appendingPathComponent("ImageCache", isDirectory: true),
            debugLogURL: acceptanceDirectory().appendingPathComponent("images.jsonl")
        )
        loader.authenticatedClient = { [weak self] url, fresh in
            self?.webdavImageClient(for: url, fresh: fresh)
        }
        return loader
    }()

    /// Per-episode frames for WebDAV season pages and home cards (Jellyfin's
    /// "Screen Grabber" step, done in the app). Cached under the support
    /// directory; the scratch directory is where libmpv writes a frame before
    /// it is moved into the cache.
    lazy var episodeThumbnails: EpisodeThumbnailProvider = {
        let scratch = ProcessInfo.processInfo.environment["OPENFUSE_EPISODE_THUMB_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenFuseEpisodeFrames", isDirectory: true)
        return EpisodeThumbnailProvider(
            directory: supportDirectory.appendingPathComponent("EpisodeThumbnails", isDirectory: true),
            scratchDirectory: scratch
        )
    }()

    /// Frame for one remote episode, or nil when it cannot be captured (no
    /// credential, unreadable file). Reads the credential without ever opening
    /// the Keychain dialog, because no user action triggers this.
    func episodeThumbnail(for entry: RemoteEntry, source: WebDAVSource) async -> URL? {
        await episodeThumbnails.thumbnail(
            for: entry, source: source, password: password(for: source, prompting: false)
        )
    }

    /// A picture URL that sits under a WebDAV source's base URL belongs to
    /// that source and needs its Basic auth, exactly like the listing does.
    func webdavImageRequest(for url: URL) -> (source: WebDAVSource, path: String)? {
        let target = url.absoluteString
        for source in sources {
            let prefix = source.normalizedBaseURL.absoluteString
            guard target.hasPrefix(prefix) else { continue }
            let rest = String(target.dropFirst(prefix.count))
            let decoded = rest.removingPercentEncoding ?? rest
            let path = decoded.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            return (source, path)
        }
        return nil
    }

    /// One client per source for pictures; `fresh` rebuilds it after a 401 so a
    /// password entered in the meantime is picked up.
    func webdavImageClient(for url: URL, fresh: Bool) -> (client: WebDAVClient, path: String)? {
        guard let (source, path) = webdavImageRequest(for: url) else { return nil }
        if fresh { imageWebDAVClients[source.id] = nil }
        if let client = imageWebDAVClients[source.id] { return (client, path) }
        guard let client = webdavClient(for: source) else { return nil }
        imageWebDAVClients[source.id] = client
        return (client, path)
    }

    /// Adds (or, for the same address and user, updates) a WebDAV source.
    ///
    /// The returned outcome carries a warning when the source is usable but
    /// something the user must know about did not work — in practice a Keychain
    /// write that failed, which leaves a source that only lives for this run.
    @discardableResult
    func addSource(
        name: String,
        urlText: String,
        username: String,
        password: String,
        rememberInKeychain: Bool = true
    ) async -> SourceAddOutcome<WebDAVSource>? {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            showStatus("服务器地址需要是 http:// 或 https://")
            return nil
        }
        let source = WebDAVSource(name: name.isEmpty ? url.host ?? "WebDAV" : name, baseURL: url, username: username)
        let client = WebDAVClient(source: source, password: password)
        do {
            let entries = try await client.list()
            var keychainError: Error?
            let usesEnvironmentPassword = ProcessInfo.processInfo.environment["OPENFUSE_WEBDAV_PASSWORD"] != nil
            let mode: CredentialMode = rememberInKeychain ? .keychain : .session
            if !usesEnvironmentPassword {
                do {
                    try CredentialStore.save(password: password, account: source.id, mode: mode)
                } catch {
                    keychainError = error
                }
            }
            try sourceStore.upsert(source)
            sources = sourceStore.sources
            metadataPrefetch.enqueue(.webdav(source))
            if let keychainError {
                // The source still works for this run through the in-memory copy;
                // nothing was written to disk.
                let warning = "来源已保存到本次会话，但 Keychain 写入失败：\(keychainError.localizedDescription)"
                showStatus(warning)
                return SourceAddOutcome(source: source, warning: warning)
            } else if usesEnvironmentPassword {
                showStatus("已添加 \(source.name)（密码来自环境变量，未写入 Keychain）")
            } else if mode == .session {
                showStatus("已添加 \(source.name)（仅本次会话，退出后需重新输入密码），根目录 \(entries.count) 项")
            } else {
                showStatus("已添加 \(source.name)，凭据已存入 Keychain，根目录 \(entries.count) 项")
            }
            return SourceAddOutcome(source: source)
        } catch {
            showStatus(error.localizedDescription)
            return nil
        }
    }

    func removeSource(_ source: WebDAVSource) {
        try? sourceStore.remove(id: source.id)
        CredentialStore.delete(account: source.id)
        sources = sourceStore.sources
        metadataPrefetch.remove(.webdav(source))
        if passwordUpdateSource?.id == source.id { passwordUpdateSource = nil }
        if let browsingSource, browsingSource.id == source.id {
            self.browsingSource = nil
            route = .home
        }
    }

    /// Opens the credential form for an existing source. The address and user
    /// name identify the source, so only the password is asked for again.
    func requestPasswordUpdate(for source: WebDAVSource) {
        passwordUpdateSource = source
    }

    /// Acceptance: walk the «仅本次会话» recovery path without synthetic input.
    /// Lists once (must fail with `missingCredential`), submits through the same
    /// `addSource` call the form uses, then lists again.
    func runCredentialRecoveryCheck(reportURL: URL, password: String) async {
        var report: [String: Any] = [:]
        guard let source = sources.first else {
            report["error"] = "没有已保存的来源"
            writeReport(report, to: reportURL)
            return
        }
        report["source"] = source.name
        do {
            let entries = try await loadDirectory(source: source, path: "")
            report["firstLoad"] = "ok"
            report["firstEntries"] = entries.count
        } catch {
            report["firstLoad"] = error.localizedDescription
            switch RemoteDirectoryRecovery.action(for: error) {
            case .enterPassword: report["firstRecovery"] = "enterPassword"
            case .retry: report["firstRecovery"] = "retry"
            }
        }
        // Exactly what AddSourceSheet.submit() calls for an existing source.
        let outcome = await addSource(
            name: source.name,
            urlText: source.baseURL.absoluteString,
            username: source.username,
            password: password,
            rememberInKeychain: false
        )
        report["submit"] = outcome == nil ? "failed" : "ok"
        if let warning = outcome?.warning {
            report["warning"] = warning
        }
        do {
            let entries = try await loadDirectory(source: source, path: "")
            report["secondLoad"] = "ok"
            report["secondEntries"] = entries.count
        } catch {
            report["secondLoad"] = error.localizedDescription
        }
        writeReport(report, to: reportURL)
    }

    private func writeReport(_ object: [String: Any], to url: URL) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
        print("[OpenFuse] wrote report to \(url.path)")
    }

    func browse(_ source: WebDAVSource) {
        sidebarDestination = .files
        browsingSource = source
        route = .browser(source)
    }

    func webdavPath(for source: WebDAVSource) -> [String] {
        let path = webdavPaths[source.id] ?? [""]
        return RemotePathState.canonical(path.isEmpty ? [""] : path)
    }

    func setWebDAVPath(_ path: [String], for source: WebDAVSource) {
        // Persisted stacks from earlier builds may contain the same path
        // several times (a click during loading used to append it again).
        webdavPaths[source.id] = RemotePathState.canonical(path.isEmpty ? [""] : path)
    }

    func webdavEpisodeSelection(for source: WebDAVSource) -> String? {
        webdavEpisodeSelections["\(source.id)|\(webdavPaths[source.id]?.joined(separator: "/") ?? "")"]
    }

    func setWebDAVEpisodeSelection(_ path: String?, for source: WebDAVSource) {
        let key = "\(source.id)|\(webdavPaths[source.id]?.joined(separator: "/") ?? "")"
        if let path { webdavEpisodeSelections[key] = path }
        else { webdavEpisodeSelections.removeValue(forKey: key) }
    }

    func jellyfinPath(for source: JellyfinSource) -> [JellyfinItem] {
        jellyfinPaths[source.id] ?? []
    }

    func setJellyfinPath(_ path: [JellyfinItem], for source: JellyfinSource) {
        jellyfinPaths[source.id] = path
    }

    func loadDirectory(source: WebDAVSource, path: String) async throws -> [RemoteEntry] {
        guard let client = webdavClient(for: source) else {
            // No password at all: a «仅本次会话» source after a restart. Reporting
            // 401 here made the page say the account was wrong and left no way to
            // enter the password again.
            throw WebDAVError.missingCredential(sourceName: source.name)
        }
        return try await client.list(path: path)
    }

    func openRemote(source: WebDAVSource, entry: RemoteEntry, siblings: [RemoteEntry]) async {
        await openRemote(source: source, entry: entry, siblings: siblings, sessionToken: nil)
    }

    private func openRemote(
        source: WebDAVSource,
        entry: RemoteEntry,
        siblings: [RemoteEntry],
        sessionToken: Int?
    ) async {
        let token = sessionToken ?? beginPlaybackSession()
        guard sessionIsCurrent(token) else { return }
        guard let password = password(for: source) else {
            reportMissingWebDAVPassword(source) { [weak self] in
                await self?.openRemote(source: source, entry: entry, siblings: siblings, sessionToken: nil)
            }
            return
        }
        var directoryEntries = siblings
        if directoryEntries.isEmpty {
            let parent = (entry.path as NSString).deletingLastPathComponent
            if let client = webdavClient(for: source) {
                directoryEntries = (try? await client.list(path: parent)) ?? []
            }
        }
        guard sessionIsCurrent(token) else { return }
        let subtitles = WebDAVClient.subtitleTracks(for: entry, siblings: directoryEntries)
        var item = MediaItem.webdav(
            source: source, entry: entry, subtitles: subtitles, password: password, siblings: directoryEntries
        )
        let localized = await localizedWebDAVTitle(source: source, entry: entry)
        guard sessionIsCurrent(token) else { return }
        if let localized { item.title = localized }
        startPlayer(with: item, folderSiblings: directoryEntries)
        if let next = PlaylistOrder.nextPlayableEntry(after: entry, among: directoryEntries) {
            autoplayDebugLog("webdav next=\(next.name) owner=\(entry.path) siblings=\(directoryEntries.count)")
            pendingNextOwner = entry.path
            pendingNextPlayback = { [weak self] in
                Task { @MainActor in
                    await self?.openRemote(source: source, entry: next, siblings: directoryEntries)
                }
            }
        }
    }

    private func localizedWebDAVTitle(source: WebDAVSource, entry: RemoteEntry) async -> String? {
        let parent = (entry.path as NSString).deletingLastPathComponent
        let key = "\(source.id)|\(parent)|\(MetadataLanguage.current().identifier)"
        var known = directoryMetadataCache[key]
        if known == nil {
            let match = directoryMatchOverrides["\(source.id)|\(parent)"]
            known = await metadataService().cachedMetadata(
                sourceID: source.id, directoryPath: parent, fileName: entry.name,
                matchTitle: match?.title, matchYear: match?.year
            )
        }
        guard let metadata = known else { return nil }
        let parsed = VideoNaming.parse(
            fileName: entry.baseName, parentFolder: parent, bare: metadata.work.kind == .series ? .all : .none
        )
        if let season = parsed.season, let number = parsed.episode,
           let episode = metadata.episode(season: season, number: number) {
            return "\(episode.label) — \(episode.title)"
        }
        if let title = metadata.work(for: entry.path).title as String?, !title.isEmpty {
            return title
        }
        return nil
    }

    func openRemote(source: WebDAVSource, path: String) async {
        let token = beginPlaybackSession()
        guard let client = webdavClient(for: source) else {
            reportMissingWebDAVPassword(source) { [weak self] in
                await self?.openRemote(source: source, path: path)
            }
            return
        }
        do {
            guard let entry = try await client.stat(path: path) else {
                showStatus("远程条目不存在：\(path)")
                return
            }
            let parent = (path as NSString).deletingLastPathComponent
            let siblings = (try? await client.list(path: parent)) ?? []
            guard sessionIsCurrent(token) else { return }
            await openRemote(source: source, entry: entry, siblings: siblings, sessionToken: token)
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    func closePlayer() {
        PlaybackTrace.mark("closePlayer.begin")
        beginPlaybackSession()
        resetPlayerWindowBehavior()
        pendingNextPlayback = nil
        pendingNextOwner = nil
        smbStreamServer?.stop()
        smbStreamServer = nil
        player?.stopAndClose()
        player = nil
        route = playerReturnRoute ?? .home
        refreshRecent()
        PlaybackTrace.mark("closePlayer.end")
    }

    /// The user leaves the home page in this UI event; source resolution and
    /// player preparation happen asynchronously behind the loading page.
    func resume(_ record: PlaybackRecord) {
        lastLoadingRecord = record
        loadingGeneration &+= 1
        let generation = loadingGeneration
        loadingTitle = record.displayTitle ?? record.url.deletingPathExtension().lastPathComponent
        loadingSubtitle = [record.episodeLabel, sourceDisplayName(for: record)]
            .compactMap { $0 }.joined(separator: " · ")
        loadingPosterURL = posterURL(forLoadingRecord: record)
        loadingError = nil
        loadingFailure = .generic
        isLoadingPlayback = true
        beginPlaybackSession()
        // Remember the page the user is actually on before the loading route
        // replaces it, so closing the player comes back here and not to the
        // spinner.
        rememberPlayerReturnRoute()
        route = .loading
        Task { await performResume(record, generation: generation) }
    }

    /// Records the current page as the player's return route. `.loading` is a
    /// placeholder: it never becomes the destination, and an already remembered
    /// page survives the loading route.
    private func rememberPlayerReturnRoute() {
        playerReturnRoute = PlayerReturnRoutePolicy.route(
            current: route,
            existing: playerReturnRoute,
            isPlaceholder: { $0 == .loading }
        )
    }

    private func sourceDisplayName(for record: PlaybackRecord) -> String? {
        switch record.sourceKind {
        case "jellyfin", "emby":
            return record.sourceID.flatMap { id in jellyfinSources.first { $0.id == id }?.name }
        case "webdav":
            return record.sourceID.flatMap { id in sources.first { $0.id == id }?.name }
        case "smb":
            return record.sourceID.flatMap { id in smbSources.first { $0.id == id }?.name }
        case "plex":
            return record.sourceID.flatMap { id in plexSources.first { $0.id == id }?.name }
        default:
            return "本地"
        }
    }

    private func performResume(_ record: PlaybackRecord, generation: Int) async {
        if record.sourceKind == "jellyfin" || record.sourceKind == "emby",
           let sourceID = record.sourceID,
           let source = jellyfinSources.first(where: { $0.id == sourceID }) {
            let parts = (record.remotePath ?? "").split(separator: "|", maxSplits: 1).map(String.init)
            guard let itemID = parts.first, !itemID.isEmpty else {
                finishLoadingFailure(generation, message: "缺少 Jellyfin 条目")
                return
            }
            let mediaID = parts.count > 1 ? parts[1] : nil
            await openJellyfinItem(source: source, itemID: itemID, preferredMediaSourceID: mediaID)
        } else if record.sourceKind == "smb",
                  let sourceID = record.sourceID,
                  let path = record.remotePath,
                  let source = smbSources.first(where: { $0.id == sourceID }) {
            await openSMBItem(source: source, path: path, title: record.displayTitle ?? "SMB")
        } else if record.sourceKind == "webdav",
                  let sourceID = record.sourceID,
                  let path = record.remotePath,
                  let source = sources.first(where: { $0.id == sourceID }) {
            await openRemote(source: source, path: path)
        } else if record.sourceKind == "plex",
                  let sourceID = record.sourceID,
                  let partKey = record.remotePath,
                  let source = plexSources.first(where: { $0.id == sourceID }) {
            // The source still exists: resume it instead of calling it removed.
            // A history record only keeps the part key, so the rating key that
            // openPlexItem needs comes from the scanned library.
            guard let token = plexToken(for: source), !token.isEmpty else {
                finishLoadingFailure(generation, message: "缺少「\(source.name)」的 Plex token，请重新添加这个来源")
                return
            }
            guard let ratingKey = plexRatingKey(sourceID: sourceID, partKey: partKey) else {
                finishLoadingFailure(
                    generation,
                    message: "资料库里找不到这个 Plex 条目：请先扫描「\(source.name)」，或从 Plex 浏览页打开"
                )
                return
            }
            await openPlexItem(
                source: source,
                token: token,
                ratingKey: ratingKey,
                partKey: partKey,
                title: record.displayTitle ?? "Plex",
                duration: record.duration
            )
        } else if PlaybackSourceKind.isRemote(record.sourceKind) {
            // The record belongs to a source that is gone. Its URL is not a local
            // file, so falling through to open(url:) only reported 文件不存在.
            finishLoadingFailure(
                generation,
                message: removedSourceMessage(for: record),
                kind: .sourceRemoved
            )
            return
        } else {
            open(url: record.url)
        }
        guard generation == loadingGeneration else { return }
        if player == nil, route == .loading {
            finishLoadingFailure(generation, message: statusMessage ?? "无法打开这个视频")
        }
    }

    /// Finds the Plex rating key of the scanned episode or movie that plays
    /// `partKey`. Episodes are checked first; their versions only if needed.
    private func plexRatingKey(sourceID: String, partKey: String) -> String? {
        let works = ((try? libraryStore.works()) ?? [])
            .filter { $0.sourceKind == "plex" && $0.sourceID == sourceID }
        let episodes = works.flatMap { libraryEpisodes(workID: $0.id) }
        let direct = episodes.map {
            PlexResumeLookup.Candidate(ratingKey: $0.serverID, partKeys: [$0.remotePath])
        }
        if let key = PlexResumeLookup.ratingKey(for: partKey, in: direct) { return key }
        let viaVersions = episodes.map { episode in
            PlexResumeLookup.Candidate(
                ratingKey: episode.serverID,
                partKeys: libraryVersions(itemID: episode.id).map(\.remotePath)
            )
        }
        return PlexResumeLookup.ratingKey(for: partKey, in: viaVersions)
    }

    private func removedSourceMessage(for record: PlaybackRecord) -> String {
        if let name = sourceDisplayName(for: record), !name.isEmpty {
            return "这个视频所在的来源「\(name)」已被移除"
        }
        return "这个视频所在的来源已被移除"
    }

    private func finishLoadingFailure(
        _ generation: Int,
        message: String,
        kind: LoadingFailureKind = .generic
    ) {
        guard generation == loadingGeneration else { return }
        isLoadingPlayback = false
        loadingError = message
        loadingFailure = kind
    }

    func cancelLoading() {
        loadingGeneration &+= 1
        beginPlaybackSession()
        player?.stopAndClose()
        player = nil
        isLoadingPlayback = false
        loadingError = nil
        loadingPosterURL = nil
        loadingFailure = .generic
        route = .home
    }

    func retryLoading() {
        guard let record = lastLoadingRecord else {
            cancelLoading()
            return
        }
        resume(record)
    }

    /// The loading page's 从历史中移除 button for a record whose source is gone.
    func removeFailedRecordFromHistory() {
        if let record = lastLoadingRecord {
            removeRecent(record)
        }
        lastLoadingRecord = nil
        cancelLoading()
    }

    func removeRecent(_ record: PlaybackRecord) {
        store.remove(path: record.mediaPath)
        refreshRecent()
    }

    /// Acceptance recorder: captures this process's own player window through
    /// the window server, so the video layer, subtitles and the floating panel
    /// are all in each frame. `screencapture` outside the app needs Screen
    /// Recording permission; an app may always capture its own window.
    func startWindowRecording(
        to directory: URL,
        fps: Double = 10,
        startAfter: Double = 1.0,
        includePopovers: Bool = false
    ) {
        stopWindowRecording()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        windowRecordingDirectory = directory
        windowRecordingIndex = 0
        windowRecordingIncludesPopovers = includePopovers
        let interval = 1.0 / max(1, fps)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, startAfter)) { [weak self] in
            guard let self, self.windowRecordingDirectory != nil else { return }
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.captureRecordingFrame() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.windowRecordingTimer = timer
            self.captureRecordingFrame()
        }
    }

    func stopWindowRecording() {
        windowRecordingTimer?.invalidate()
        windowRecordingTimer = nil
    }

    private func captureRecordingFrame() {
        guard let directory = windowRecordingDirectory else { return }
        let visible = NSApp.windows.filter { $0.isVisible && $0.frame.width > 200 && $0.frame.height > 200 }
        guard let window = visible.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              window.windowNumber > 0
        else { return }
        let image: CGImage?
        if windowRecordingIncludesPopovers {
            // Capture the window rect from the screen so a popover/menu (a
            // separate window) is in the same frame. The app may capture its
            // own windows without the external Screen Recording grant.
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            let frame = window.frame
            let rect = CGRect(
                x: frame.minX,
                y: screenHeight - frame.maxY,
                width: frame.width,
                height: frame.height
            )
            image = CGWindowListCreateImage(
                rect,
                .optionOnScreenOnly,
                kCGNullWindowID,
                [.bestResolution]
            )
        } else {
            image = CGWindowListCreateImage(
                .null,
                .optionIncludingWindow,
                CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
            )
        }
        guard let image else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        windowRecordingIndex += 1
        let url = directory.appendingPathComponent(String(format: "frame-%05d.png", windowRecordingIndex))
        try? data.write(to: url, options: .atomic)
    }

    func saveForTermination() {
        player?.finishSession()
    }

    // MARK: - Jellyfin

    func jellyfinToken(for source: JellyfinSource, prompting: Bool = true) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment[source.kind == "emby" ? "OPENFUSE_EMBY_TOKEN" : "OPENFUSE_JELLYFIN_TOKEN"],
           !override.isEmpty {
            return override
        }
        if let override = environment["OPENFUSE_JELLYFIN_TOKEN"], !override.isEmpty {
            return override
        }
        if let cached = sessionJellyfinTokens[source.id] { return cached }
        return credential(account: source.id, service: "com.openfuse.jellyfin", prompting: prompting)
    }

    func smbPassword(for source: SMBSource) -> String? {
        if let password = sessionSMBPasswords[source.id] { return password }
        if let password = ProcessInfo.processInfo.environment["OPENFUSE_SMB_PASSWORD"], !password.isEmpty {
            return password
        }
        return credential(account: source.id, service: "com.openfuse.smb")
    }

    @discardableResult
    func addSMBSource(
        name: String,
        server: String,
        port: Int,
        share: String,
        username: String,
        password: String,
        basePath: String = ""
    ) async -> SMBSource? {
        let source = SMBSource(
            name: name.isEmpty ? "\(server)/\(share)" : name,
            server: server,
            port: port,
            share: share,
            username: username,
            basePath: basePath
        )
        let client = SMBClient(source: source, password: password)
        do {
            _ = try client.list(path: source.rootPath)
            try smbStore.upsert(source)
            sessionSMBPasswords[source.id] = password
            try? CredentialStore.save(password: password, account: source.id, service: "com.openfuse.smb")
            smbSources = smbStore.sources
            statusMessage = "已添加 \(source.name)"
            await scanSMBSource(source)
            metadataPrefetch.enqueue(.smb(source), reason: .scanned)
            return source
        } catch {
            statusMessage = "SMB 添加失败：\(error.localizedDescription)"
            return nil
        }
    }

    func scanSMBSource(_ source: SMBSource) async {
        guard let password = smbPassword(for: source) else {
            libraryStatus = "缺少 \(source.name) 的 SMB 密码"
            return
        }
        isScanningLibrary = true
        libraryStatus = "正在扫描 SMB：\(source.name)…"
        let client = SMBClient(source: source, password: password)
        do {
            let cache = supportDirectory.appendingPathComponent("SMBPosterCache", isDirectory: true)
            let scanned = try await Task.detached(priority: .userInitiated) {
                try SMBLibraryScanner.scan(
                    source: source,
                    client: client,
                    posterCacheDirectory: cache
                )
            }.value
            try libraryStore.replace(source: scanned)
            reloadLibrary()
            let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
            libraryStatus = "SMB \(source.name)：\(counts.works) 个作品"
        } catch {
            libraryStatus = "SMB 扫描失败：\(error.localizedDescription)"
        }
        isScanningLibrary = false
    }

    func removeSMBSource(_ source: SMBSource) {
        try? smbStore.remove(id: source.id)
        sessionSMBPasswords.removeValue(forKey: source.id)
        CredentialStore.delete(account: source.id, service: "com.openfuse.smb")
        try? libraryStore.removeSource(kind: "smb", sourceID: source.id)
        smbSources = smbStore.sources
        metadataPrefetch.remove(.smb(source))
        reloadLibrary()
    }

    private func openSMBItem(source: SMBSource, path: String, title: String) async {
        let token = beginPlaybackSession()
        guard let password = smbPassword(for: source) else {
            statusMessage = "缺少 SMB 密码"
            return
        }
        let client = SMBClient(source: source, password: password)
        do {
            let size = try await Task.detached(priority: .userInitiated) {
                try client.size(path: path)
            }.value
            smbStreamServer?.stop()
            smbStreamServer = nil
            var subtitles: [SubtitleTrack] = []
            var siblingNames: [String] = []
            let directory = (path as NSString).deletingLastPathComponent
            let videoBase = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if let siblings = try? client.list(path: directory.isEmpty ? "/" : directory) {
                siblingNames = siblings.filter { !$0.isDirectory }.map(\.name)
                let cache = supportDirectory.appendingPathComponent("SMBSubtitleCache", isDirectory: true)
                try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                for entry in siblings where !entry.isDirectory {
                    let ext = (entry.name as NSString).pathExtension.lowercased()
                    guard SubtitleCatalog.subtitleExtensions.contains(ext) else { continue }
                    let base = (entry.name as NSString).deletingPathExtension
                    guard let match = SubtitleCatalog.matchSubtitleName(base, videoBase: videoBase) else { continue }
                    guard let data = try? client.fetch(path: entry.path), !data.isEmpty else { continue }
                    let target = cache.appendingPathComponent(
                        LibraryID.hash("\(source.id)|\(entry.path)") + "." + ext
                    )
                    guard (try? data.write(to: target, options: .atomic)) != nil else { continue }
                    let language = match.language ?? LanguageTag.infer(from: base)
                    let format = SubtitleFormat(fileExtension: ext)
                    subtitles.append(
                        SubtitleTrack(
                            id: "smb:\(source.id):\(entry.path)",
                            displayName: SubtitleLabel.make(
                                language: language,
                                format: format,
                                forced: match.forced,
                                includeFormat: true
                            ),
                            language: language,
                            format: format,
                            source: .downloaded,
                            url: target,
                            isForced: match.forced
                        )
                    )
                }
            }
            let server = try await SMBStreamServer.start(client: client, path: path, size: size)
            let media = MediaItem.smb(
                source: source,
                path: path,
                title: title,
                size: size,
                playbackURL: server.url,
                subtitles: subtitles,
                siblingNames: siblingNames
            )
            guard sessionIsCurrent(token) else {
                server.stop()
                return
            }
            startPlayer(with: media)
            smbStreamServer = server
        } catch {
            statusMessage = "SMB 流读取失败：\(error.localizedDescription)"
        }
    }

    func plexToken(for source: PlexSource) -> String? {
        if let token = sessionPlexTokens[source.id] { return token }
        if let token = ProcessInfo.processInfo.environment["OPENFUSE_PLEX_TOKEN"], !token.isEmpty {
            return token
        }
        return credential(account: source.id, service: "com.openfuse.plex")
    }

    func plexPosterURL(sourceID: String, itemID: String) -> URL? {
        guard let source = plexSources.first(where: { $0.id == sourceID }),
              let token = plexToken(for: source) else { return nil }
        return PlexClient(source: source, token: token).imageURL(
            thumb: "/library/metadata/\(itemID)/thumb/1"
        )
    }

    @discardableResult
    func addPlexSource(name: String, urlText: String, token: String) async -> Bool {
        guard let url = URL(string: urlText) else {
            statusMessage = "Plex 地址无效"
            return false
        }
        let source = PlexSource(name: name.isEmpty ? url.host ?? "Plex" : name, baseURL: url)
        let client = PlexClient(source: source, token: token)
        do {
            _ = try await client.sections()
            try plexStore.upsert(source)
            sessionPlexTokens[source.id] = token
            try? CredentialStore.save(password: token, account: source.id, service: "com.openfuse.plex")
            plexSources = plexStore.sources
            statusMessage = "已添加 \(source.name)"
            await scanPlexSource(source)
            return true
        } catch {
            statusMessage = "Plex 添加失败：\(error.localizedDescription)"
            return false
        }
    }

    /// Replace an expired Plex token without deleting the source.
    ///
    /// Tokens rotate; before this the only recovery was 移除来源, which also
    /// deletes the source's library index, followed by re-add and re-scan.
    func updatePlexToken(_ source: PlexSource, token: String) async -> Bool {
        let client = PlexClient(source: source, token: token)
        do {
            _ = try await client.sections()
        } catch {
            statusMessage = "Plex 凭据无效：\(error.localizedDescription)"
            return false
        }
        sessionPlexTokens[source.id] = token
        try? CredentialStore.save(password: token, account: source.id, service: "com.openfuse.plex")
        statusMessage = "已更新 \(source.name) 的 token"
        return true
    }

    /// Replace an SMB password after a NAS password rotation. The username is
    /// part of the source identity, so only the secret is replaced here.
    func updateSMBPassword(_ source: SMBSource, password: String) async -> Bool {
        let client = SMBClient(source: source, password: password)
        do {
            _ = try client.list(path: source.rootPath)
        } catch {
            statusMessage = "SMB 凭据无效：\(error.localizedDescription)"
            return false
        }
        sessionSMBPasswords[source.id] = password
        try? CredentialStore.save(password: password, account: source.id, service: "com.openfuse.smb")
        statusMessage = "已更新 \(source.name) 的密码"
        return true
    }

    func scanPlexSource(_ source: PlexSource) async {
        guard let token = plexToken(for: source) else {
            statusMessage = "缺少 \(source.name) 的 Plex token"
            return
        }
        isScanningLibrary = true
        scanProgress = 0
        libraryStatus = "正在扫描 Plex：\(source.name)…"
        do {
            let scanned = try await PlexLibraryScanner.scan(
                source: source,
                client: PlexClient(source: source, token: token)
            )
            try libraryStore.replace(source: scanned)
            reloadLibrary()
            let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
            libraryStatus = "Plex \(source.name)：\(counts.works) 个作品"
        } catch {
            libraryStatus = "Plex 扫描失败：\(error.localizedDescription)"
        }
        isScanningLibrary = false
    }

    func removePlexSource(_ source: PlexSource) {
        try? plexStore.remove(id: source.id)
        sessionPlexTokens.removeValue(forKey: source.id)
        CredentialStore.delete(account: source.id, service: "com.openfuse.plex")
        try? libraryStore.removeSource(kind: "plex", sourceID: source.id)
        plexSources = plexStore.sources
        reloadLibrary()
    }

    func addJellyfinSource(
        name: String,
        urlText: String,
        username: String,
        password: String,
        serverKind: String = "jellyfin",
        rememberInKeychain: Bool = true
    ) async -> JellyfinSource? {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else {
            statusMessage = "服务器地址需要是 http:// 或 https://"
            return nil
        }
        let fallbackName = serverKind == "emby" ? "Emby" : "Jellyfin"
        var source = JellyfinSource(
            name: name.isEmpty ? url.host ?? fallbackName : name,
            baseURL: url,
            username: username,
            serverKind: serverKind
        )
        do {
            let session = try await JellyfinClient.authenticate(source: source, password: password)
            source.userID = session.userID
            source.serverID = session.serverID
            let client = JellyfinClient(source: source, token: session.accessToken)
            let views = try await client.views()
            sessionJellyfinTokens[source.id] = session.accessToken
            let environment = ProcessInfo.processInfo.environment
            let prefix = source.kind == "emby" ? "OPENFUSE_EMBY" : "OPENFUSE_JELLYFIN"
            let usesEnvironment = environment[prefix + "_PASSWORD"] != nil
                || environment[prefix + "_TOKEN"] != nil
                || environment["OPENFUSE_JELLYFIN_PASSWORD"] != nil
                || environment["OPENFUSE_JELLYFIN_TOKEN"] != nil
            if !usesEnvironment {
                try? CredentialStore.save(
                    password: session.accessToken,
                    account: source.id,
                    service: "com.openfuse.jellyfin",
                    mode: rememberInKeychain ? .keychain : .session
                )
            }
            try jellyfinStore.upsert(source)
            jellyfinSources = jellyfinStore.sources
            metadataPrefetch.enqueue(.jellyfin(source))
            let storage = rememberInKeychain ? "登录令牌已存入 Keychain" : "登录令牌仅用于本次会话"
            statusMessage = "已添加 \(source.name)（\(serverKind == "emby" ? "Emby" : "Jellyfin")），共 \(views.count) 个媒体库，\(storage)"
            return source
        } catch {
            statusMessage = error.localizedDescription
            return nil
        }
    }

    func switchJellyfinUser(
        _ source: JellyfinSource,
        username: String,
        password: String,
        rememberInKeychain: Bool = true
    ) async -> JellyfinSource? {
        var candidate = JellyfinSource(
            name: source.name,
            baseURL: source.baseURL,
            username: username,
            serverKind: source.serverKind
        )
        do {
            let session = try await JellyfinClient.authenticate(source: candidate, password: password)
            candidate.userID = session.userID
            candidate.serverID = session.serverID
            let environment = ProcessInfo.processInfo.environment
            let prefix = candidate.kind == "emby" ? "OPENFUSE_EMBY" : "OPENFUSE_JELLYFIN"
            let usesEnvironment = environment[prefix + "_PASSWORD"] != nil
                || environment[prefix + "_TOKEN"] != nil
                || environment["OPENFUSE_JELLYFIN_PASSWORD"] != nil
                || environment["OPENFUSE_JELLYFIN_TOKEN"] != nil
            if candidate.id != source.id {
                removeJellyfinSource(source)
            }
            try jellyfinStore.upsert(candidate)
            jellyfinSources = jellyfinStore.sources
            sessionJellyfinTokens[candidate.id] = session.accessToken
            if !usesEnvironment {
                try? CredentialStore.save(
                    password: session.accessToken,
                    account: candidate.id,
                    service: "com.openfuse.jellyfin",
                    mode: rememberInKeychain ? .keychain : .session
                )
            }
            statusMessage = "已切换 \(candidate.name) 用户：\(candidate.username)"
            await scanJellyfinSource(candidate)
            return candidate
        } catch {
            statusMessage = "切换用户失败：\(error.localizedDescription)"
            return nil
        }
    }

    func removeJellyfinSource(_ source: JellyfinSource) {
        try? jellyfinStore.remove(id: source.id)
        try? libraryStore.removeSource(kind: source.kind, sourceID: source.id)
        try? libraryStore.removeSource(kind: "jellyfin", sourceID: source.id)
        try? libraryStore.removeSource(kind: "emby", sourceID: source.id)
        CredentialStore.delete(account: source.id, service: "com.openfuse.jellyfin")
        sessionJellyfinTokens.removeValue(forKey: source.id)
        jellyfinSources = jellyfinStore.sources
        metadataPrefetch.remove(.jellyfin(source))
        reloadLibrary()
        if case .jellyfinBrowser(let browsing) = route, browsing.id == source.id {
            route = .home
        }
    }

    func browseJellyfin(_ source: JellyfinSource) {
        sidebarDestination = .files
        route = .jellyfinBrowser(source)
    }

    func browsePlex(_ source: PlexSource) {
        sidebarDestination = .files
        route = .plexBrowser(source)
    }

    func plexClient(for source: PlexSource) -> PlexClient? {
        guard let token = plexToken(for: source) else { return nil }
        return PlexClient(source: source, token: token)
    }

    func openPlexMetadata(_ metadata: PlexMetadata, source: PlexSource) async {
        await openPlexMedia(metadata, source: source, mediaIndex: 0)
    }

    func openPlexMedia(_ metadata: PlexMetadata, source: PlexSource, mediaIndex: Int) async {
        guard let media = metadata.media, media.indices.contains(mediaIndex),
              let part = media[mediaIndex].parts?.first else {
            libraryStatus = "Plex 条目没有可播放文件"
            return
        }
        await openPlexItem(
            source: source,
            token: plexToken(for: source) ?? "",
            ratingKey: metadata.ratingKey,
            partKey: part.key,
            title: metadata.title,
            duration: Double(metadata.duration ?? 0) / 1000
        )
    }

    func playPlexMetadata(source: PlexSource, ratingKey: String) async {
        guard let client = plexClient(for: source) else {
            statusMessage = "缺少 Plex token"
            return
        }
        do {
            guard let metadata = try await client.metadata(ratingKey: ratingKey) else {
                statusMessage = "Plex 找不到条目 \(ratingKey)"
                return
            }
            await openPlexMetadata(metadata, source: source)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func jellyfinImageURL(
        source: JellyfinSource,
        item: JellyfinItem,
        type: String = "Primary",
        tag: String? = nil,
        index: Int = 0,
        maxWidth: Int = 480
    ) -> URL? {
        guard let client = jellyfinClient(for: source) else { return nil }
        let resolvedTag: String?
        switch type {
        case "Backdrop": resolvedTag = tag ?? item.backdropImageTag
        default: resolvedTag = tag ?? item.primaryImageTag
        }
        return client.imageURL(itemID: item.id, tag: resolvedTag, type: type, index: index, maxWidth: maxWidth)
    }

    func jellyfinPersonImageURL(source: JellyfinSource, person: JellyfinPerson, maxWidth: Int = 160) -> URL? {
        guard let client = jellyfinClient(for: source), let id = person.personID else { return nil }
        return client.imageURL(itemID: id, tag: person.primaryImageTag, maxWidth: maxWidth)
    }

    func jellyfinExternalRatings(for item: JellyfinItem) async -> [String] {
        guard let imdbID = item.imdbID, let omdb = omdbClient() else { return [] }
        guard let ratings = await omdb.ratings(imdbID: imdbID) else { return [] }
        return ratings.labels
    }

    // MARK: - Jellyfin detail selection (restored after the player closes)

    func jellyfinDetailItemID(for source: JellyfinSource) -> String? {
        jellyfinDetailSelections[source.id]?.detailItemID
    }

    func jellyfinSelectedEpisodeID(for source: JellyfinSource) -> String? {
        jellyfinDetailSelections[source.id]?.episodeID
    }

    func jellyfinSelectedSeasonID(for source: JellyfinSource) -> String? {
        jellyfinDetailSelections[source.id]?.seasonID
    }

    func jellyfinSelectedMediaSourceID(for source: JellyfinSource) -> String? {
        jellyfinDetailSelections[source.id]?.mediaSourceID
    }

    func setJellyfinDetailSelection(
        source: JellyfinSource,
        detailItemID: String?,
        seasonID: String? = nil,
        episodeID: String? = nil,
        mediaSourceID: String? = nil
    ) {
        if let detailItemID {
            jellyfinDetailSelections[source.id] = JellyfinDetailSelection(
                detailItemID: detailItemID,
                seasonID: seasonID,
                episodeID: episodeID,
                mediaSourceID: mediaSourceID
            )
        } else {
            jellyfinDetailSelections.removeValue(forKey: source.id)
        }
    }

    func jellyfinClient(for source: JellyfinSource, prompting: Bool = true) -> JellyfinClient? {
        guard let token = jellyfinToken(for: source, prompting: prompting) else { return nil }
        return JellyfinClient(source: source, token: token)
    }

    func loadJellyfinViews(source: JellyfinSource) async throws -> [JellyfinItem] {
        guard let client = jellyfinClient(for: source) else { throw JellyfinError.unauthorized }
        return try await client.views()
    }

    func loadJellyfinItems(source: JellyfinSource, parentID: String) async throws -> [JellyfinItem] {
        guard let client = jellyfinClient(for: source) else { throw JellyfinError.unauthorized }
        return try await client.items(parentID: parentID)
    }

    func loadJellyfinItem(source: JellyfinSource, itemID: String) async throws -> JellyfinItem {
        guard let client = jellyfinClient(for: source) else { throw JellyfinError.unauthorized }
        return try await client.item(id: itemID)
    }

    func loadJellyfinPlaybackInfo(source: JellyfinSource, itemID: String) async throws -> JellyfinPlaybackInfo {
        guard let client = jellyfinClient(for: source) else { throw JellyfinError.unauthorized }
        return try await client.playbackInfo(itemID: itemID)
    }

    func openJellyfinItem(
        source: JellyfinSource,
        itemID: String,
        preferredMediaSourceID: String? = nil
    ) async {
        let session = beginPlaybackSession()
        guard let client = jellyfinClient(for: source), let token = jellyfinToken(for: source) else {
            statusMessage = "缺少 \(source.name) 的登录令牌，请重新添加来源"
            return
        }
        do {
            let item = try await client.item(id: itemID)
            let playback = try await client.playbackInfo(itemID: itemID)
            guard !playback.mediaSources.isEmpty else {
                statusMessage = "服务器没有返回可播放版本"
                return
            }
            let mediaSource: JellyfinMediaSource
            if let preferredMediaSourceID,
               let match = playback.mediaSources.first(where: { $0.id == preferredMediaSourceID || $0.name == preferredMediaSourceID }) {
                mediaSource = match
            } else if let direct = playback.mediaSources.first(where: { $0.supportsDirectPlay == true }) {
                mediaSource = direct
            } else {
                mediaSource = playback.mediaSources[0]
            }
            let subtitles = MediaItem.serverSubtitles(
                source: source,
                mediaSource: mediaSource,
                itemID: item.id,
                token: token
            )
            guard let mediaItem = MediaItem.jellyfin(
                source: source,
                item: item,
                mediaSource: mediaSource,
                playbackInfo: playback,
                token: token,
                subtitles: subtitles
            ) else {
                statusMessage = "无法构造 Jellyfin 播放地址"
                return
            }
            guard sessionIsCurrent(session) else { return }
            startPlayer(
                with: mediaItem,
                serverStart: JellyfinTicks.seconds(item.userData?.playbackPositionTicks),
                serverLastPlayedAt: item.userData?.lastPlayedAt
            )
            scheduleNextJellyfinEpisode(source: source, item: item)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// Looks up the following episode of the same season in the background. The
    /// closure is only kept if the item is still the one playing when it lands.
    private func scheduleNextJellyfinEpisode(source: JellyfinSource, item: JellyfinItem) {
        guard item.itemType == "Episode", let seasonID = item.seasonID else { return }
        let owner = item.id
        Task { @MainActor [weak self] in
            guard let self, let client = self.jellyfinClient(for: source) else { return }
            guard let episodes = try? await client.items(parentID: seasonID) else { return }
            guard let next = PlaylistOrder.nextEpisode(after: item, among: episodes) else { return }
            let playingOwner = self.player?.item.remotePath?.split(separator: "|").first.map(String.init)
            guard playingOwner == owner else { return }
            self.pendingNextOwner = owner
            self.pendingNextPlayback = { [weak self] in
                Task { @MainActor in
                    await self?.openJellyfinItem(source: source, itemID: next.id)
                }
            }
        }
    }

    // MARK: - Media library

    func reloadLibrary() {
        do {
            let stored = try libraryStore.works()
            let downloaded = try libraryStore.workMetadata(language: MetadataLanguage.current().identifier)
            worksWithDownloads = Set(downloaded.keys)
            libraryWorks = stored.map { indexed in
                let work = downloaded[indexed.id].map(indexed.applying) ?? indexed
                if let override = libraryOverrides[work.id] {
                    var corrected = override.apply(to: work)
                    if override.title?.isEmpty == false { corrected.groupingTitle = nil }
                    return corrected
                }
                return work
            }
            rebuildLibraryGroups()
            let counts = try libraryStore.counts()
            libraryWorkCount = libraryGroups.count
            libraryEpisodeCount = libraryGroups.reduce(0) { $0 + $1.primary.episodeCount }
        } catch {
            libraryStatus = error.localizedDescription
        }
    }

    func scanLocalFolder(_ url: URL) async {
        registerLocalRoot(url)
        let token = ScanCancellationToken()
        activeScanToken = token
        await performLocalScan(url, token: token)
    }

    func startLocalScan(_ url: URL) {
        registerLocalRoot(url)
        cancelScan()
        let token = ScanCancellationToken()
        activeScanToken = token
        activeScanTask = Task { await performLocalScan(url, token: token) }
    }

    func scanAllLocalRoots() {
        cancelScan()
        let roots = localRoots
        guard !roots.isEmpty else {
            libraryStatus = "还没有本地根目录"
            return
        }
        let token = ScanCancellationToken()
        activeScanToken = token
        activeScanTask = Task {
            for root in roots {
                if token.isCancelled { break }
                await performLocalScan(URL(fileURLWithPath: root.path), token: token)
            }
            if !token.isCancelled {
                let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
                libraryStatus = "已扫描 \(roots.count) 个本地根目录：\(counts.works) 个作品"
            }
        }
    }

    func addLocalRoot(_ url: URL) {
        registerLocalRoot(url)
    }

    func removeLocalRoot(_ root: LocalRoot) {
        try? localRootStore.remove(id: root.id)
        try? libraryStore.removeSource(kind: "local", sourceID: root.id)
        localRoots = localRootStore.roots
        reloadLibrary()
        libraryStatus = "已移除本地根目录 \(root.name)"
    }

    private func registerLocalRoot(_ url: URL) {
        let standardized = url.standardizedFileURL
        let name = standardized.lastPathComponent.isEmpty ? "本地文件夹" : standardized.lastPathComponent
        try? localRootStore.upsert(path: standardized.path, name: name)
        localRoots = localRootStore.roots
    }

    func cancelScan() {
        guard isScanningLibrary else { return }
        activeScanToken?.cancel()
        activeScanTask?.cancel()
        activeScanToken = nil
        activeScanTask = nil
        isScanningLibrary = false
        libraryStatus = "扫描已取消，媒体库保持原样"
    }

    private func performLocalScan(_ url: URL, token: ScanCancellationToken) async {
        isScanningLibrary = true
        scanProgress = 0
        libraryStatus = "正在扫描 \(url.lastPathComponent)…"
        do {
            let scanned = try await Task.detached(priority: .userInitiated) {
                try LibraryScanner.scanLocal(
                    directory: url,
                    token: token,
                    progress: { value in
                        Task { @MainActor in self.scanProgress = value }
                    }
                )
            }.value
            guard !token.isCancelled else { throw LibraryScanError.cancelled }
            let probed = MediaProbe.enrichLocalResolutions(scanned)
            let enriched = await enrichWithTMDB(probed)
            guard !token.isCancelled else { throw LibraryScanError.cancelled }
            try libraryStore.replace(source: enriched.library)
            reloadLibrary()
            let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
            let tmdbMatched = tmdbAvailable
                ? ((try? libraryStore.works())?.filter { $0.poster?.hasPrefix("remote:") == true }.count ?? 0)
                : 0
            libraryStatus = "已扫描 \(scanned.sourceName)：\(counts.works) 个作品" +
                (tmdbMatched > 0 ? "，TMDB 匹配 \(tmdbMatched)" : "")
        } catch LibraryScanError.cancelled {
            libraryStatus = "扫描已取消，媒体库保持原样"
        } catch {
            libraryStatus = "扫描失败：\(error.localizedDescription)"
        }
        if activeScanToken === token { isScanningLibrary = false }
    }

    var tmdbAvailable: Bool {
        MetadataAPIKeys.tmdb != nil
    }

    func tmdbImageURL(path: String?) -> URL? {
        tmdbClient()?.imageURL(path: path)
    }

    func searchTMDBCandidates(title: String, year: Int?, kind: LibraryKind) async -> [TMDBMatch] {
        guard let client = tmdbClient() else { return [] }
        return await client.candidates(title: title, year: year, kind: kind)
    }

    private func tmdbClient() -> TMDBClient? {
        guard let key = MetadataAPIKeys.tmdb else {
            return nil
        }
        let base = ProcessInfo.processInfo.environment["OPENFUSE_TMDB_BASE_URL"].flatMap(URL.init(string:))
            ?? URL(string: "https://api.themoviedb.org/3")!
        let image = ProcessInfo.processInfo.environment["OPENFUSE_TMDB_IMAGE_BASE"].flatMap(URL.init(string:))
            ?? URL(string: "https://image.tmdb.org/t/p/w500")!
        return TMDBClient(
            apiKey: key,
            baseURL: base,
            imageBaseURL: image,
            language: MetadataLanguage.current().tmdb
        )
    }

    private func omdbClient() -> OMDbClient? {
        guard let key = ProcessInfo.processInfo.environment["OPENFUSE_OMDB_API_KEY"], !key.isEmpty else {
            return nil
        }
        let base = ProcessInfo.processInfo.environment["OPENFUSE_OMDB_BASE_URL"].flatMap(URL.init(string:))
            ?? URL(string: "https://www.omdbapi.com/")!
        return OMDbClient(apiKey: key, baseURL: base)
    }

    /// Whole sources in the background; see `MetadataPrefetchController`.
    private(set) lazy var metadataPrefetch = MetadataPrefetchController(model: self)

    func metadataService() -> RemoteMetadataService {
        let language = MetadataLanguage.current()
        if let metadataServiceInstance, metadataServiceInstance.language == language {
            return metadataServiceInstance
        }
        // The language setting changed since the service was built. Directory
        // results held in memory were resolved in the old language, so they go;
        // the disk cache is keyed by language and those files stay valid.
        if metadataServiceInstance != nil {
            directoryMetadataCache.removeAll()
            directoryMetadataFailureDates.removeAll()
        }
        let service = RemoteMetadataService(
            tmdb: tmdbClient(),
            omdb: omdbClient(),
            cacheDirectory: supportDirectory.appendingPathComponent("MetadataCache", isDirectory: true),
            publicResolver: PublicMetadataService(language: language),
            language: language
        )
        metadataServiceInstance = service
        return service
    }

    /// Resolve the current WebDAV directory to TMDB/OMDb data. The request only
    /// contains the title/year/imdbID; the WebDAV URL, path and credentials are
    /// never sent to a metadata service.
    func loadDirectoryMetadata(
        source: WebDAVSource,
        path: String,
        entries: [RemoteEntry],
        force: Bool = false,
        refresh: MetadataRefresh = .whenStale
    ) async -> DirectoryMetadata? {
        let key = "\(source.id)|\(path)|\(MetadataLanguage.current().identifier)"
        if !force, let cached = directoryMetadataCache[key], cached.covers(entries.filter { !$0.isDirectory && $0.isPlayableVideo }) {
            if Self.isStaleFailure(cached, failedAt: directoryMetadataFailureDates[key]) {
                directoryMetadataCache.removeValue(forKey: key)
            } else {
                return cached
            }
        }
        guard let client = webdavClient(for: source) else { return nil }
        if force { directoryMetadataCache.removeValue(forKey: key) }

        let match = directoryMatchOverrides["\(source.id)|\(path)"]
        let service = metadataService()
        let metadata = await DirectoryMetadataResolver(service: service, reader: client, sourceID: source.id).metadata(
            path: path,
            entries: entries,
            override: libraryOverrides["webdav:\(source.id):\(path)"],
            matchTitle: match?.title,
            matchYear: match?.year,
            refresh: refresh
        )
        if let metadata {
            directoryMetadataCache[key] = metadata
            directoryMetadataFailureDates[key] = metadata.matchState == "networkFailure" ? Date() : nil
            metadataPrefetch.didLoad(
                metadata, sourceID: source.id, path: path, entries: entries, language: service.language.identifier
            )
        }
        return metadata
    }

    func forgetDirectoryMetadata(sourceID: String) {
        directoryMetadataCache = directoryMetadataCache.filter { !$0.key.hasPrefix(sourceID + "|") }
    }

    /// How long a `networkFailure` result stays in memory before the next visit
    /// resolves the directory again.
    static let metadataFailureTTL: TimeInterval = 5 * 60

    private static func isStaleFailure(_ metadata: DirectoryMetadata, failedAt: Date?) -> Bool {
        guard metadata.matchState == "networkFailure" else { return false }
        guard let failedAt else { return true }
        return Date().timeIntervalSince(failedAt) >= metadataFailureTTL
    }

    /// Re-resolves one directory after a failed match without discarding the
    /// rest of the source's cached metadata.
    func retryDirectoryMetadata(source: WebDAVSource, path: String, entries: [RemoteEntry]) async -> DirectoryMetadata? {
        let key = "\(source.id)|\(path)|\(MetadataLanguage.current().identifier)"
        directoryMetadataCache.removeValue(forKey: key)
        directoryMetadataFailureDates[key] = nil
        await metadataService().retryNow()
        return await loadDirectoryMetadata(source: source, path: path, entries: entries, force: true)
    }

    func setDirectoryMatch(source: WebDAVSource, path: String, title: String, year: Int?) {
        let key = "\(source.id)|\(path)"
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        directoryMatchOverrides[key] = DirectoryMatchOverride(
            title: trimmed.isEmpty ? nil : trimmed,
            year: year
        )
        if let data = try? JSONEncoder().encode(directoryMatchOverrides) {
            try? data.write(to: supportDirectory.appendingPathComponent("webdav-matches.json"), options: .atomic)
        }
    }

    func refreshDirectoryMetadata(source: WebDAVSource, path: String, entries: [RemoteEntry]) async -> DirectoryMetadata? {
        directoryMetadataCache.removeValue(forKey: "\(source.id)|\(path)|\(MetadataLanguage.current().identifier)")
        await metadataService().forgetSessionResults()
        await metadataService().retryNow()
        return await loadDirectoryMetadata(source: source, path: path, entries: entries, force: true, refresh: .force)
    }

    private func enrichWithTMDB(_ library: ScannedLibrary) async -> (library: ScannedLibrary, matched: Int) {
        guard let client = tmdbClient() else { return (library, 0) }
        return await LibraryMetadata.enrich(library, client: client)
    }

    func startJellyfinScan(_ source: JellyfinSource) {
        cancelScan()
        let token = ScanCancellationToken()
        activeScanToken = token
        activeScanTask = Task { await performJellyfinScan(source, token: token) }
    }

    func scanJellyfinSource(_ source: JellyfinSource) async {
        cancelScan()
        let token = ScanCancellationToken()
        activeScanToken = token
        await performJellyfinScan(source, token: token)
    }

    private func performJellyfinScan(_ source: JellyfinSource, token: ScanCancellationToken) async {
        guard let client = jellyfinClient(for: source) else {
            libraryStatus = "缺少 \(source.name) 的登录令牌"
            return
        }
        guard activeScanToken === token else { return }
        isScanningLibrary = true
        scanProgress = 0
        libraryStatus = "正在扫描 Jellyfin：\(source.name)…"
        do {
            let result = try await LibraryScanner.scanJellyfin(
                source: source,
                client: client,
                token: token,
                progress: { value in
                    Task { @MainActor in self.scanProgress = value }
                }
            )
            guard activeScanToken === token, !token.isCancelled else {
                throw LibraryScanError.cancelled
            }
            if result.hasTransientFailure {
                let names = result.transientFailures.map(\.libraryName).joined(separator: "、")
                libraryStatus = "Jellyfin \(source.name)：\(names) 读取不完整，已保留上次完整索引，可重试"
            } else {
                try libraryStore.replace(source: result.library)
                reloadLibrary()
                let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
                var status = "Jellyfin \(source.name)：\(counts.works) 个作品"
                if !result.revokedLibraryNames.isEmpty {
                    status += "，已移除无权访问的 \(result.revokedLibraryNames.joined(separator: "、"))"
                }
                libraryStatus = status
            }
        } catch LibraryScanError.cancelled {
            libraryStatus = "Jellyfin 扫描已取消，媒体库保持原样"
        } catch JellyfinError.unauthorized {
            try? libraryStore.removeSource(kind: source.kind, sourceID: source.id)
            reloadLibrary()
            libraryStatus = "Jellyfin \(source.name)：服务器撤回了访问权限，请重新登录该来源"
        } catch {
            libraryStatus = "Jellyfin 扫描失败：\(error.localizedDescription)，媒体库保持原样"
        }
        if activeScanToken === token {
            isScanningLibrary = false
            activeScanToken = nil
            activeScanTask = nil
        }
    }

    func startWebDAVScan(_ source: WebDAVSource) {
        cancelScan()
        let token = ScanCancellationToken()
        activeScanToken = token
        activeScanTask = Task { await performWebDAVScan(source, token: token) }
    }

    func scanWebDAVSource(_ source: WebDAVSource) async {
        let token = ScanCancellationToken()
        activeScanToken = token
        await performWebDAVScan(source, token: token)
    }

    private func performWebDAVScan(_ source: WebDAVSource, token: ScanCancellationToken) async {
        guard let client = webdavClient(for: source) else {
            libraryStatus = "缺少 \(source.name) 的密码"
            return
        }
        isScanningLibrary = true
        scanProgress = 0
        libraryStatus = "正在扫描 WebDAV：\(source.name)…"
        do {
            let scanned = try await LibraryScanner.scanWebDAV(
                source: source,
                client: client,
                posterCacheDirectory: supportDirectory.appendingPathComponent("PosterCache", isDirectory: true),
                token: token,
                progress: { value in
                    Task { @MainActor in self.scanProgress = value }
                }
            )
            let enriched = await enrichWithTMDB(scanned)
            // The source may have been removed while it was being scanned.
            guard !token.isCancelled, sources.contains(where: { $0.id == source.id }) else {
                throw LibraryScanError.cancelled
            }
            try libraryStore.replace(
                source: enriched.library,
                preservingRemotePrefixes: scanned.failedPaths
            )
            reloadLibrary()
            metadataPrefetch.didScan(source, rejectedPaths: scanned.rejectedPaths)
            let counts = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
            let tmdbMatched = tmdbAvailable
                ? ((try? libraryStore.works())?.filter { $0.poster?.hasPrefix("remote:") == true }.count ?? 0)
                : 0
            libraryStatus = "WebDAV \(source.name)：\(counts.works) 个作品" +
                (scanned.failedPaths.isEmpty ? "" : "，\(scanned.failedPaths.count) 个目录失败，已保留旧条目") +
                (tmdbMatched > 0 ? "，TMDB 匹配 \(tmdbMatched)" : "")
        } catch LibraryScanError.cancelled {
            libraryStatus = "扫描已取消，媒体库保持原样"
        } catch {
            libraryStatus = "WebDAV 扫描失败：\(error.localizedDescription)"
        }
        if activeScanToken === token { isScanningLibrary = false }
    }

    func librarySeasons(workID: String) -> [LibrarySeason] {
        (try? libraryStore.seasons(workID: workID)) ?? []
    }

    func libraryEpisodes(workID: String, seasonID: String? = nil) -> [LibraryEpisode] {
        (try? libraryStore.episodes(workID: workID, seasonID: seasonID)) ?? []
    }

    func libraryVersions(itemID: String) -> [LibraryVersion] {
        (try? libraryStore.versions(itemID: itemID)) ?? []
    }

    func work(id: String) -> LibraryWork? {
        libraryWorks.first { $0.id == id }
    }

    func rebuildLibraryGroups() {
        let groups = Dictionary(grouping: libraryWorks) { work in
            libraryOverrides[work.id]?.mergeGroupID ?? work.mergeKey
        }
        libraryGroups = groups.map { key, works in
            let sorted = works.sorted { lhs, rhs in
                let left = preference(lhs), right = preference(rhs)
                if left != right { return left > right }
                if lhs.episodeCount != rhs.episodeCount { return lhs.episodeCount > rhs.episodeCount }
                return lhs.id < rhs.id
            }
            return LibraryGroup(id: sorted[0].id, key: key, primary: sorted[0], works: sorted)
        }.sorted { $0.primary.sortTitle.localizedStandardCompare($1.primary.sortTitle) == .orderedAscending }
    }

    private func preference(_ work: LibraryWork) -> Int {
        switch work.sourceKind {
        case "jellyfin", "emby": return 3
        case "local": return 2
        case "webdav": return 1
        case "smb": return 2
        default: return 0
        }
    }

    var visibleLibraryGroups: [LibraryGroup] {
        var groups = libraryGroups
        if let libraryKindFilter {
            groups = groups.filter { $0.primary.kind == libraryKindFilter }
        }
        if libraryWatchFilter != .all {
            groups = groups.filter { group in
                switch libraryWatchFilter {
                case .all: return true
                case .unwatched: return watchState(for: group) == .unwatched
                case .inProgress: return watchState(for: group) == .inProgress
                case .watched: return watchState(for: group) == .watched
                }
            }
        }
        if libraryResolutionFilter != .all {
            groups = groups.filter { group in
                guard let resolution = resolutionHeight(for: group) else { return false }
                switch libraryResolutionFilter {
                case .all: return true
                case .uhd: return resolution >= 2000
                case .hd1080: return resolution >= 1000 && resolution < 2000
                case .hd720: return resolution >= 700 && resolution < 1000
                }
            }
        }
        let query = librarySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            groups = groups.filter { group in
                group.works.contains {
                    $0.title.localizedCaseInsensitiveContains(query)
                        || ($0.groupingTitle ?? "").localizedCaseInsensitiveContains(query)
                        || ($0.overview ?? "").localizedCaseInsensitiveContains(query)
                }
            }
        }
        switch librarySort {
        case .title:
            groups.sort { $0.primary.sortTitle.localizedStandardCompare($1.primary.sortTitle) == .orderedAscending }
        case .year:
            groups.sort { ($0.primary.year ?? 0) > ($1.primary.year ?? 0) }
        case .added:
            groups.sort { $0.primary.addedAt > $1.primary.addedAt }
        case .episodes:
            groups.sort { $0.primary.episodeCount > $1.primary.episodeCount }
        case .recentlyPlayed:
            groups.sort {
                let left = lastPlayedAt(for: $0) ?? .distantPast
                let right = lastPlayedAt(for: $1) ?? .distantPast
                if left == right {
                    return $0.primary.sortTitle.localizedStandardCompare($1.primary.sortTitle) == .orderedAscending
                }
                return left > right
            }
        }
        return groups
    }

    func watchState(for group: LibraryGroup) -> LibraryWatchState {
        let records = Dictionary(uniqueKeysWithValues: store.allRecords().map { ($0.mediaPath, $0) })
        var episodes: [String: [LibraryEpisode]] = [:]
        for work in group.works {
            for episode in libraryEpisodes(workID: work.id) {
                let key = "\(episode.seasonNumber)|\(episode.episodeNumber)"
                episodes[key, default: []].append(episode)
            }
        }
        guard !episodes.isEmpty else { return .unwatched }
        var watched = 0
        var inProgress = 0
        for variants in episodes.values {
            var best: PlaybackRecord?
            for episode in variants {
                if let record = playbackRecord(for: episode, records: records) {
                    if best == nil || record.lastPlayedAt > best!.lastPlayedAt { best = record }
                }
            }
            if let best {
                if best.isFinished { watched += 1 }
                else if best.position > 0 { inProgress += 1 }
            }
        }
        if inProgress > 0 { return .inProgress }
        if watched == episodes.count { return .watched }
        if watched > 0 { return .inProgress }
        return .unwatched
    }

    func lastPlayedAt(for group: LibraryGroup) -> Date? {
        let records = store.allRecords()
        var latest: Date?
        for work in group.works {
            for episode in libraryEpisodes(workID: work.id) {
                if let record = playbackRecord(for: episode, records: Dictionary(uniqueKeysWithValues: records.map { ($0.mediaPath, $0) })),
                   latest == nil || record.lastPlayedAt > latest! {
                    latest = record.lastPlayedAt
                }
            }
        }
        return latest
    }

    func resolutionHeight(for group: LibraryGroup) -> Int? {
        var heights: [Int] = []
        for work in group.works {
            for episode in libraryEpisodes(workID: work.id) {
                for version in libraryVersions(itemID: episode.id) {
                    if let height = resolutionHeight(version) { heights.append(height) }
                }
            }
        }
        return heights.max()
    }

    private func resolutionHeight(_ version: LibraryVersion) -> Int? {
        let text = [version.resolution, version.name, version.container].compactMap { $0 }.joined(separator: " ")
        let upper = text.uppercased()
        if upper.contains("4K") || upper.contains("2160") { return 2160 }
        if upper.contains("1080") { return 1080 }
        if upper.contains("720") { return 720 }
        if upper.contains("480") || upper.contains("SD") { return 480 }
        if let match = text.range(of: #"(\d{3,4})[pP]"#, options: .regularExpression) {
            return Int(text[match].dropLast())
        }
        return nil
    }

    private func playbackRecord(for episode: LibraryEpisode, records: [String: PlaybackRecord]) -> PlaybackRecord? {
        if let fileURL = episode.fileURL {
            let path = URL(string: fileURL)?.path ?? fileURL
            if let record = records[path] { return record }
        }
        for version in libraryVersions(itemID: episode.id) {
            if version.sourceKind == "webdav", let path = version.remotePath ?? episode.remotePath {
                let key = "webdav://\(version.sourceID)/\(path)"
                if let record = records[key] { return record }
            }
            if version.sourceKind == "jellyfin" || version.sourceKind == "emby" {
                let itemID = episode.serverID ?? version.remotePath ?? episode.remotePath ?? ""
                let prefix = "\(version.sourceKind)://\(version.sourceID)/\(itemID)/"
                if let record = records.first(where: { $0.key.hasPrefix(prefix) })?.value {
                    return record
                }
            }
        }
        return nil
    }

    /// Latest playback record of each episode, keyed by `MergedLibraryEpisode.id`.
    /// The detail page reads it once per visit instead of once per row.
    func playbackRecords(for episodes: [MergedLibraryEpisode]) -> [String: PlaybackRecord] {
        let records = Dictionary(store.allRecords().map { ($0.mediaPath, $0) }, uniquingKeysWith: { $1 })
        var result: [String: PlaybackRecord] = [:]
        for episode in episodes {
            result[episode.id] = episode.versions
                .compactMap { playbackRecord(for: $0.episode, records: records) }
                .max { $0.lastPlayedAt < $1.lastPlayedAt }
        }
        return result
    }

    func group(for work: LibraryWork) -> LibraryGroup? {
        if let direct = libraryGroups.first(where: { $0.works.contains { $0.id == work.id } }) {
            return direct
        }
        return libraryGroups.first { $0.key == work.mergeKey }
    }

    func currentWork(id: String) -> LibraryWork? {
        libraryWorks.first { $0.id == id }
    }

    func override(for workID: String) -> LibraryOverride? {
        libraryOverrides[workID]
    }

    func setOverride(
        workID: String,
        title: String?,
        year: Int?,
        overview: String?,
        poster: String?
    ) {
        let existing = libraryOverrides[workID]
        // A downloaded field the user left alone is not a correction: saved as
        // one it would no longer update or follow the language, and a title
        // would change which works are grouped together.
        let shown = worksWithDownloads.contains(workID) ? currentWork(id: workID) : nil
        func edited<Value: Equatable>(_ value: Value?, _ earlier: Value?, _ current: Value?) -> Value? {
            shown != nil && earlier == nil && value == current ? nil : value
        }
        let override = LibraryOverride(
            workID: workID,
            title: edited(title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, existing?.title, shown?.title),
            year: edited(year, existing?.year, shown?.year),
            overview: edited(
                overview?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, existing?.overview,
                shown?.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            poster: edited(normalizePoster(poster), existing?.poster, shown?.poster),
            mergeGroupID: existing?.mergeGroupID
        )
        if override.title == nil, override.year == nil, override.overview == nil,
           override.poster == nil, override.mergeGroupID == nil {
            clearOverride(workID: workID, includingEpisodes: false)
            return
        }
        do {
            try libraryOverrideStore.upsert(override)
            libraryOverrides[workID] = override
            reloadLibrary()
            if let updated = currentWork(id: workID) {
                route = .library(updated)
            }
        } catch {
            libraryStatus = "保存纠错失败：\(error.localizedDescription)"
        }
    }

    private func normalizePoster(_ input: String?) -> String? {
        guard let value = input?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("jellyfin:") || value.hasPrefix("file:") || value.hasPrefix("remote:") {
            return value
        }
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return PosterRef.remote(value)
        }
        if FileManager.default.fileExists(atPath: value) {
            return PosterRef.file(value)
        }
        return nil
    }

    func groupKey(for work: LibraryWork) -> String {
        libraryOverrides[work.id]?.mergeGroupID ?? work.mergeKey
    }

    func mergeWork(_ work: LibraryWork, into target: LibraryWork) {
        guard work.kind == target.kind else {
            libraryStatus = "只能合并同类型作品（电影合并电影、剧集合并剧集）"
            return
        }
        let key = groupKey(for: target)
        guard key != groupKey(for: work) else { return }
        upsertGrouping(workID: work.id, mergeGroupID: key)
    }

    func splitWork(_ work: LibraryWork) {
        upsertGrouping(workID: work.id, mergeGroupID: "split:\(work.id)")
    }

    func clearGrouping(workID: String) {
        upsertGrouping(workID: workID, mergeGroupID: nil)
    }

    private func upsertGrouping(workID: String, mergeGroupID: String?) {
        let existing = libraryOverrides[workID]
        let override = LibraryOverride(
            workID: workID,
            title: existing?.title,
            year: existing?.year,
            overview: existing?.overview,
            poster: existing?.poster,
            mergeGroupID: mergeGroupID
        )
        do {
            if override.title == nil, override.year == nil, override.overview == nil,
               override.poster == nil, override.mergeGroupID == nil {
                try libraryOverrideStore.remove(workID: workID)
                libraryOverrides.removeValue(forKey: workID)
            } else {
                try libraryOverrideStore.upsert(override)
                libraryOverrides[workID] = override
            }
            reloadLibrary()
            if let updated = currentWork(id: workID) {
                route = .library(updated)
            }
        } catch {
            libraryStatus = "保存分组失败：\(error.localizedDescription)"
        }
    }

    func clearOverride(workID: String, includingEpisodes: Bool = true) {
        do {
            // Also what was corrected while an episode was still listed as a film.
            let episodes = includingEpisodes ? libraryEpisodes(workID: workID).compactMap(\.filmID) : []
            for id in [workID] + episodes where libraryOverrides[id] != nil {
                try libraryOverrideStore.remove(workID: id)
                libraryOverrides.removeValue(forKey: id)
            }
            reloadLibrary()
            if let updated = currentWork(id: workID) {
                route = .library(updated)
            }
        } catch {
            libraryStatus = "清除纠错失败：\(error.localizedDescription)"
        }
    }

    func findWork(matching query: String) -> LibraryWork? {
        if let direct = libraryWorks.first(where: { $0.id == query }) { return direct }
        return libraryGroups.first {
            $0.primary.title.localizedCaseInsensitiveContains(query)
                || $0.works.contains { $0.title.localizedCaseInsensitiveContains(query) }
        }?.primary
    }

    @discardableResult
    func playLibraryEpisode(id: String, versionIndex: Int? = nil) -> Bool {
        for work in libraryWorks {
            let seasons = librarySeasons(workID: work.id)
            let episode: LibraryEpisode?
            if seasons.isEmpty {
                episode = libraryEpisodes(workID: work.id).first(where: { $0.id == id })
            } else {
                episode = seasons.lazy
                    .compactMap { self.libraryEpisodes(workID: work.id, seasonID: $0.id).first(where: { $0.id == id }) }
                    .first
            }
            guard let episode else { continue }
            let versions = libraryVersions(itemID: episode.id)
            let version = versionIndex.flatMap { versions.indices.contains($0) ? versions[$0] : nil }
            playLibrary(work: work, episode: episode, version: version)
            return true
        }
        return false
    }

    func writeLibraryReport(to url: URL) {
        let raw = (try? libraryStore.counts()) ?? (works: 0, episodes: 0)
        var payload: [String: Any] = [
            "works": libraryWorkCount,
            "episodes": libraryEpisodeCount,
            "rawWorks": raw.works,
            "rawEpisodes": raw.episodes,
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "status": libraryStatus ?? "",
        ]
        payload["visible"] = visibleLibraryGroups.map { $0.primary.title }
        payload["groups"] = libraryGroups.map { group -> [String: Any] in
            [
                "key": group.key,
                "primary": group.primary.title,
                "sources": group.sourceKinds,
                "workIDs": group.works.map(\.id),
            ]
        }
        payload["merged"] = libraryGroups.map { group -> [String: Any] in
            let episodes = mergedEpisodes(for: group)
            return [
                "key": group.key,
                "title": group.primary.title,
                "sources": group.sourceKinds,
                "episodes": episodes.map { episode -> [String: Any] in
                    [
                        "season": episode.seasonNumber,
                        "episode": episode.episodeNumber,
                        "title": episode.title,
                        "overview": episode.overview ?? "",
                        "versions": episode.versions.map { $0.label },
                    ]
                },
            ]
        }
        payload["items"] = libraryWorks.map { work -> [String: Any] in
            let seasons = librarySeasons(workID: work.id)
            let episodes = libraryEpisodes(workID: work.id)
            return [
                "id": work.id,
                "kind": work.kind.rawValue,
                "title": work.title,
                "year": work.year ?? 0,
                "overview": work.overview ?? "",
                "sourceKind": work.sourceKind,
                "sourceID": work.sourceID,
                "poster": work.poster ?? "",
                "overridden": libraryOverrides[work.id] != nil,
                "seasons": seasons.map { ["id": $0.id, "number": $0.number, "title": $0.title] },
                "episodes": episodes.map { episode -> [String: Any] in
                    [
                        "id": episode.id,
                        "season": episode.seasonNumber,
                        "episode": episode.episodeNumber,
                        "title": episode.title,
                        "sourceKind": episode.sourceKind,
                        "fileURL": episode.fileURL ?? "",
                        "remotePath": episode.remotePath ?? "",
                        "versions": libraryVersions(itemID: episode.id).map { version in
                            [
                                "id": version.id,
                                "name": version.name,
                                "resolution": version.resolution ?? "",
                                "dynamicRange": version.dynamicRange ?? "",
                                "contentKey": version.contentKey ?? "",
                                "fileURL": version.fileURL ?? "",
                                "mediaSourceID": version.mediaSourceID ?? "",
                            ]
                        },
                    ]
                },
            ]
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
            print("[OpenFuse] wrote library report to \(url.path)")
        }
    }

    func jellyfinPosterURL(sourceID: String, itemID: String, tag: String?, maxWidth: Int = 360) -> URL? {
        guard let source = jellyfinSources.first(where: { $0.id == sourceID }),
              let client = jellyfinClient(for: source)
        else { return nil }
        return client.imageURL(itemID: itemID, tag: tag, maxWidth: maxWidth)
    }

    func mergedEpisodes(for group: LibraryGroup) -> [MergedLibraryEpisode] {
        (try? LibraryAggregation.mergedEpisodes(
            group: group, store: libraryStore, metadataLanguage: MetadataLanguage.current().identifier,
            overrides: libraryOverrides
        )) ?? []
    }

    func playMergedVersion(_ version: MergedLibraryVersion) {
        playLibrary(work: version.work, episode: version.episode, version: version.version)
    }

    private func openPlexItem(
        source: PlexSource,
        token: String,
        ratingKey: String,
        partKey: String,
        title: String,
        duration: Double
    ) async {
        let session = beginPlaybackSession()
        guard !ratingKey.isEmpty,
              let url = PlexClient(source: source, token: token).streamURL(partKey: partKey) else {
            libraryStatus = "Plex 条目地址无效"
            return
        }
        let client = PlexClient(source: source, token: token)
        let metadata = try? await client.metadata(ratingKey: ratingKey)
        let cache = supportDirectory.appendingPathComponent("SubtitleCache", isDirectory: true)
        let subtitles: [SubtitleTrack]
        if let metadata {
            subtitles = await PlexSubtitle.tracks(
                for: metadata,
                partKey: partKey,
                client: client,
                cacheDirectory: cache
            )
        } else {
            subtitles = []
        }
        guard sessionIsCurrent(session) else { return }
        let media = MediaItem.plex(
            source: source,
            title: title,
            ratingKey: ratingKey,
            partKey: partKey,
            size: 0,
            duration: duration,
            token: token,
            url: url,
            subtitles: subtitles
        )
        startPlayer(with: media)
    }

    func playLibrary(work: LibraryWork, episode: LibraryEpisode, version: LibraryVersion? = nil) {
        let version = version ?? libraryVersions(itemID: episode.id).first
        switch work.sourceKind {
        case "jellyfin", "emby":
            guard let source = jellyfinSources.first(where: { $0.id == work.sourceID }) else {
                libraryStatus = "Jellyfin 来源已被移除"
                return
            }
            let itemID = episode.serverID ?? episode.remotePath ?? ""
            Task {
                await openJellyfinItem(
                    source: source,
                    itemID: itemID,
                    preferredMediaSourceID: version?.mediaSourceID
                )
            }
        case "smb":
            guard let source = smbSources.first(where: { $0.id == work.sourceID }),
                  let path = version?.remotePath ?? episode.remotePath else {
                libraryStatus = "SMB 来源已被移除"
                return
            }
            Task { await openSMBItem(source: source, path: path, title: episode.title) }
        case "plex":
            guard let source = plexSources.first(where: { $0.id == work.sourceID }),
                  let token = plexToken(for: source),
                  let partKey = version?.remotePath ?? episode.remotePath,
                  let url = PlexClient(source: source, token: token).streamURL(partKey: partKey)
            else {
                libraryStatus = "Plex 来源或 token 已失效"
                return
            }
            Task {
                await openPlexItem(
                    source: source,
                    token: token,
                    ratingKey: episode.serverID ?? "",
                    partKey: partKey,
                    title: episode.title,
                    duration: episode.runtime
                )
            }
        case "webdav":
            guard let source = sources.first(where: { $0.id == work.sourceID }),
                  let path = episode.remotePath ?? version?.remotePath
            else {
                libraryStatus = "WebDAV 来源已被移除"
                return
            }
            Task { await openRemote(source: source, path: path) }
        default:
            if let fileURL = episode.fileURL ?? version?.fileURL, let url = URL(string: fileURL) {
                open(url: url)
            } else {
                libraryStatus = "找不到本地文件"
            }
        }
    }

    /// Manual acceptance helpers: write evidence into
    /// `<support>/Acceptance/` so the screenshots and JSON never carry secrets
    /// and never land in the repository.
    private static func acceptanceStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }

    func autoplayDebugLog(_ message: String) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_AUTOPLAY"] == "1" else { return }
        let url = acceptanceDirectory().appendingPathComponent("autoplay.log")
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    func acceptanceDirectory() -> URL {
        let dir = supportDirectory.appendingPathComponent("Acceptance", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    /// Jump to a user-typed time (`mm:ss`, `h:mm:ss` or plain seconds). The
    /// player's in-window scrubber is hard to hit with an accessibility click,
    /// so the menu bar offers the same action with a text field.
    func performSeekPrompt() {
        let raw = seekPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = Self.parseTimecode(raw), let player else { return }
        player.seek(to: seconds)
        seekPromptText = ""
        showSeekPrompt = false
    }

    static func parseTimecode(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map(String.init)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total: Double = 0
        for part in parts {
            guard let value = Double(part.replacingOccurrences(of: ",", with: ".")) else { return nil }
            total = total * 60 + value
        }
        return total >= 0 ? total : nil
    }

    func savePlayerEvidence(label: String = "player") -> URL? {
        guard let player else { return nil }
        let dir = acceptanceDirectory()
        let stamp = Self.acceptanceStamp()
        let frame = dir.appendingPathComponent("\(label)-\(stamp)-frame.png")
        player.captureScreenshot(to: frame)
        let report = dir.appendingPathComponent("\(label)-\(stamp)-report.json")
        writeTestReport(to: report)
        player.statusMessage = "已保存画面与报告"
        return frame
    }

    @discardableResult
    func saveUIEvidence(label: String = "ui") -> URL? {
        let url = acceptanceDirectory().appendingPathComponent("\(label)-\(Self.acceptanceStamp()).png")
        captureUI(to: url)
        statusMessage = "已保存界面截图"
        return url
    }

    /// Captures the window as the window server presents it, including the
    /// Core Animation video layer and the titlebar. Used by acceptance runs to
    /// verify on-screen colours and subtitles (the FBO capture bypasses Core
    /// Animation's colour management).
    func captureWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.windowNumber > 0 }),
              let image = CGWindowListCreateImage(
                .null,
                .optionIncludingWindow,
                CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
              )
        else {
            FileHandle.standardError.write(Data("window capture failed\n".utf8))
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
            print("[OpenFuse] wrote window capture to \(url.path)")
        }
    }

    /// Whole-screen capture from inside the app. Needed for screenshots that
    /// include a popover (a separate window) above the player; an app may
    /// capture its own windows without the external Screen Recording grant.
    func captureScreen(to url: URL) {
        guard let image = CGWindowListCreateImage(
            .infinite,
            .optionOnScreenOnly,
            kCGNullWindowID,
            [.bestResolution]
        ) else {
            FileHandle.standardError.write(Data("screen capture failed (no permission or display asleep)\n".utf8))
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
            print("[OpenFuse] wrote screen capture to \(url.path)")
        }
    }

    func captureUI(to url: URL, preferKeyWindow: Bool = false) {
        let visible = NSApp.windows.filter { $0.isVisible && $0.frame.width > 200 && $0.frame.height > 200 }
        let capturePopover = ProcessInfo.processInfo.environment["OPENFUSE_CAPTURE_POPOVER"] == "1"
        let window = (preferKeyWindow ? NSApp.keyWindow : nil)
            ?? (capturePopover
                ? visible.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                : nil)
            ?? visible.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            ?? NSApp.keyWindow ?? NSApp.windows.first
        guard let window, let view = window.contentView else { return }
        if capturePopover {
            print("[OpenFuse] popover frame=\(NSStringFromRect(window.frame)) number=\(window.windowNumber)")
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
            print("[OpenFuse] wrote UI capture to \(url.path)")
        }
    }

    /// Name of the sheet the acceptance script can close with Esc. Empty when
    /// none of the model-owned forms is up.
    var acceptanceSheetName: String {
        if showAddSource { return "addSource" }
        if showAddJellyfin { return "addJellyfin" }
        if showSettings { return "settings" }
        if passwordUpdateSource != nil { return "password" }
        if showSeekPrompt { return "seek" }
        return ""
    }

    func writeTestReport(to url: URL) {
        let sheet = acceptanceSheetName
        let canNext = player?.canPlayNextEpisode ?? false
        let canPrev = player?.canPlayPreviousEpisode ?? false
        guard let player else {
            writeReport([
                "app": "OpenFuse",
                "sheet": sheet,
                "canPlayNextEpisode": canNext,
                "canPlayPreviousEpisode": canPrev,
            ], to: url)
            return
        }
        var report: [String: Any] = [
            "app": "OpenFuse",
            "sheet": sheet,
            "canPlayNextEpisode": canNext,
            "canPlayPreviousEpisode": canPrev,
            "engine": "libmpv",
            "mpv": player.engine.getPropertyString("mpv-version") ?? "unknown",
            "file": player.url.absoluteString,
            "title": player.title,
            "headingTitle": player.heading.title,
            "headingDetail": player.heading.detail ?? "",
            "showControls": player.showControls,
            "chromeHolds": player.chromeHoldReasons,
            "panelOrigin": NSStringFromPoint(player.lastPanelOrigin),
            "panelSize": NSStringFromSize(player.lastPanelSize),
            "panelContainer": NSStringFromSize(player.lastPanelContainerSize),
            "sourceKind": player.item.sourceKind ?? "local",
            "sourceName": player.item.sourceName ?? "本地文件",
            "sourceID": player.item.sourceID ?? "",
            "remotePath": player.item.remotePath ?? "",
            "duration": player.duration,
            "position": player.position,
            "paused": player.isPaused,
            "videoCodec": player.engine.snapshot.tracks.first(where: { $0.type == "video" }).map { track in
                [track.codec, track.profile].compactMap { $0 }.joined(separator: " / ")
            } ?? "",
            "videoDescription": player.engine.snapshot.tracks.first(where: { $0.type == "video" })?.codecDescription ?? "",
            "audioCodec": player.engine.getPropertyString("audio-codec-name") ?? "",
            "audioChannels": player.engine.getPropertyString("audio-params/channel-count") ?? "",
            "hwdecCurrent": player.engine.getPropertyString("hwdec-current") ?? "",
            "audioParams": player.engine.getPropertyString("audio-params") ?? "",
            "audioOutParams": player.engine.getPropertyString("audio-out-params") ?? "",
            "currentAO": player.engine.getPropertyString("current-ao") ?? "",
            "currentVO": player.engine.getPropertyString("current-vo") ?? "",
            "isFullScreen": NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false,
            "appActive": NSApp.isActive,
            "windowOccluded": NSApp.keyWindow.map { !$0.occlusionState.contains(.visible) } ?? true,
            "screenVisibleFrame": NSStringFromRect(NSApp.keyWindow?.screen?.visibleFrame ?? .zero),
            "alwaysOnTop": self.isAlwaysOnTop,
            "windowLevel": NSApp.keyWindow?.level.rawValue ?? 0,
            "windowScaleLastAction": self.windowScaleLastAction,
            "windowScaleContentSize": self.windowScaleContentSize,
            "windowAppearance": NSApp.keyWindow?.appearance?.name.rawValue ?? "system",
            "windowFrame": NSStringFromRect(NSApp.keyWindow?.frame ?? .zero),
            "videoOutParams": player.engine.getPropertyString("video-out-params") ?? "",
            "toneMapping": player.engine.getPropertyString("tone-mapping") ?? "",
            "hdrComputePeak": player.engine.getPropertyString("hdr-compute-peak") ?? "",
            "videoPrimaries": player.engine.getPropertyString("video-params/primaries") ?? "",
            "videoGamma": player.engine.getPropertyString("video-params/gamma") ?? "",
            "videoSigPeak": player.engine.getPropertyString("video-params/sig-peak") ?? "",
            "targetColorspaceHint": player.engine.getPropertyString("target-colorspace-hint") ?? "",
            "audioDevice": player.selectedAudioDeviceID,
            "audioDeviceActive": player.engine.getPropertyString("audio-device") ?? "",
            "screenEDR": NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1,
            "selectedSubtitle": player.selectedSubtitleID ?? "off",
            "subDelay": player.subtitleDelay,
            "subDelaySummary": player.subtitleDelaySummary,
            "subSpeed": player.engine.getPropertyString("sub-speed") ?? "nil",
            "subDelayMPV": player.engine.getPropertyString("sub-delay") ?? "nil",
            "mpvTimePos": player.engine.timePosition ?? -1,
            "subDelayTrack": player.selectedSubtitleID ?? "off",
            "folderCount": player.folderVideos.count,
            "folderLabel": player.folderLabel,
            "folderShowList": player.showFolderList,
            "currentFolderVideoID": player.currentFolderVideoID ?? "",
            "folderTitles": player.folderVideos.map(\.rowTitle),
            "folderSubtitles": player.folderVideos.map(\.subtitle),
            "folderThumbnails": player.folderVideos.compactMap(\.thumbnailURL),
            "folderOverviews": player.folderVideos.compactMap(\.overview),
            "mpvSid": player.engine.getPropertyString("sid") ?? "nil",
            "subVisibility": player.engine.getPropertyString("sub-visibility") ?? "nil",
            "subText": player.engine.getPropertyString("sub-text") ?? "",
            "subAssOverride": player.engine.getPropertyString("sub-ass-override") ?? "nil",
            "subUseMargins": player.engine.getPropertyString("sub-use-margins") ?? "nil",
            "osdLevel": player.engine.getPropertyString("osd-level") ?? "nil",
            "blendSubtitles": player.engine.getPropertyString("blend-subtitles") ?? "nil",
            "cacheSpeedBytes": player.cacheSpeed,
            "cacheUsedBytes": player.cacheBytes,
            "bufferingPercent": player.bufferingPercent,
            "isBuffering": player.isBuffering,
            "isSeeking": player.isSeeking,
            "loadingStage": player.loadingStage.map { "\($0)" } ?? "",
            "loadingBytesPerSecond": player.transferReading.bytesPerSecond as Any? ?? NSNull(),
            "loadingStageBytes": player.transferReading.stageBytes,
            "loadingText": player.loadingStage.map(player.loadingDetail) ?? "",
            "isOpening": player.isOpening,
            "bufferedEnd": player.clock.buffered,
            "cacheSecsOption": player.engine.getPropertyString("cache-secs") ?? "",
            "bufferedRanges": player.clock.bufferedRanges.map { ["start": $0.start, "end": $0.end] },
            "cacheStateRaw": player.engine.getPropertyString("demuxer-cache-state") ?? "",
            "volume": player.volume,
            "hasSpeedSample": player.hasSpeedSample,
            "isNetworkSource": player.isNetworkSource,
            "isNetworkStalled": player.isNetworkStalled,
            "isReconnecting": player.isReconnecting,
            "userPaused": player.userPaused,
            "thumbnailCacheCount": player.thumbnails.cacheCount,
            "thumbnailLastTime": player.thumbnails.lastTime as Any,
            "thumbnailLastBytes": player.thumbnails.lastBytes,
            "thumbnailLastSource": player.thumbnails.lastSource,
            "thumbnailLastElapsedMs": player.thumbnails.lastElapsedMs,
            "thumbnailDiskHits": player.thumbnails.diskHits,
            "thumbnailTrickplayHits": player.thumbnails.trickplayHits,
            "thumbnailMergedRequests": player.thumbnails.mergedRequests,
            "thumbnailBenchmarkSamples": player.thumbnailBenchmarkSamples,
            "thumbnailBenchmarkP50": player.thumbnailBenchmarkP50,
            "thumbnailBenchmarkP95": player.thumbnailBenchmarkP95,
            "thumbnailBenchmarkHotP95": player.thumbnailBenchmarkHotP95,
            "currentVolumeProperty": player.engine.getPropertyString("volume") ?? "nil",
            "selectedAudio": player.selectedAudioID ?? "default",
            "libraryStatus": libraryStatus ?? "",
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "arguments": CommandLine.arguments,
            "logs": Array(player.logs.suffix(40)),
        ]
        report["subtitles"] = player.subtitleTracks.map { track -> [String: Any] in
            [
                "id": track.id,
                "name": track.displayName,
                "language": track.language ?? "und",
                "format": track.format.rawValue,
                "source": track.source.rawValue,
                "engineID": track.engineID ?? -1,
            ]
        }
        report["audio"] = player.audioTracks.map { track -> [String: Any] in
            [
                "id": track.id,
                "name": track.displayName,
                "codec": track.codec ?? "",
                "channels": track.channels ?? 0,
                "label": track.technicalLabel,
                "engineID": track.engineID ?? -1,
            ]
        }
        for (key, value) in player.engine.renderStats {
            report[key] = value
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
            print("[OpenFuse] wrote report to \(url.path)")
        }
    }
    // MARK: - IINA-style window management

    /// The player uses one WindowGroup window for the library and the player;
    /// when the player is active the key/main window is the one to manage.
    private var playerWindow: NSWindow? {
        if let key = NSApp.keyWindow, key.canBecomeMain { return key }
        return NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    func installWindowStateObservers() {
        guard windowStateObservers.isEmpty else { return }
        let center = NotificationCenter.default
        windowStateObservers.append(center.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = note.object as? NSWindow,
                      window === self.playerWindow else { return }
                self.isPlayerFullScreen = true
            }
        })
        windowStateObservers.append(center.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = note.object as? NSWindow,
                      window === self.playerWindow else { return }
                self.isPlayerFullScreen = false
            }
        })
    }

    func togglePlayerFullScreen() {
        guard let window = playerWindow else { return }
        window.toggleFullScreen(nil)
    }

    /// ⌘3: fill the current screen's visibleFrame with the whole player window.
    /// This is not native fullscreen; title bar, traffic lights and the space
    /// reserved for menu bar/Dock remain. From native fullscreen, wait for
    /// AppKit's exit notification before applying the frame.
    func maximizePlayerWindow() {
        guard let window = playerWindow, let screen = window.screen ?? NSScreen.main else { return }
        if window.styleMask.contains(.fullScreen) {
            // Observe the concrete window rather than relying on the dynamic
            // key-window lookup, which can point at another window during the
            // fullscreen transition.
            var observer: NSObjectProtocol?
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                if let observer { NotificationCenter.default.removeObserver(observer) }
                self?.pendingMaximizeAfterFullscreen = false
                DispatchQueue.main.async { self?.maximizePlayerWindow() }
            }
            pendingMaximizeAfterFullscreen = true
            window.toggleFullScreen(nil)
            return
        }
        let visible = screen.visibleFrame
        window.setFrame(visible, display: true, animate: false)
        isPlayerFullScreen = false
        windowScaleLastAction = "maximize"
        windowScaleContentSize = "\(Int(visible.width))x\(Int(visible.height))"
        PlaybackTrace.mark("window.maximize \(windowScaleContentSize)")
    }

    func toggleAlwaysOnTop() {
        guard let window = playerWindow else { return }
        isAlwaysOnTop.toggle()
        window.level = isAlwaysOnTop ? .floating : .normal
    }

    /// IINA window-size commands: ⌘0 half, ⌘1 normal (native video size),
    /// ⌘2 double, ⌘4 fit-to-screen, ⌘- smaller, ⌘= bigger. ⌘3 is handled by
    /// maximizePlayerWindow() and is intentionally not a fullscreen toggle.
    func applyWindowScale(_ action: WindowScaleAction) {
        guard let window = playerWindow, let screen = window.screen ?? NSScreen.main else { return }

        // Leave fullscreen first; applying a content size during the transition
        // is ignored by AppKit.
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.applyWindowScale(action)
            }
            return
        }

        let visible = screen.visibleFrame
        let maxContent = CGSize(
            width: max(480, visible.width - 60),
            height: max(300, visible.height - 110)
        )
        let current = window.contentView?.bounds.size ?? window.frame.size
        let video = player?.engine.videoSize()
        let target = WindowScaleMath.targetSize(
            action: action,
            videoSize: video,
            current: current,
            maxContent: maxContent
        )

        window.setContentSize(target)
        let frame = window.frame
        let origin = NSPoint(
            x: visible.midX - frame.width / 2,
            y: visible.midY - frame.height / 2
        )
        window.setFrameOrigin(origin)

        windowScaleLastAction = action.rawValue
        windowScaleContentSize = "\(Int(target.width))x\(Int(target.height))"
        PlaybackTrace.mark("window.scale \(action.rawValue) \(windowScaleContentSize)")
    }

    /// Builds the same-folder list at player start. Local files scan their
    /// direct parent; WebDAV reuses the siblings PROPFIND already returned by
    /// the open path. No network request is made here.
    private func configureFolderVideos(for model: PlayerModel, item: MediaItem, siblings: [RemoteEntry]?) {
        var videos: [FolderVideo] = []
        var label = ""
        switch item.origin {
        case .local(let url):
            videos = FolderVideoBuilder.local(currentURL: url, roots: localRoots.map(\.path))
            label = "同文件夹 · \(videos.count) 个视频"
        case .webdav:
            if let siblings {
                videos = FolderVideoBuilder.webdav(
                    entries: siblings,
                    currentPath: item.remotePath ?? "",
                    sourceID: item.sourceID
                )
                label = "同文件夹 · \(videos.count) 个视频"
            }
        case .jellyfin:
            if let context = item.jellyfinContext {
                let all = libraryWorks.flatMap { libraryEpisodes(workID: $0.id) }
                if let match = all.first(where: {
                    $0.serverID == context.itemID
                        || $0.remotePath?.split(separator: "|").first.map(String.init) == context.itemID
                }), let work = work(id: match.workID) {
                    let season = libraryEpisodes(workID: work.id, seasonID: match.seasonID)
                    videos = FolderVideoBuilder.jellyfin(episodes: season, currentID: match.id)
                    label = "本季剧集 · \(videos.count) 集"
                }
            }
        case .plex, .smb:
            videos = []
        }
        model.folderVideos = videos
        model.folderLabel = label
        if case .webdav = item.origin, let siblings {
            let directory = ((item.remotePath ?? "") as NSString).deletingLastPathComponent
            let key = "\(item.sourceID ?? "")|\(directory)"
            if let metadata = directoryMetadataCache[key] {
                applyDirectoryMetadata(metadata, to: model, directory: directory)
            } else if let sourceID = item.sourceID,
                      let source = sources.first(where: { $0.id == sourceID }) {
                Task {
                    guard let metadata = await loadDirectoryMetadata(
                        source: source,
                        path: directory,
                        entries: siblings
                    ) else { return }
                    applyDirectoryMetadata(metadata, to: model, directory: directory)
                }
            }
        }
        model.onSelectFolderVideo = { [weak self, weak model] video in
            guard let self, let model else { return }
            model.saveProgress()
            self.switchToFolderVideo(video, from: model, siblings: siblings)
        }
    }

    private func applyDirectoryMetadata(_ metadata: DirectoryMetadata, to model: PlayerModel, directory: String) {
        var videos = model.folderVideos
        for index in videos.indices {
            let parsed = VideoNaming.parse(
                fileName: videos[index].fileName,
                parentFolder: directory,
                bare: metadata.work.kind == .series ? .all : .none
            )
            guard let season = parsed.season, let number = parsed.episode,
                  let episode = metadata.episode(season: season, number: number) else { continue }
            let duplicate = videos.filter { $0.episodeLabel == videos[index].episodeLabel }.count > 1
            videos[index].displayTitle = duplicate
                ? "\(episode.title) · \(videos[index].resolution ?? videos[index].versionLabel ?? "")"
                : episode.title
            videos[index].overview = episode.overview
            videos[index].thumbnailURL = episode.stillURL ?? metadata.work.posterURL
            var subtitle = [metadata.work.title]
            if let resolution = videos[index].resolution { subtitle.append(resolution) }
            if let version = videos[index].versionLabel { subtitle.append(version) }
            videos[index].subtitle = subtitle.joined(separator: " · ")
        }
        model.folderVideos = videos
    }

    private func switchToFolderVideo(_ video: FolderVideo, from model: PlayerModel, siblings: [RemoteEntry]?) {
        let token = beginPlaybackSession()
        switch video.sourceKind {
        case "local":
            if let url = video.fileURL {
                open(url: url)
            }
        case "webdav":
            guard let sourceID = video.sourceID,
                  let source = sources.first(where: { $0.id == sourceID }),
                  let entry = video.remoteEntry else { return }
            Task {
                guard sessionIsCurrent(token) else { return }
                await openRemote(source: source, entry: entry, siblings: siblings ?? [entry])
            }
        case "jellyfin", "emby":
            guard let sourceID = video.sourceID,
                  let source = jellyfinSources.first(where: { $0.id == sourceID }),
                  let itemID = video.jellyfinItemID else { return }
            Task {
                guard sessionIsCurrent(token) else { return }
                await openJellyfinItem(
                    source: source,
                    itemID: itemID,
                    preferredMediaSourceID: video.jellyfinMediaSourceID
                )
            }
        default:
            break
        }
    }

    func resetPlayerWindowBehavior() {
        if let window = playerWindow {
            window.level = .normal
            window.contentMinSize = NSSize(width: 980, height: 620)
        }
        isAlwaysOnTop = false
        isPlayerFullScreen = false
        windowScaleLastAction = ""
        windowScaleContentSize = ""
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    let item: MediaItem
    /// Private mpv engine used only for scrubber hover previews.
    let thumbnails = ThumbnailProvider()
    var url: URL { item.playbackURL }
    var fingerprint: MediaFingerprint { item.fingerprint }
    let engine: MPVEngine
    private let store: PlaybackStore
    private let subtitleOffsets: SubtitleOffsetStore?
    private let supportDirectory: URL?
    private let initialPosition: Double

    /// Raw mpv playhead for resume/reporting. Deliberately not `@Published`:
    /// UI updates go through `clock` at 10 Hz so the control bar is not
    /// re-laid out 20 times a second.
    private(set) var position: Double = 0
    @Published var duration: Double = 0
    /// Playhead published to the scrubber at a UI-friendly rate.
    let clock = PlaybackClock()
    @Published var isPaused = true
    @Published var subtitleTracks: [SubtitleTrack] = []
    @Published var audioTracks: [AudioTrack] = []
    @Published var selectedSubtitleID: String?
    @Published var subtitleDelay: Double = 0
    @Published var subtitleDelaySummary = SubtitleOffsetText.summary(0)
    @Published var subtitleDelayNotice: String?
    @Published private(set) var subtitleDrift = SubtitleDriftCorrection.none
    @Published var showSubtitleDelayPrompt = false
    @Published var subtitleDelayInput = ""
    @Published var folderVideos: [FolderVideo] = []
    @Published var folderLabel = ""
    @Published var showFolderList = false
    var onSelectFolderVideo: ((FolderVideo) -> Void)?
    @Published var selectedAudioID: String?
    @Published var audioDevices: [AudioDeviceInfo] = []
    @Published var selectedAudioDeviceID = "auto"
    @Published var speed: Double = 1.0
    @Published var showControls = true
    @Published var isScrubbing = false
    @Published var statusMessage: String?
    @Published var logs: [String] = []
    /// Set from `paused-for-cache`; shown in the control bar while buffering.
    @Published var isBuffering = false
    /// True from `loadfile` until the first decoded frame is on screen.
    @Published var isOpening = true
    /// Download speed reported by mpv (`raw-input-rate`), bytes per second.
    @Published var cacheSpeed: Double = 0
    /// Forward cache size in bytes (`fw-bytes`).
    @Published var cacheBytes: Int64 = 0
    /// `cache-buffering-state` percentage (0–100).
    @Published var bufferingPercent = 0
    /// True once a download-speed sample arrived for this file (even if 0).
    @Published var hasSpeedSample = false
    /// Player volume 0–100, persisted across items and launches.
    @Published var volume: Double = 100
    /// Shows the short volume HUD after a change.
    @Published var showVolumeHUD = false
    /// Network source stopped advancing and stopped reporting cache data.
    @Published var isNetworkStalled = false
    /// Reloading the same URL at the current position after a broken stream.
    @Published var isReconnecting = false

    /// True while a seek waits for its picture (mpv `seeking`).
    @Published var isSeeking = false
    /// Measured download speed and amount, refreshed only while loading.
    @Published private(set) var transferReading = TransferReading()
    /// Estimated seconds until buffering ends, when its progress allows one.
    @Published private(set) var bufferingSecondsLeft: Int?
    private let transferMonitor = PlaybackTransferMonitor()
    private var waitEstimator = BufferingWaitEstimator()

    /// Local files never show a network speed.
    var isNetworkSource: Bool { item.isRemote }

    /// What the loading HUD is waiting for; `nil` while playback runs. A slow
    /// local seek shows no HUD, only network ones have something to report.
    var loadingStage: PlaybackLoadingStage? {
        if isReconnecting { return .reconnecting }
        if isNetworkStalled { return .stalled }
        if isBuffering { return .buffering }
        if isOpening { return .opening }
        return isSeeking && isNetworkSource ? .seeking : nil
    }

    var onClose: (() -> Void)?
    var onFinished: (() -> Void)?

    private var catalog: [SubtitleTrack]
    private var didAddExternalSubtitles = false
    private var didApplyInitialSelection = false
    private var fileLoaded = false
    private var pendingSeek: Double?
    private var queuedSeek: Double?
    private var seekTarget: Double?
    private var seekIssuedAt: Date?
    private var seekRetryCount = 0

    /// The user's seek target wins over delayed mpv time-pos callbacks until
    /// mpv confirms it. Persisting this also fixes exits right after a seek.
    private var currentPosition: Double { seekTarget ?? position }
    private var progressTimer: Timer?
    private var controlsTimer: Timer?
    /// Reasons the floating panel must stay visible (hover, popover, drag).
    /// Empty means normal idle fade-out may run.
    private var chromeHolds: Set<String> = []
    /// Seconds the panel stays up when a video opens, switches or reconnects.
    /// Infuse shows its controls briefly at the start and then hides them.
    nonisolated private static let chromeInitialDelay: TimeInterval = 1.0
    /// Seconds the panel stays up after the last mouse / keyboard activity.
    nonisolated private static let chromeIdleDelay: TimeInterval = 1.5
    /// Playback ended (or an acceptance run froze the picture): the panel stays
    /// up until playback starts again, whatever the idle timer says.
    private var controlsPinned = false
    /// True while this model hid the cursor with
    /// `NSCursor.setHiddenUntilMouseMoves(true)`.
    private var cursorHidden = false
    private var resignActiveObserver: NSObjectProtocol?
    private var menuTrackingObservers: [NSObjectProtocol] = []
    private var trackedMenuCount = 0
    private var keyboardHoldTask: Task<Void, Never>?
    /// Last laid-out floating panel origin/size, recorded for acceptance.
    private(set) var lastPanelOrigin: CGPoint = .zero
    private(set) var lastPanelSize: CGSize = .zero
    private(set) var lastPanelContainerSize: CGSize = .zero
    private(set) var thumbnailBenchmarkP50 = 0
    private(set) var thumbnailBenchmarkP95 = 0
    private(set) var thumbnailBenchmarkSamples = 0
    private(set) var thumbnailBenchmarkHotP95 = 0
    private var hasFinished = false
    private var hasStarted = false
    private var hasReportedFirstFrame = false
    private var lastCacheEventAt: Date?
    private var lastPositionChangeAt = Date()
    private var reconnectPosition: Double?
    /// The stream ended before the video did. Keeps the 连接中断 panel up until
    /// the user retries; the cache timer must not clear it.
    private var isStreamInterrupted = false
    private var cacheStalenessTimer: Timer?
    private var volumeHUDWorkItem: DispatchWorkItem?
    private var subtitleNoticeWorkItem: DispatchWorkItem?
    private var subtitleResyncWorkItem: DispatchWorkItem?
    /// Track whose stored timing is currently applied in mpv.
    private var timedSubtitleID: String?
    /// Chosen by the user before mpv had loaded it; selected once it appears.
    private var pendingSubtitleID: String?
    private(set) var userPaused = false
    private var lastAudibleVolume: Double = 100
    private var lastMouseNote: TimeInterval = 0
    private var savedSubtitleID: String?
    private var savedAudioID: String?
    private var selectionWorkItem: DispatchWorkItem?
    private var selectionAttempts = 0
    private var jellyfinClient: JellyfinClient?
    private var jellyfinContext: JellyfinPlaybackContext?
    private let plexClient: PlexClient?
    private var plexContext: PlexPlaybackContext?
    private var hasReportedPlexStart = false
    private var hasReportedPlexStop = false
    private var hasReportedStop = false
    private var hasReportedStart = false

    init(
        item: MediaItem,
        startAt: Double,
        store: PlaybackStore,
        subtitleOffsets: SubtitleOffsetStore? = nil,
        supportDirectory: URL? = nil
    ) {
        PlaybackTrace.mark("player.init.begin")
        self.item = item
        self.initialPosition = startAt
        self.store = store
        self.subtitleOffsets = subtitleOffsets
        self.supportDirectory = supportDirectory
        self.catalog = item.subtitles
        self.engine = MPVEngine(httpHeaders: item.httpHeaders)
        self.thumbnails.configure(
            itemKey: item.fingerprint.resumeKey,
            url: item.playbackURL,
            headers: item.httpHeaders,
            cacheDirectory: supportDirectory?.appendingPathComponent("ThumbnailCache", isDirectory: true),
            trickplay: item.jellyfinContext.flatMap { context in
                context.trickplay.map {
                    JellyfinTrickplaySource(info: $0, itemID: context.itemID, baseURL: context.baseURL, token: context.token)
                }
            }
        )
        let storedVolume = UserDefaults.standard.object(forKey: PlayerModel.volumeDefaultsKey) as? Double
        let initialVolume = VolumeMath.clamp(storedVolume ?? 100)
        self.volume = initialVolume
        self.lastAudibleVolume = initialVolume > 0 ? initialVolume : 100
        self.audioDevices = AudioDevices.outputDevices()
        if let device = ProcessInfo.processInfo.environment["OPENFUSE_AUDIO_DEVICE"], !device.isEmpty {
            self.engine.setProperty("audio-device", device)
            self.selectedAudioDeviceID = device
        } else {
            self.selectedAudioDeviceID = self.engine.getPropertyString("audio-device") ?? "auto"
        }
        if let context = item.plexContext {
            let source = PlexSource(
                id: context.sourceID,
                name: item.sourceName ?? "Plex",
                baseURL: context.baseURL
            )
            self.plexClient = PlexClient(source: source, token: context.token)
            self.plexContext = context
        } else {
            self.plexClient = nil
        }
        if let context = item.jellyfinContext {
            let source = JellyfinSource(
                id: context.sourceID,
                name: item.sourceName ?? "Jellyfin",
                baseURL: context.baseURL,
                username: "",
                userID: context.userID
            )
            self.jellyfinClient = JellyfinClient(source: source, token: context.token)
            self.jellyfinContext = context
        }
        wireEngine()
        if let record = store.record(forPath: item.fingerprint.resumeKey) {
            savedAudioID = record.preferredAudioTrackID
            savedSubtitleID = record.preferredSubtitleTrackID
        }
        // The cursor is hidden app-wide while the panel is hidden; hand it back
        // as soon as the app stops being frontmost.
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // `queue: .main` guarantees the main thread.
            MainActor.assumeIsolated { self?.resetMenuTracking(); self?.revealCursor() }
        }
        // An open NSMenu tracks in its own popup window: moving the pointer from
        // the panel into it ends hover and would otherwise hide chrome, unmounting
        // `PlayerChrome` and closing the menu before anything can be picked.
        let notifications = NotificationCenter.default
        menuTrackingObservers = [
            notifications.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteMenuTracking(began: true) }
            },
            notifications.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteMenuTracking(began: false) }
            },
        ]
        PlaybackTrace.mark("player.init.end")
    }

    var title: String { item.title }

    /// Compact top-bar heading: show name plus season/episode. The full file
    /// name and technical line live in the playback info sheet.
    var heading: PlayerHeading {
        PlayerHeadingFormatter.heading(
            seriesTitle: item.seriesTitle,
            episodeLabel: item.episodeLabel,
            itemTitle: item.title
        )
    }

    var playbackFileName: String {
        if let path = item.remotePath, !path.contains("|") {
            let name = (path as NSString).lastPathComponent
            if !name.isEmpty { return name.removingPercentEncoding ?? name }
        }
        let name = item.playbackURL.lastPathComponent
        if !name.isEmpty { return name.removingPercentEncoding ?? name }
        return item.title
    }

    var sourceLabel: String { item.sourceName ?? "本地文件" }

    var displayPosition: Double {
        min(max(position, 0), duration > 0 ? duration : position)
    }

    /// Stable id of the file currently playing, used to check/scroll the
    /// same-folder list.
    var currentFolderVideoID: String? {
        switch item.origin {
        case .local(let url):
            return url.standardizedFileURL.path
        case .webdav(_, let path, _), .smb(_, let path, _):
            return path
        case .jellyfin(_, let itemID, _):
            return item.remotePath ?? itemID
        case .plex(_, let partKey, _):
            return partKey
        }
    }

    var canPlayPreviousEpisode: Bool {
        adjacentFolderVideo(offset: -1) != nil
    }

    var canPlayNextEpisode: Bool {
        adjacentFolderVideo(offset: 1) != nil
    }

    func playPreviousEpisode() { playAdjacentEpisode(offset: -1) }
    func playNextEpisode() { playAdjacentEpisode(offset: 1) }

    private func adjacentFolderVideo(offset: Int) -> FolderVideo? {
        guard let current = currentFolderVideoID,
              let index = folderVideos.firstIndex(where: { $0.id == current || $0.path == current }) else { return nil }
        let target = index + offset
        guard folderVideos.indices.contains(target) else { return nil }
        return folderVideos[target]
    }

    private func playAdjacentEpisode(offset: Int) {
        guard let video = adjacentFolderVideo(offset: offset) else { return }
        showControlsTemporarily()
        onSelectFolderVideo?(video)
    }

    func toggleFolderList() {
        showFolderList.toggle()
        showControlsTemporarily()
    }

    func start() {
        engine.onRenderContextReady = { [weak self] in
            self?.beginPlaybackIfReady()
        }
        if engine.hasRenderContext {
            beginPlaybackIfReady()
        }
    }

    private func beginPlaybackIfReady() {
        guard !hasStarted, engine.hasRenderContext else { return }
        hasStarted = true
        engine.onRenderContextReady = nil
        isOpening = true
        cacheSpeed = 0
        cacheBytes = 0
        bufferingPercent = 0
        hasSpeedSample = false
        isBuffering = false
        isNetworkStalled = false
        isReconnecting = false
        reconnectPosition = nil
        lastCacheEventAt = nil
        lastPositionChangeAt = Date()
        userPaused = false
        engine.setVolume(volume)
        startCacheStalenessTimer()
        PlaybackTrace.mark("playback.load.begin")
        beginTransferMeasurement()
        engine.load(url: item.playbackURL, startAt: initialPosition)
        PlaybackTrace.mark("playback.load.returned")
        engine.play()
        clock.reset(position: initialPosition)
        // Lift plain-text subtitles (SRT) above the bottom control bar. Only
        // affects converted text subtitles; ASS tracks keep their scripted
        // position. Safe with the 0.4.x renderer (unlike `sub-pos`, which made
        // plain text disappear in the 0.5.0 pipeline).
        engine.setProperty("sub-margin-y-offset", "72")
        scheduleRecentThumbnailCapture()
        scheduleThumbnailBenchmark()
        controlsPinned = false
        showControlsTemporarily(delay: PlayerModel.chromeInitialDelay)
        progressTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.debugTimeline("progress timer")
                self?.saveProgress()
            }
        }
    }

    private func wireEngine() {
        engine.onTimeChanged = { [weak self] value in
            guard let self, !self.isScrubbing else { return }
            // mpv can deliver a stale time-pos after a seek (the event was
            // already queued). Keep the user's target authoritative until mpv
            // agrees, and re-issue the seek if playback resumed elsewhere.
            if let target = self.seekTarget {
                if abs(value - target) <= 1.5 {
                    self.seekTarget = nil
                    self.seekIssuedAt = nil
                    self.seekRetryCount = 0
                    self.position = value
                    self.clock.update(position: value)
                    return
                }
                if !self.isPaused,
                   let issued = self.seekIssuedAt,
                   Date().timeIntervalSince(issued) > 2.0,
                   self.seekRetryCount < 2 {
                    self.seekRetryCount += 1
                    self.seekIssuedAt = Date()
                    self.engine.seek(to: target)
                }
                return
            }
            if abs(value - self.position) > 0.03 {
                self.lastPositionChangeAt = Date()
                if !self.isStreamInterrupted { self.isNetworkStalled = false }
            }
            self.position = value
            self.clock.update(position: value)
            if !self.hasReportedFirstFrame, value > self.initialPosition + 0.15 {
                self.hasReportedFirstFrame = true
                PlaybackTrace.mark("playback.firstFrame")
                self.scheduleThumbnailPrefetch()
            }
            if self.isOpening, value > self.initialPosition + 0.15 {
                self.isOpening = false
            }
        }
        engine.onDurationChanged = { [weak self] value in
            guard let self else { return }
            self.duration = value
            if let pending = self.pendingSeek, value > 0 {
                self.pendingSeek = nil
                self.engine.seek(to: pending)
            }
            if let queued = self.queuedSeek, value > 0 {
                self.queuedSeek = nil
                self.engine.seek(to: queued)
                self.position = queued
                self.clock.update(position: queued, force: true)
            }
        }
        engine.onPauseChanged = { [weak self] paused in
            guard let self else { return }
            // mpv resumes automatically when the cache recovers; if the user
            // paused during buffering, keep the picture paused.
            if !paused, self.userPaused {
                self.engine.pause()
                return
            }
            self.isPaused = paused
            self.debugTimeline("pause=\(paused) userPaused=\(self.userPaused)")
        }
        engine.onTracksChanged = { [weak self] tracks in
            self?.applyTracks(tracks)
        }
        engine.onFileLoaded = { [weak self] in
            self?.handleFileLoaded()
        }
        engine.onEndFile = { [weak self] reason in
            guard let self else { return }
            if reason == "eof" {
                // Nothing is loaded any more, so only the last known times are left.
                self.handleStreamEnd(PlaybackEndSnapshot(position: self.position, duration: self.duration))
            } else if reason == "error", self.reconnectPosition != nil {
                // The retry failed too: keep offering it.
                self.interruptPlayback()
            } else if reason == "error" {
                self.isOpening = false
                self.isReconnecting = false
                self.isBuffering = false
                self.statusMessage = "无法播放该文件，请检查来源或网络"
            }
        }
        engine.onEOFReached = { [weak self] end in
            self?.handleStreamEnd(end)
        }
        engine.onCacheChanged = { [weak self] buffered in
            self?.clock.update(buffered: buffered)
        }
        engine.onCacheStateChanged = { [weak self] state in
            guard let self else { return }
            self.cacheSpeed = state.speedBytesPerSecond
            self.cacheBytes = state.usedBytes
            self.bufferingPercent = state.bufferingPercent
            self.hasSpeedSample = state.hasSpeedSample
            self.lastCacheEventAt = Date()
            self.clock.update(
                bufferedRanges: state.ranges.map { BufferedRange(start: $0.start, end: $0.end) },
                bufferedEnd: state.bufferedEnd
            )
        }
        engine.onBufferingChanged = { [weak self] buffering in
            guard let self else { return }
            let changed = self.isBuffering != buffering
            self.isBuffering = buffering
            if changed { self.refreshTransfer() }
            if buffering {
                self.lastCacheEventAt = self.lastCacheEventAt ?? Date()
            }
        }
        engine.onSeekingChanged = { [weak self] seeking in
            guard let self, self.isSeeking != seeking else { return }
            self.isSeeking = seeking
            // The transfer before the seek says nothing about the new one.
            if seeking, !self.isOpening { self.transferMonitor.beginStage() }
            self.refreshTransfer()
        }
        engine.onFirstVideoFrame = { [weak self] in
            guard let self else { return }
            self.isOpening = false
            self.isReconnecting = false
            self.reconnectPosition = nil
        }
        engine.onLog = { [weak self] message in
            guard let self else { return }
            FileHandle.standardError.write("[mpv] \(message)\n".data(using: .utf8)!)
            self.logs.append(message)
            if self.logs.count > 400 { self.logs.removeFirst(self.logs.count - 400) }
        }
    }

    private func debugSelection(_ message: String) {
        if ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_SELECTION"] != nil {
            FileHandle.standardError.write("[selection] \(message)\n".data(using: .utf8)!)
        }
    }

    /// `OPENFUSE_DEBUG_TIMELINE=1` stamps player state transitions with the
    /// monotonic clock so they can be lined up against `[gl] draw` gaps.
    private func debugTimeline(_ message: String) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_TIMELINE"] == "1" else { return }
        let stamp = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardError.write("[timeline] \(stamp) \(message)\n".data(using: .utf8)!)
    }

    private func handleFileLoaded() {
        PlaybackTrace.mark("playback.fileLoaded")
        debugTimeline("file-loaded catalog=\(catalog.count)")
        debugSelection("file loaded, catalog=\(catalog.count)")
        fileLoaded = true
        reportJellyfinStart()
        reportPlexStart()
        guard !didAddExternalSubtitles else { return }
        didAddExternalSubtitles = true
        for track in catalog where track.url != nil {
            if let url = track.url {
                engine.addSubtitle(url: url, select: false)
            }
        }
        // The engine already refreshed the track list on FILE_LOADED; calling
        // it again from the main thread raced with the event loop and could
        // corrupt the tracks array.
        let seekTarget = reconnectPosition ?? initialPosition
        if seekTarget > 0.2 {
            pendingSeek = seekTarget
            engine.seek(to: seekTarget)
        }
        if !didApplyInitialSelection {
            scheduleInitialSelection(after: 0.6)
        }
    }

    private func applyTracks(_ mpvTracks: [MPVTrackInfo]) {
        var subtitleResult: [SubtitleTrack] = []
        var usedMPVIDs = Set<Int64>()

        for var track in catalog {
            guard let trackURL = track.url else { continue }
            let mpv = mpvTracks.first {
                $0.type == "sub" && matchesExternal(filename: $0.externalFilename, url: trackURL)
            }
            if let mpv {
                var updated = track
                updated.engineID = mpv.id
                updated.language = LanguageTag.normalizeISO(mpv.language) ?? track.language
                updated.displayName = SubtitleLabel.make(
                    language: updated.language,
                    format: updated.format,
                    forced: updated.isForced,
                    includeFormat: true
                )
                usedMPVIDs.insert(mpv.id)
                subtitleResult.append(updated)
                if mpv.isSelected { selectedSubtitleID = updated.id }
            } else {
                subtitleResult.append(track)
            }
        }

        var embeddedSubtitleIndex = 0
        let embeddedServerLabels = serverEmbeddedSubtitleLabels()
        for mpv in mpvTracks where mpv.type == "sub" {
            guard !usedMPVIDs.contains(mpv.id) else { continue }
            let format = SubtitleFormat(fileExtension: mpv.codec ?? "")
            let language = LanguageTag.normalizeISO(mpv.language)
            let serverLabel = embeddedSubtitleIndex < embeddedServerLabels.count ? embeddedServerLabels[embeddedSubtitleIndex] : nil
            embeddedSubtitleIndex += 1
            let label: String
            if let serverLabel, !serverLabel.isEmpty {
                label = serverLabel
            } else if let title = mpv.title, !title.isEmpty {
                label = title
            } else {
                label = SubtitleLabel.make(language: language, format: format, forced: false, includeFormat: true)
            }
            let track = SubtitleTrack(
                id: "mpv:\(mpv.id)",
                displayName: label,
                language: language,
                format: format,
                source: .embedded,
                engineID: mpv.id
            )
            subtitleResult.append(track)
            if mpv.isSelected { selectedSubtitleID = track.id }
        }
        subtitleTracks = subtitleResult
        syncSubtitleSelection(with: mpvTracks)
        debugTimeline("tracks subs=\(subtitleResult.count) audio=\(mpvTracks.filter { $0.type == "audio" }.count)")
        debugSelection("tracks: subs=\(subtitleResult.map { "\($0.id)#\($0.engineID ?? -1)" }) applied=\(didApplyInitialSelection) attempts=\(selectionAttempts)")

        var audioResult: [AudioTrack] = []
        for mpv in mpvTracks where mpv.type == "audio" {
            let track = AudioTrack(
                id: "mpv-audio:\(mpv.id)",
                displayName: audioLabel(mpv),
                language: LanguageTag.normalizeISO(mpv.language),
                codec: mpv.codec,
                channels: mpv.channels,
                isDefault: mpv.isDefault,
                engineID: mpv.id
            )
            audioResult.append(track)
            if mpv.isSelected { selectedAudioID = track.id }
        }
        applyServerAudioLabels(&audioResult)
        audioTracks = audioResult

        if fileLoaded, !didApplyInitialSelection {
            scheduleInitialSelection(after: 0.35)
        }
    }

    private func scheduleInitialSelection(after delay: Double) {
        guard !didApplyInitialSelection else { return }
        selectionWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.applyInitialSelectionIfReady()
        }
        selectionWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func applyInitialSelectionIfReady() {
        debugSelection("ready check attempts=\(selectionAttempts) loaded=\(subtitleTracks.filter { $0.source == .external && $0.engineID != nil }.count)/\(catalog.filter { $0.source == .external }.count) fileLoaded=\(fileLoaded)")
        guard !didApplyInitialSelection, fileLoaded else { return }
        // WebDAV sidecars and Jellyfin external streams are both loaded by
        // URL after file-load; wait for them before applying the saved track.
        let sidecarCatalog = catalog.filter { $0.source != .embedded && $0.url != nil }
        let loadedExternal = subtitleTracks.filter { $0.source != .embedded && $0.engineID != nil }
        let hasSelectable = subtitleTracks.contains { $0.engineID != nil }
        if !hasSelectable, selectionAttempts < 20 {
            selectionAttempts += 1
            scheduleInitialSelection(after: 0.4)
            return
        }
        if !sidecarCatalog.isEmpty, loadedExternal.count < sidecarCatalog.count, selectionAttempts < 20 {
            selectionAttempts += 1
            scheduleInitialSelection(after: 0.4)
            return
        }
        applyInitialSelection()
        debugTimeline("initial-selection applied")
        debugSelection("applied selected=\(selectedSubtitleID ?? "nil")")
        didApplyInitialSelection = true
        selectionWorkItem?.cancel()
        selectionWorkItem = nil
    }

    private func applyInitialSelection() {
        if let savedAudio = savedAudioID,
           let match = audioTracks.first(where: { $0.id == savedAudio }), let engineID = match.engineID {
            engine.setAudioTrack(id: engineID)
            selectedAudioID = match.id
        }
        let selectable = subtitleTracks.filter { $0.engineID != nil }
        guard !selectable.isEmpty else { return }
        if let saved = savedSubtitleID, let match = selectable.first(where: { $0.id == saved }) {
            selectSubtitle(match, userInitiated: false)
            return
        }
        if let simplified = selectable.first(where: { $0.language == "zh-Hans" }) {
            selectSubtitle(simplified, userInitiated: false)
            return
        }
        if let anyChinese = selectable.first(where: { ($0.language ?? "").hasPrefix("zh") }) {
            selectSubtitle(anyChinese, userInitiated: false)
            return
        }
        if let embedded = selectable.first(where: { $0.source == .embedded }) {
            selectSubtitle(embedded, userInitiated: false)
        }
    }

    private func matchesExternal(filename: String?, url: URL) -> Bool {
        guard let filename else { return false }
        let decoded = filename.removingPercentEncoding ?? filename
        let candidates = [
            url.absoluteString,
            url.path,
            url.standardizedFileURL.path,
            url.absoluteString.removingPercentEncoding ?? url.absoluteString,
        ]
        return candidates.contains(filename) || candidates.contains(decoded)
    }

    private func serverEmbeddedSubtitleLabels() -> [String] {
        guard let streams = item.jellyfinContext?.mediaStreams else { return [] }
        return streams
            .filter { $0.type == "Subtitle" && $0.isExternal != true }
            .sorted { $0.index < $1.index }
            .map { $0.displayTitle ?? "" }
    }

    private func applyServerAudioLabels(_ tracks: inout [AudioTrack]) {
        guard let streams = item.jellyfinContext?.mediaStreams else { return }
        let serverAudio = streams.filter { $0.type == "Audio" }.sorted { $0.index < $1.index }
        guard !serverAudio.isEmpty else { return }
        for index in tracks.indices where index < serverAudio.count {
            let stream = serverAudio[index]
            if let title = stream.displayTitle, !title.isEmpty {
                tracks[index].displayName = title
            }
        }
    }

    private func audioLabel(_ mpv: MPVTrackInfo) -> String {
        var pieces: [String] = []
        if let language = LanguageTag.normalizeISO(mpv.language) {
            pieces.append(LanguageTag.displayName(language))
        }
        if let title = mpv.title, !title.isEmpty {
            pieces.append(title)
        }
        if pieces.isEmpty {
            pieces.append("音轨 \(mpv.id)")
        }
        return pieces.joined(separator: " · ")
    }

    func togglePlayPause(userInitiated: Bool = true) {
        debugTimeline("toggle playPause userInitiated=\(userInitiated)")
        if isPaused {
            play(userInitiated: userInitiated)
        } else {
            pause(userInitiated: userInitiated)
        }
        showControlsTemporarily()
    }

    func pause(userInitiated: Bool = false) {
        if userInitiated { userPaused = true }
        engine.pause()
    }

    func play(userInitiated: Bool = false) {
        if userInitiated { userPaused = false }
        if isNetworkStalled {
            reconnect()
            return
        }
        engine.play()
    }

    /// Reloads the current URL at the last position after the stream died.
    /// Triggered by the user pressing play/space/right-click on the
    /// "连接中断" HUD; mpv's HTTP layer has already exhausted its own retries.
    private func reconnect() {
        guard item.isRemote else { return }
        let target = displayPosition
        isStreamInterrupted = false
        reconnectPosition = target
        isReconnecting = true
        isOpening = true
        isNetworkStalled = false
        isBuffering = false
        cacheSpeed = 0
        cacheBytes = 0
        bufferingPercent = 0
        hasSpeedSample = false
        lastCacheEventAt = nil
        lastPositionChangeAt = Date()
        clock.reset(position: target)
        // The reloaded file starts at 0 until the seek lands; that must not
        // replace the resume position.
        seekTarget = target
        seekIssuedAt = Date()
        seekRetryCount = 0
        // The reloaded file has no subtitle tracks yet; allow the external
        // sidecars to be added again while keeping the saved track choice.
        didAddExternalSubtitles = false
        didApplyInitialSelection = false
        selectionAttempts = 0
        beginTransferMeasurement()
        engine.load(url: item.playbackURL, startAt: target)
        engine.play()
        controlsPinned = false
        showControlsTemporarily(delay: PlayerModel.chromeInitialDelay)
    }

    // MARK: Volume

    static let volumeDefaultsKey = "openfuse.player.volume"

    func setVolume(_ value: Double) {
        let clamped = VolumeMath.clamp(value)
        volume = clamped
        engine.setVolume(clamped)
        if clamped > 0 { lastAudibleVolume = clamped }
        UserDefaults.standard.set(clamped, forKey: Self.volumeDefaultsKey)
        showVolumeHUDBriefly()
    }

    func adjustVolume(by delta: Double) {
        showControlsTemporarily()
        setVolume(VolumeMath.stepped(volume, by: delta))
    }

    func toggleMute() {
        showControlsTemporarily()
        setVolume(volume > 0 ? 0 : VolumeMath.unmuted(stored: lastAudibleVolume, fallback: 60))
    }

    private func showVolumeHUDBriefly() {
        volumeHUDWorkItem?.cancel()
        showVolumeHUD = true
        let work = DispatchWorkItem { [weak self] in
            self?.showVolumeHUD = false
        }
        volumeHUDWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// Watches the network cache while a remote file plays:
    /// - buffering: if no speed sample arrives for 1.5 s the speed is stale,
    ///   so show a measured 0 B/s instead of an old number;
    /// - stalled: position and cache both stopped moving for 2.5 s while the
    ///   user did not pause. That is a broken/retrying stream; surface it in
    ///   the HUD and nudge mpv to retry playback when data is available again.
    private func startCacheStalenessTimer() {
        cacheStalenessTimer?.invalidate()
        cacheStalenessTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isNetworkSource else { return }
                self.refreshTransfer()
                let now = Date()
                let cacheIdle = now.timeIntervalSince(self.lastCacheEventAt ?? .distantPast)
                let positionIdle = now.timeIntervalSince(self.lastPositionChangeAt)

                if self.isBuffering, cacheIdle > 1.5 {
                    if !self.hasSpeedSample || self.cacheSpeed != 0 {
                        self.cacheSpeed = 0
                        self.hasSpeedSample = true
                    }
                }

                guard !self.isStreamInterrupted else { return }
                guard !self.userPaused, !self.isOpening, self.duration > 0,
                      self.position < self.duration - 1.0 else {
                    self.isNetworkStalled = false
                    return
                }

                // A seek legitimately waits for the server to answer a new
                // request; calling that a broken connection takes longer.
                let idleLimit = self.isSeeking ? 10 : 2.5
                if positionIdle > idleLimit, cacheIdle > idleLimit {
                    self.isNetworkStalled = true
                    self.cacheSpeed = 0
                    self.hasSpeedSample = true
                } else if positionIdle < 1.0 {
                    self.isNetworkStalled = false
                }
            }
        }
    }

    private func beginTransferMeasurement() {
        guard isNetworkSource else { return }
        PreviewTransfers.shared.isHeld = true
        var loopbackPort: Int?
        if case .smb = item.origin { loopbackPort = item.playbackURL.port }
        transferMonitor.begin(loopbackPort: loopbackPort)
        transferReading = TransferReading()
        waitEstimator.reset()
        bufferingSecondsLeft = nil
    }

    /// Samples the transfer twice a second for the whole session, so buffering
    /// starts with a speed already measured; publishes only while loading.
    private func refreshTransfer() {
        // The timer is gone once the player is closed.
        guard isNetworkSource, cacheStalenessTimer != nil else { return }
        PreviewTransfers.shared.isHeld = [.opening, .seeking, .reconnecting].contains(loadingStage)
        var reading = transferMonitor.sample()
        guard let stage = loadingStage else {
            waitEstimator.reset()
            if bufferingSecondsLeft != nil { bufferingSecondsLeft = nil }
            return
        }
        // No attributable connection: mpv's own number is the next best one.
        if !transferMonitor.hasTrackedConnection, stage == .buffering, hasSpeedSample {
            reading.bytesPerSecond = cacheSpeed
        }
        if stage == .buffering {
            waitEstimator.add(percent: bufferingPercent, at: ProcessInfo.processInfo.systemUptime)
        } else {
            waitEstimator.reset()
        }
        if bufferingSecondsLeft != waitEstimator.secondsLeft { bufferingSecondsLeft = waitEstimator.secondsLeft }
        if transferReading != reading { transferReading = reading }
        debugTimeline("loading \(stage) \(bufferingPercent)% \(loadingDetail(stage))")
    }

    func skip(_ delta: Double) {
        seek(to: displayPosition + delta)
    }

    func seek(to target: Double) {
        guard duration > 0 else {
            // Remote files (especially on a slow WebDAV server) may still be
            // opening when the user drags. Queue the target instead of sending
            // a command mpv will reject.
            queuedSeek = target
            position = target
            clock.update(position: target, force: true)
            showControlsTemporarily()
            return
        }
        let clamped = max(0, min(duration - 0.25, target))
        position = clamped
        clock.update(position: clamped, force: true)
        seekTarget = clamped
        seekIssuedAt = Date()
        seekRetryCount = 0
        engine.seek(to: clamped)
        hasFinished = false
        controlsPinned = false
        showControlsTemporarily()
    }

    func beginScrub() {
        isScrubbing = true
        showControlsTemporarily()
    }

    func endScrub(at target: Double) {
        isScrubbing = false
        seek(to: target)
    }

    func selectSubtitle(_ track: SubtitleTrack?, userInitiated: Bool = true) {
        // A user choice during the initial selection window wins over the
        // delayed auto-selection; otherwise it would silently revert to the
        // sidecar a moment later.
        didApplyInitialSelection = true
        selectionWorkItem?.cancel()
        selectionWorkItem = nil
        pendingSubtitleID = track?.engineID == nil ? track?.id : nil
        guard let track else {
            selectedSubtitleID = nil
            savedSubtitleID = nil
            engine.setSubtitleTrack(id: nil)
            clearSubtitleTiming()
            if userInitiated { showControlsTemporarily() }
            return
        }
        selectedSubtitleID = track.id
        savedSubtitleID = track.id
        if let engineID = track.engineID {
            engine.setSubtitleTrack(id: engineID)
        }
        restoreSubtitleDelay(for: track)
        // The automatic start-up selection must not stretch the short opening
        // flash of the panel into a full idle period.
        if userInitiated { showControlsTemporarily() }
    }

    // MARK: - Subtitle timing

    /// Restores the timing stored for this video + subtitle track. External and
    /// embedded tracks have stable IDs, so switching back re-applies its own
    /// value; a track without a record defaults to 0.
    private func restoreSubtitleDelay(for track: SubtitleTrack) {
        let media = item.fingerprint.resumeKey
        timedSubtitleID = track.id
        // Stored records (including ones written by older builds) go through
        // the same millisecond grid as fresh input, so reopening a film never
        // shows a different value than the one that was applied.
        applySubtitleDelay(subtitleOffsets?.offset(media: media, track: track.id) ?? 0)
        applySubtitleDrift(
            track.supportsDriftCorrection ? subtitleOffsets?.drift(media: media, track: track.id) ?? .none : .none
        )
        if subtitleDelay != 0 || isPaused { scheduleSubtitleResync() }
        debugTimeline("subtitle offset \(track.id) = \(subtitleDelay)")
    }

    private func clearSubtitleTiming() {
        timedSubtitleID = nil
        subtitleResyncWorkItem?.cancel()
        applySubtitleDelay(0)
        applySubtitleDrift(.none)
        subtitleDelaySummary = "字幕已关闭"
    }

    /// One effective value feeds the menu, the edit field, the store and mpv;
    /// rounding here keeps all four on mpv's millisecond precision.
    private func applySubtitleDelay(_ seconds: Double) {
        let value = SubtitleOffsetText.normalized(seconds)
        subtitleDelay = value
        subtitleDelaySummary = SubtitleOffsetText.summary(value)
        engine.setSubtitleDelay(value)
    }

    private func applySubtitleDrift(_ value: SubtitleDriftCorrection) {
        guard value != subtitleDrift else { return }
        subtitleDrift = value
        engine.setSubtitleSpeed(value.factor)
    }

    /// mpv decides which track is really on screen: it picks a default track
    /// before the initial selection runs, and drops tracks on reload. Keep the
    /// menu and the applied timing on that track, otherwise its stored offset
    /// is missing and new edits are filed under a track nobody sees.
    private func syncSubtitleSelection(with mpvTracks: [MPVTrackInfo]) {
        if let pending = subtitleTracks.first(where: { $0.id == pendingSubtitleID && $0.engineID != nil }) {
            selectSubtitle(pending, userInitiated: false)
            return
        }
        guard mpvTracks.contains(where: { $0.type == "sub" && $0.isSelected }) else {
            if selectedSubtitleID != nil { selectedSubtitleID = nil }
            if timedSubtitleID != nil { clearSubtitleTiming() }
            return
        }
        guard selectedSubtitleID != timedSubtitleID,
              let track = subtitleTracks.first(where: { $0.id == selectedSubtitleID }) else { return }
        restoreSubtitleDelay(for: track)
    }

    /// Lets mpv re-read embedded subtitle lines the new offset needs. Debounced
    /// so a run of 0.1 s steps costs at most one seek, and skipped while the
    /// lines are already there. See `SubtitleLookback`.
    private func scheduleSubtitleResync() {
        subtitleResyncWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isScrubbing, !self.hasFinished, self.duration > 0,
                  let track = self.subtitleTracks.first(where: { $0.id == self.selectedSubtitleID }),
                  track.isReadWithVideo || self.engine.currentSubtitleIsImage else { return }
            let target = self.seekTarget ?? self.engine.timePosition ?? self.position
            guard self.engine.subtitleNeedsResync(at: target) else { return }
            self.debugTimeline("subtitle resync at \(target)")
            self.engine.seek(to: target)
        }
        subtitleResyncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func setSubtitleDelay(_ seconds: Double) {
        guard let track = subtitleTracks.first(where: { $0.id == selectedSubtitleID }) else {
            showSubtitleNotice("请先选择一条字幕轨")
            return
        }
        // Timing a track is choosing it: the delayed initial selection must not
        // switch to another one and take the new offset off the screen.
        savedSubtitleID = track.id
        applySubtitleDelay(seconds)
        subtitleOffsets?.setOffset(subtitleDelay, media: item.fingerprint.resumeKey, track: track.id)
        scheduleSubtitleResync()
        showSubtitleNotice("字幕偏移 \(subtitleDelaySummary)")
        showControlsTemporarily()
    }

    /// Frame-rate correction for subtitles that drift further the longer the
    /// video plays; the constant offset stays on top of it.
    func setSubtitleDrift(_ value: SubtitleDriftCorrection) {
        guard let track = subtitleTracks.first(where: { $0.id == selectedSubtitleID }),
              track.supportsDriftCorrection else { return }
        savedSubtitleID = track.id
        applySubtitleDrift(value)
        subtitleOffsets?.setDrift(value, media: item.fingerprint.resumeKey, track: track.id)
        showSubtitleNotice("字幕帧率校正 \(value.shortTitle)")
        showControlsTemporarily()
    }

    var canCorrectSubtitleDrift: Bool {
        subtitleTracks.first(where: { $0.id == selectedSubtitleID })?.supportsDriftCorrection ?? false
    }

    func adjustSubtitleDelay(by delta: Double) {
        setSubtitleDelay(subtitleDelay + delta)
    }

    func resetSubtitleDelay() {
        setSubtitleDelay(0)
    }

    func beginSubtitleDelayInput() {
        // Prefill with the same effective value the menu shows; applying the
        // untouched text therefore preserves 0.04 or 0.15 instead of rounding
        // it to 0.0 / 0.1.
        subtitleDelayInput = SubtitleOffsetText.valueText(subtitleDelay)
        showSubtitleDelayPrompt = true
    }

    @discardableResult
    func submitSubtitleDelayInput() -> Bool {
        guard let value = SubtitleOffsetText.parse(subtitleDelayInput) else {
            return false
        }
        setSubtitleDelay(value)
        return true
    }

    private func showSubtitleNotice(_ text: String) {
        subtitleNoticeWorkItem?.cancel()
        subtitleDelayNotice = text
        let work = DispatchWorkItem { [weak self] in self?.subtitleDelayNotice = nil }
        subtitleNoticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    func selectAudio(_ track: AudioTrack) {
        selectedAudioID = track.id
        savedAudioID = track.id
        if let engineID = track.engineID {
            engine.setAudioTrack(id: engineID)
        }
        showControlsTemporarily()
    }

    func selectAudioDevice(_ id: String) {
        engine.setProperty("audio-device", id)
        selectedAudioDeviceID = id
    }

    func setAudioLayout(_ layout: String) {
        engine.setAudioChannels(layout)
    }

    func setSpeed(_ speed: Double) {
        self.speed = speed
        engine.setSpeed(speed)
        showControlsTemporarily()
    }

    func saveProgress(finished: Bool? = nil) {
        guard duration > 0 else { return }
        let savedPosition = currentPosition
        reportJellyfinProgress()
        reportPlexProgress()
        let resolvedFinished = finished ?? (hasFinished || ResumePolicy.isFinished(position: savedPosition, duration: duration))
        store.update(
            fingerprint: fingerprint,
            duration: duration,
            position: savedPosition,
            displayTitle: title,
            audioTrackID: selectedAudioID,
            subtitleTrackID: selectedSubtitleID,
            finished: resolvedFinished,
            sourceKind: item.sourceKind,
            sourceID: item.sourceID,
            remotePath: item.remotePath,
            remoteURL: item.isRemote ? item.playbackURL.absoluteString : nil,
            seriesKey: item.seriesKey,
            episodeLabel: item.episodeLabel
        )
        if resolvedFinished {
            reportPlexStop()
        }
    }

    private func handleStreamEnd(_ end: PlaybackEndSnapshot) {
        guard !hasFinished, fileLoaded else { return }
        switch PlaybackEndPolicy.verdict(isRemote: item.isRemote, end: end) {
        case .finished: finishPlayback()
        case .interrupted: interruptPlayback()
        }
    }

    /// The connection dropped mid-video: offer a retry at this position and
    /// leave the item unfinished, here and on the server.
    private func interruptPlayback() {
        isStreamInterrupted = true
        isOpening = false
        isReconnecting = false
        isBuffering = false
        isNetworkStalled = true
        saveProgress()
        pinControls()
    }

    private func finishPlayback() {
        hasFinished = true
        saveProgress(finished: true)
        reportJellyfinStop(wait: false)
        reportPlexStop()
        onFinished?()
        pinControls()
    }

    private func reportPlexStart() {
        guard let client = plexClient, let context = plexContext, !hasReportedPlexStart else { return }
        hasReportedPlexStart = true
        let time = initialPosition
        Task.detached {
            await client.reportTimeline(
                ratingKey: context.ratingKey,
                partKey: context.partKey,
                state: "playing",
                time: time,
                duration: context.duration
            )
        }
    }

    private func reportPlexProgress() {
        guard let client = plexClient, let context = plexContext, !hasReportedPlexStop else { return }
        let time = position
        let state = isPaused ? "paused" : "playing"
        let total = duration > 0 ? duration : context.duration
        Task.detached {
            await client.reportTimeline(
                ratingKey: context.ratingKey,
                partKey: context.partKey,
                state: state,
                time: time,
                duration: total
            )
        }
    }

    private func reportPlexStop() {
        guard let client = plexClient, let context = plexContext, !hasReportedPlexStop else { return }
        hasReportedPlexStop = true
        let time = position
        let total = duration > 0 ? duration : context.duration
        Task.detached {
            await client.reportTimeline(
                ratingKey: context.ratingKey,
                partKey: context.partKey,
                state: "stopped",
                time: time,
                duration: total
            )
            await client.scrobble(ratingKey: context.ratingKey)
        }
    }

    private func reportJellyfinStart() {
        guard let client = jellyfinClient, let context = jellyfinContext, !hasReportedStart else { return }
        hasReportedStart = true
        let position = initialPosition
        let paused = isPaused
        Task.detached {
            await client.reportStart(
                itemID: context.itemID,
                mediaSourceID: context.mediaSourceID,
                playSessionID: context.playSessionID,
                position: position,
                isPaused: paused
            )
        }
    }

    private func reportJellyfinProgress() {
        guard let client = jellyfinClient, let context = jellyfinContext, !hasReportedStop else { return }
        let current = currentPosition
        let paused = isPaused
        Task.detached {
            await client.reportProgress(
                itemID: context.itemID,
                mediaSourceID: context.mediaSourceID,
                playSessionID: context.playSessionID,
                position: current,
                isPaused: paused
            )
        }
    }

    private func reportJellyfinStop(wait: Bool) {
        guard let client = jellyfinClient, let context = jellyfinContext, !hasReportedStop else { return }
        hasReportedStop = true
        let current = currentPosition
        if wait {
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                await client.reportStopped(
                    itemID: context.itemID,
                    mediaSourceID: context.mediaSourceID,
                    playSessionID: context.playSessionID,
                    position: current
                )
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 0.8)
        } else {
            Task.detached {
                await client.reportStopped(
                    itemID: context.itemID,
                    mediaSourceID: context.mediaSourceID,
                    playSessionID: context.playSessionID,
                    position: current
                )
            }
        }
    }

    func finishSession() {
        saveProgress()
        reportJellyfinStop(wait: true)
    }

    private func scheduleThumbnailPrefetch() {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DISABLE_THUMB_PREFETCH"] != "1",
              ProcessInfo.processInfo.environment["OPENFUSE_THUMB_BENCHMARK"] != "1",
              duration > 10 else { return }
        Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !self.isBuffering else { return }
            let targets = [self.position - 30, self.position - 15, self.position + 15, self.position + 30]
                .filter { $0 > 1 && $0 < self.duration - 1 }
            for target in targets {
                guard !self.isBuffering, !Task.isCancelled else { continue }
                _ = await self.thumbnails.image(for: target)
            }
        }
    }

    private func scheduleThumbnailBenchmark() {
        guard ProcessInfo.processInfo.environment["OPENFUSE_THUMB_BENCHMARK"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, self.duration > 10 else { return }
            Task { @MainActor in
                var cold: [Double] = []
                var hot: [Double] = []
                let times = (0..<60).map { index in
                    self.duration * (0.05 + 0.9 * Double(index % 30) / 30.0)
                }
                for (index, time) in times.enumerated() {
                    let started = CFAbsoluteTimeGetCurrent()
                    _ = await self.thumbnails.image(for: time)
                    let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
                    if index < 30 { cold.append(ms) } else { hot.append(ms) }
                }
                func percentile(_ values: [Double], _ p: Double) -> Int {
                    guard !values.isEmpty else { return 0 }
                    let sorted = values.sorted()
                    return Int(sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))])
                }
                self.thumbnailBenchmarkSamples = cold.count
                self.thumbnailBenchmarkP50 = percentile(cold, 0.5)
                self.thumbnailBenchmarkP95 = percentile(cold, 0.95)
                self.thumbnailBenchmarkHotP95 = percentile(hot, 0.95)
            }
        }
    }

    private func scheduleRecentThumbnailCapture() {
        guard let supportDirectory else { return }
        let directory = supportDirectory.appendingPathComponent("RecentThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hash = abs(item.fingerprint.resumeKey.hashValue)
        let path = directory.appendingPathComponent("\(hash).png")
        var mapping = UserDefaults.standard.dictionary(forKey: "openfuse.recentThumbMap") as? [String: String] ?? [:]
        mapping[item.fingerprint.resumeKey] = path.path
        UserDefaults.standard.set(mapping, forKey: "openfuse.recentThumbMap")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, self.position > 0.2 else { return }
            self.engine.screenshot(to: path)
        }
    }

    func stopAndClose() {
        PlaybackTrace.mark("player.stopAndClose.begin")
        saveProgress()
        reportJellyfinStop(wait: true)
        progressTimer?.invalidate()
        progressTimer = nil
        controlsTimer?.invalidate()
        controlsTimer = nil
        cacheStalenessTimer?.invalidate()
        cacheStalenessTimer = nil
        PreviewTransfers.shared.isHeld = false
        revealCursor()
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        for observer in menuTrackingObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        menuTrackingObservers = []
        trackedMenuCount = 0
        chromeHolds.remove("menu-tracking")
        thumbnails.shutdown()
        subtitleResyncWorkItem?.cancel()
        volumeHUDWorkItem?.cancel()
        volumeHUDWorkItem = nil
        engine.pause()
        PlaybackTrace.mark("player.stopAndClose.engineShutdown.begin")
        engine.stop()
        PlaybackTrace.mark("player.stopAndClose.engineShutdown.end")
        onClose?()
    }

    func freeze(at target: Double) {
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                if self.position >= target {
                    self.pause()
                    timer.invalidate()
                    self.pinControls()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func selectSubtitle(language tag: String, attempts: Int) {
        guard attempts > 0 else {
            statusMessage = "未找到语言为 \(tag) 的字幕轨"
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            if self.subtitleTracks.isEmpty {
                self.selectSubtitle(language: tag, attempts: attempts - 1)
                return
            }
            let match = self.subtitleTracks.first { track in
                guard let language = track.language else { return false }
                return language == tag || language.hasPrefix(tag + "-") || language.hasPrefix(tag)
            }
            if let match {
                self.selectSubtitle(match, userInitiated: false)
            } else {
                self.selectSubtitle(language: tag, attempts: attempts - 1)
            }
        }
    }

    func captureScreenshot(to path: URL) {
        engine.screenshot(to: path)
    }

    func showControlsTemporarily(delay: TimeInterval = PlayerModel.chromeIdleDelay) {
        debugTimeline("controls shown")
        revealCursor()
        showControls = true
        scheduleControlsHide(after: delay)
    }

    /// Hides the panel on demand (Esc). Unlike the idle timer this ignores
    /// `isPaused` and the hold set: it is an explicit user request.
    func hideControls() {
        debugTimeline("controls hidden (explicit)")
        controlsTimer?.invalidate()
        controlsTimer = nil
        showControls = false
        hideCursor()
    }

    /// Playback ended (or an acceptance run froze the picture): keep the panel
    /// up until playback starts again, whatever the idle timer says.
    private func pinControls() {
        controlsPinned = true
        controlsTimer?.invalidate()
        controlsTimer = nil
        revealCursor()
        if !showControls { showControls = true }
    }

    /// Keeps the panel visible while the user is interacting with it. Multiple
    /// independent reasons can hold it at once (hover + subtitle popover).
    /// Keeps the panel visible while the user is navigating with the
    /// keyboard, and releases the hold shortly after the last key.
    func noteKeyboardActivity() {
        revealCursor()
        if !showControls { showControls = true }
        setChromeHold("keyboard", true)
        keyboardHoldTask?.cancel()
        keyboardHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.setChromeHold("keyboard", false)
        }
    }

    private func noteMenuTracking(began: Bool) {
        trackedMenuCount = max(0, trackedMenuCount + (began ? 1 : -1))
        setChromeHold("menu-tracking", trackedMenuCount > 0)
    }

    private func resetMenuTracking() {
        trackedMenuCount = 0
        setChromeHold("menu-tracking", false)
    }

    func setChromeHold(_ reason: String, _ held: Bool) {
        let changed = held ? chromeHolds.insert(reason).inserted : chromeHolds.remove(reason) != nil
        guard changed else { return }
        if held {
            controlsTimer?.invalidate()
            revealCursor()
            if !showControls { showControls = true }
        } else {
            scheduleControlsHide()
        }
    }

    /// Test/automation snapshot: reasons currently keeping the panel visible.
    var chromeHoldReasons: [String] { chromeHolds.sorted() }

    func recordPanelLayout(origin: CGPoint, size: CGSize, containerSize: CGSize? = nil) {
        lastPanelOrigin = origin
        lastPanelSize = size
        if let containerSize { lastPanelContainerSize = containerSize }
    }

    func noteMouseActivity() {
        // The cursor comes back on the very first move, before the throttle, so
        // it never stays hidden while the user is moving it.
        revealCursor()
        let now = Date().timeIntervalSince1970
        guard now - lastMouseNote > 0.4 else { return }
        lastMouseNote = now
        debugTimeline("controls shown")
        if !showControls { showControls = true }
        scheduleControlsHide()
    }

    /// The pointer left the player. Infuse fades its panel out right away here
    /// instead of waiting for the idle timer. The cursor stays visible: it is
    /// outside the picture now and may be heading for another app.
    func noteMouseExited() {
        revealCursor()
        controlsTimer?.invalidate()
        controlsTimer = nil
        hideControlsIfIdle(hideCursor: false)
    }

    private func scheduleControlsHide(after delay: TimeInterval = PlayerModel.chromeIdleDelay) {
        controlsTimer?.invalidate()
        // Acceptance switch: keep the control bar on screen so UI hit-testing can
        // be exercised without a real mouse hover.
        guard ProcessInfo.processInfo.environment["OPENFUSE_FORCE_CONTROLS"] != "1" else { return }
        // VoiceOver users drive the panel from the keyboard and need it to stay
        // put; Infuse skips its auto-hide timer while VoiceOver is running.
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return }
        controlsTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.hideControlsIfIdle()
            }
        }
    }

    /// Hides the panel unless something still needs it on screen. The timer may
    /// have fired just before the mouse entered the panel, so the hold set is
    /// re-checked here and a queued tick can never hide controls the user is
    /// interacting with.
    ///
    /// A paused player keeps its panel and cursor: without a visible play button
    /// the picture is an unresponsive-looking rectangle, and on a 0.9.13 build
    /// that auto-hid on pause the only way back was moving the mouse. Playback
    /// still fades the panel out as before.
    private func hideControlsIfIdle(hideCursor shouldHideCursor: Bool = true) {
        guard showControls,
              !isPaused,
              chromeHolds.isEmpty,
              !isScrubbing,
              !controlsPinned,
              ProcessInfo.processInfo.environment["OPENFUSE_FORCE_CONTROLS"] != "1",
              !NSWorkspace.shared.isVoiceOverEnabled
        else { return }
        debugTimeline("controls hidden")
        showControls = false
        if shouldHideCursor { hideCursor() }
    }

    /// Infuse hides the cursor together with the panel (`NSCursor
    /// setHiddenUntilMouseMoves:`) so a resting pointer does not sit on the
    /// picture. AppKit reveals it again on the next mouse move by itself.
    private func hideCursor() {
        // Not while the app is in the background: the pointer belongs to
        // whatever window is in front of us then.
        guard NSApp.isActive, !cursorHidden else { return }
        cursorHidden = true
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    /// Undoes `hideCursor()`. AppKit un-hides the cursor on the first mouse move
    /// on its own, so this only matters for keyboard / popover reveals.
    func revealCursor() {
        guard cursorHidden else { return }
        cursorHidden = false
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

import Combine
import Foundation
import OpenFuseCore
import SwiftUI

/// Downloads titles, introductions and episode names of whole sources in the
/// background, so the library shows them without a visit to every folder.
///
/// One source at a time. `AppModel` says when a source was added, scanned or
/// removed; this object owns the queue, the progress line and cancellation.
@MainActor
final class MetadataPrefetchController: ObservableObject {
    static let enabledKey = "openfuse.metadataPrefetch"

    enum Target {
        case webdav(WebDAVSource)
        case smb(SMBSource)
        case jellyfin(JellyfinSource)

        var id: String {
            switch self {
            case .webdav(let source): return source.id
            case .smb(let source): return source.id
            case .jellyfin(let source): return source.id
            }
        }

        var name: String {
            switch self {
            case .webdav(let source): return source.name
            case .smb(let source): return source.name
            case .jellyfin(let source): return source.name
            }
        }

        /// `source_kind` in the library.
        var kinds: [String] {
            switch self {
            case .webdav: return ["webdav"]
            case .smb: return ["smb"]
            case .jellyfin: return ["jellyfin", "emby"]
            }
        }
    }

    enum Reason {
        /// Startup, a new source, a new language: only what is due.
        case automatic
        /// The user scanned the source, so there may be new files.
        case scanned
        /// 「更新影视资料」.
        case manual
    }

    struct Status: Equatable {
        var text: String
        var isRunning: Bool
        var fraction: Double?
    }

    private struct Request {
        var target: Target
        var reason: Reason
    }

    @Published private(set) var status: Status?
    /// Sent after downloaded details reached `AppModel.libraryWorks`.
    let libraryDidChange = PassthroughSubject<Void, Never>()

    private unowned let model: AppModel
    private let store: SourceIndexStore
    private var queue: [Request] = []
    private var removals: [Target] = []
    private var worker: Task<Void, Never>?
    private var running: (id: String, task: Task<Void, Never>)?
    private var schedule: Task<Void, Never>?
    private var pendingReload: Task<Void, Never>?
    /// The user stopped a download: do not start again by itself this session.
    private var isStopped = false

    init(model: AppModel) {
        self.model = model
        store = SourceIndexStore(
            directory: model.supportDirectory.appendingPathComponent("SourceIndex", isDirectory: true)
        )
    }

    /// Off by the user's choice, or for acceptance runs that count requests.
    static var isAutomatic: Bool {
        ProcessInfo.processInfo.environment["OPENFUSE_METADATA_PREFETCH"] != "0"
            && UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    // MARK: - Requests

    /// Passes left unfinished continue shortly after launch, once the window is
    /// up; afterwards every source is looked at once an hour and is due once a day.
    func startSchedule() {
        guard schedule == nil else { return }
        schedule = Task { [weak self] in
            var delay: UInt64 = 5
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard let self else { return }
                if !self.isStopped { self.enqueueAll() }
                delay = 60 * 60
            }
        }
        let service = model.metadataService()
        Task.detached(priority: .background) { await service.pruneCache() }
    }

    func enqueueAll(reason: Reason = .automatic) {
        isStopped = false
        for target in allTargets { enqueue(target, reason: reason) }
    }

    func enqueue(_ target: Target, reason: Reason = .automatic) {
        if reason != .manual {
            let isRunning = running?.id == target.id && running?.task.isCancelled == false
            guard Self.isAutomatic, !isRunning || reason == .scanned else { return }
        }
        if let index = queue.firstIndex(where: { $0.target.id == target.id }) {
            if reason != .automatic { queue[index] = Request(target: target, reason: reason) }
        } else {
            queue.append(Request(target: target, reason: reason))
        }
        startWorker()
    }

    /// The metadata language changed: what is running is for the old one.
    func languageDidChange() {
        running?.task.cancel()
        model.reloadLibrary()
        libraryDidChange.send()
        enqueueAll()
        if let id = running?.id, let target = allTargets.first(where: { $0.id == id }), Self.isAutomatic {
            queue.append(Request(target: target, reason: .automatic))
        }
    }

    func cancel() {
        isStopped = true
        queue.removeAll()
        running?.task.cancel()
        status = nil
    }

    func dismissStatus() {
        if status?.isRunning == false { status = nil }
    }

    /// Stops work for a source and deletes everything kept for it.
    func remove(_ target: Target) {
        queue.removeAll { $0.target.id == target.id }
        for kind in target.kinds { try? model.libraryStore.removeSource(kind: kind, sourceID: target.id) }
        store.remove(sourceID: target.id)
        reload()
        if running?.id == target.id {
            // Once more when the job has ended, for what it wrote until then.
            running?.task.cancel()
            removals.append(target)
            startWorker()
        } else {
            let service = model.metadataService()
            Task { await service.removeSource(sourceID: target.id) }
        }
    }

    private var allTargets: [Target] {
        model.sources.map(Target.webdav) + model.smbSources.map(Target.smb) + model.jellyfinSources.map(Target.jellyfin)
    }

    // MARK: - Worker

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self {
                if let target = self.removals.first {
                    self.removals.removeFirst()
                    // Added again meanwhile: the data is for the same source.
                    if !self.allTargets.contains(where: { $0.id == target.id }) { await self.purge(target) }
                } else if let request = self.queue.first {
                    self.queue.removeFirst()
                    let task = Task { await self.run(request) }
                    self.running = (request.target.id, task)
                    await task.value
                    self.running = nil
                    if task.isCancelled, self.status?.isRunning == true { self.status = nil }
                } else {
                    self.worker = nil
                    return
                }
            }
        }
    }

    private func purge(_ target: Target) async {
        for kind in target.kinds { try? model.libraryStore.removeSource(kind: kind, sourceID: target.id) }
        store.remove(sourceID: target.id)
        await model.metadataService().removeSource(sourceID: target.id)
        reload()
    }

    private func run(_ request: Request) async {
        do {
            switch request.target {
            case .webdav(let source): try await runWebDAV(source, reason: request.reason)
            case .smb(let source): try await runSMB(source, reason: request.reason)
            case .jellyfin(let source): try await runServer(source, reason: request.reason)
            }
        } catch is CancellationError {
            // `cancel()` or `remove(_:)` already updated the status.
        } catch {
            // Some clients report a cancelled request as an error of their own.
            guard running?.task.isCancelled != true else { return }
            let isNew = store.state(sourceID: request.target.id).completedAt.isEmpty
            if request.reason == .manual || isNew {
                finish("「\(request.target.name)」的影视资料未能更新：\(Self.describe(error))")
            } else {
                status = nil
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case SourceIndexError.unauthorized: return "用户名或密码不正确"
        case SourceIndexError.unavailable: return "无法连接服务器，稍后会自动重试"
        default: return error.localizedDescription
        }
    }

    // MARK: - WebDAV and SMB

    private func runWebDAV(_ source: WebDAVSource, reason: Reason) async throws {
        let service = model.metadataService()
        let language = service.language.identifier
        guard reason != .automatic || store.state(sourceID: source.id).needsPass(language: language) else { return }
        guard let client = model.webdavClient(for: source, prompting: reason == .manual) else {
            if reason == .manual { throw WebDAVError.missingCredential(sourceName: source.name) }
            return
        }
        let store = store
        var snapshot = await Task.detached(priority: .utility) {
            store.load(sourceID: source.id) ?? SourceIndexSnapshot()
        }.value
        let isOld = snapshot.listedAt.map { Date().timeIntervalSince($0) >= 24 * 60 * 60 } ?? false
        if reason != .automatic || (snapshot.isListed && isOld) { snapshot.restartListing() }

        let pause = pauseWhilePlaying()
        if !snapshot.isListed {
            status = Status(text: "正在读取「\(source.name)」的目录…", isRunning: true)
            snapshot = try await SourceIndexer.list(snapshot, reader: client, pause: pause) { partial in
                store.save(partial, sourceID: source.id)
            }
        }
        // A scan the user started writes the same rows; let it finish first.
        while model.isScanningLibrary { try await Task.sleep(nanoseconds: 1_000_000_000) }
        let library = model.libraryStore
        let posters = model.supportDirectory.appendingPathComponent("PosterCache", isDirectory: true)
        let listed = snapshot
        let rejected = store.state(sourceID: source.id).rejectedPaths
        try await Task.detached(priority: .utility) {
            let known = try library.knownRemoteFiles(kind: "webdav", sourceID: source.id)
            let index = SourceIndexer.library(
                from: listed, source: source, reader: client, known: known,
                rejectedPaths: rejected, posterCacheDirectory: posters
            )
            // An empty listing is more likely a disk that is not mounted than a
            // library the user emptied.
            if !index.works.isEmpty {
                try library.replace(source: index, preservingRemotePrefixes: index.failedPaths)
            }
        }.value
        try Task.checkCancellation()
        reload()
        try await download(
            target: .webdav(source), reader: client, snapshot: snapshot, service: service, reason: reason, pause: pause
        )
    }

    /// The SMB scan runs when the source is added and already fills the library;
    /// only the public details are missing.
    private func runSMB(_ source: SMBSource, reason: Reason) async throws {
        let service = model.metadataService()
        var snapshot = SourceIndexSnapshot()
        guard reason != .automatic || store.state(sourceID: source.id).needsPass(language: service.language.identifier) else { return }
        while model.isScanningLibrary { try await Task.sleep(nanoseconds: 1_000_000_000) }
        let paths = try model.libraryStore.knownRemoteFiles(kind: "smb", sourceID: source.id).keys
        guard !paths.isEmpty else { return }
        snapshot.directories = Dictionary(grouping: paths.sorted().map { path in
            SourceIndexSnapshot.File(path: path, name: (path as NSString).lastPathComponent, size: 0)
        }) { ($0.path as NSString).deletingLastPathComponent }
        try await download(
            target: .smb(source), reader: NoSidecarReader(), snapshot: snapshot, service: service,
            reason: reason, pause: pauseWhilePlaying()
        )
    }

    private func download(
        target: Target,
        reader: any RemoteDirectoryReading,
        snapshot: SourceIndexSnapshot,
        service: RemoteMetadataService,
        reason: Reason,
        pause: @escaping @Sendable () async -> Void
    ) async throws {
        let language = service.language.identifier
        let state = store.state(sourceID: target.id)
        let isFirst = state.completedAt[language] == nil
        // An app that stays open for days would answer from memory forever.
        await service.forgetSessionResults()
        if reason == .manual { await service.retryNow() }
        let pass = MetadataPrefetchPass(
            resolver: DirectoryMetadataResolver(service: service, reader: reader, sourceID: target.id),
            library: model.libraryStore,
            sourceKind: target.kinds[0],
            refresh: reason == .manual ? .update : .whenStale,
            rejectedPaths: state.rejectedPaths,
            correction: { [weak self] folder in await self?.correction(for: folder, sourceID: target.id) ?? .init() }
        )
        let result = try await pass.run(snapshot: snapshot, pause: pause) { [weak self] progress in
            await self?.show(progress)
        }
        // Folders opened earlier in this session show the new result as well.
        model.forgetDirectoryMetadata(sourceID: target.id)
        reload()
        try await downloadPosters(sourceID: target.id, pause: pause)
        try Task.checkCancellation()

        // Works that could not be asked are due again in six hours, not at the
        // next hourly look: a site that is blocked stays blocked.
        let completed = result.failed == 0 ? Date() : Date().addingTimeInterval(-18 * 60 * 60)
        store.update(sourceID: target.id) { $0.completedAt[language] = completed }

        guard reason == .manual || isFirst, result.total > 0 else {
            status = nil
            return
        }
        var text = "「\(target.name)」影视资料已更新：\(result.matched) 部已匹配"
        if result.unmatched > 0 { text += "，\(result.unmatched) 部未匹配" }
        if result.failed > 0 { text += "，\(result.failed) 部暂时无法获取，稍后会自动重试" }
        finish(text)
    }

    private func correction(for folder: String, sourceID: String) -> MetadataPrefetchPass.Correction {
        let match = model.directoryMatchOverrides["\(sourceID)|\(folder)"]
        return .init(
            title: match?.title, year: match?.year, override: model.libraryOverrides["webdav:\(sourceID):\(folder)"]
        )
    }

    /// Pictures of the works themselves, so the library is complete offline.
    private func downloadPosters(sourceID: String, pause: @Sendable () async -> Void) async throws {
        let urls = model.libraryWorks.filter { $0.sourceID == sourceID }.compactMap { model.posterURL(for: $0) }
        for url in urls where !url.isFileURL {
            await pause()
            try Task.checkCancellation()
            await model.imageLoader.prefetch(url)
        }
    }

    // MARK: - Jellyfin and Emby

    /// These servers have their own metadata; nothing is asked elsewhere. A
    /// failure keeps the library as it was, whatever the reason.
    private func runServer(_ source: JellyfinSource, reason: Reason) async throws {
        let state = store.state(sourceID: source.id)
        // Only a manual scan reaches here as `.scanned`, and it did all this.
        guard reason == .manual || (reason == .automatic && state.needsPass(language: "server")) else { return }
        guard let client = model.jellyfinClient(for: source, prompting: reason == .manual) else {
            if reason == .manual { throw JellyfinError.unauthorized }
            return
        }
        let pause = pauseWhilePlaying()
        await pause()
        status = Status(text: "正在下载「\(source.name)」的影视资料…", isRunning: true)
        while model.isScanningLibrary { try await Task.sleep(nanoseconds: 1_000_000_000) }
        let token = ScanCancellationToken()
        let result = try await withTaskCancellationHandler {
            try await LibraryScanner.scanJellyfin(source: source, client: client, token: token)
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()
        guard !result.hasTransientFailure else { throw SourceIndexError.unavailable }
        let library = model.libraryStore
        try await Task.detached(priority: .utility) { try library.replace(source: result.library) }.value
        try Task.checkCancellation()
        reload()
        try await downloadPosters(sourceID: source.id, pause: pause)
        try Task.checkCancellation()
        store.update(sourceID: source.id) { $0.completedAt["server"] = Date() }
        if reason == .manual || state.completedAt.isEmpty {
            finish("「\(source.name)」影视资料已更新：\(result.library.works.count) 部作品")
        } else {
            status = nil
        }
    }

    // MARK: - AppModel events

    func didScan(_ source: WebDAVSource, rejectedPaths: [String]) {
        store.update(sourceID: source.id) { $0.rejectedPaths = Set(rejectedPaths) }
        enqueue(.webdav(source), reason: .scanned)
    }

    /// An opened folder resolved its metadata; show the same in the library.
    func didLoad(_ metadata: DirectoryMetadata, sourceID: String, path: String, entries: [RemoteEntry], language: String) {
        let library = model.libraryStore
        Task {
            await Task.detached(priority: .utility) {
                MetadataPrefetchPass.save(
                    metadata, directory: path, entries: entries, library: library, sourceID: sourceID, language: language
                )
            }.value
            reloadSoon()
        }
    }

    // MARK: - Status and reloads

    private func finish(_ text: String) {
        status = Status(text: text, isRunning: false)
    }

    private func show(_ progress: MetadataPrefetchProgress) {
        guard running?.task.isCancelled == false, progress.total > 0 else { return }
        status = Status(
            text: "正在下载影视资料 \(progress.done)/\(progress.total)",
            isRunning: true,
            fraction: Double(progress.done) / Double(progress.total)
        )
        reloadSoon()
    }

    /// Reading the whole library for every finished work would be wasteful.
    private func reloadSoon() {
        guard pendingReload == nil else { return }
        pendingReload = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    private func reload() {
        pendingReload?.cancel()
        pendingReload = nil
        model.reloadLibrary()
        libraryDidChange.send()
    }

    /// Playback has the network to itself.
    private func pauseWhilePlaying() -> @Sendable () async -> Void {
        { [weak self] in
            while await self?.isPlaying == true, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private var isPlaying: Bool {
        model.route == .loading || (model.route == .player && model.player?.isPaused == false)
    }
}

/// SMB rows are already in the library; there are no sidecars to read here.
private struct NoSidecarReader: RemoteDirectoryReading {
    func listDirectory(_ path: String) async throws -> [RemoteEntry] { [] }
    func readFile(_ path: String) async throws -> Data { throw WebDAVError.notFound }
    func remoteURL(for path: String, isDirectory: Bool) -> URL { URL(fileURLWithPath: "/" + path) }
}

/// The progress line above the sidebar's bottom buttons.
struct MetadataPrefetchStatusView: View {
    @ObservedObject var controller: MetadataPrefetchController

    var body: some View {
        if let status = controller.status {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(status.text)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if status.isRunning {
                        if let fraction = status.fraction {
                            ProgressView(value: fraction).controlSize(.small)
                        } else {
                            ProgressView().progressViewStyle(.linear).controlSize(.small)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    status.isRunning ? controller.cancel() : controller.dismissStatus()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(status.isRunning ? "停止下载影视资料" : "关闭")
                .accessibilityLabel(status.isRunning ? "停止下载影视资料" : "关闭")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }
}

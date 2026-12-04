import AppKit
import OpenFuseCore
import OpenFuseData

/// One picture per episode, taken from the episode's own video the way
/// Jellyfin's "Screen Grabber" does: 10% into a file whose length is known,
/// otherwise 10 seconds in. Frames are cached on disk under the support
/// directory and handed to `ImageLoader` as `file://` URLs.
///
/// Capture uses the scrubber preview's private-engine technique
/// (`MPVFrameWriter`); the playback engine is never touched, and a missing
/// password is reported as "no picture" rather than a prompt.
@MainActor
final class EpisodeThumbnailProvider {
    /// Latest end-of-file reason, written from the main-queue callback and
    /// read on the capture queue.
    private final class EndFileSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var reason: String?
        func set(_ value: String?) {
            lock.lock()
            reason = value
            lock.unlock()
        }
        func get() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return reason
        }
    }

    /// Owned by the capture queue: the engine is created and used off the
    /// main actor and rebuilt only when the credentials change.
    private final class EngineBox: @unchecked Sendable {
        var engine: MPVEngine?
        var headers: [String] = []
        let endFile = EndFileSignal()
    }

    struct Statistics: Equatable {
        var diskHits = 0
        var captures = 0
        var failures = 0
        var mergedRequests = 0
    }

    private let directory: URL
    private let scratchDirectory: URL
    private let queue = DispatchQueue(label: "openfuse.episode-thumbs", qos: .utility)
    private let box = EngineBox()
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var failures: Set<String> = []
    private(set) var statistics = Statistics()

    init(directory: URL, scratchDirectory: URL) {
        self.directory = directory
        self.scratchDirectory = scratchDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Frame for `entry`, captured on first use. `nil` when the entry is not a
    /// video, the password is missing, or the capture failed (remembered for
    /// the rest of the process so a card does not retry on every redraw).
    func thumbnail(for entry: RemoteEntry, source: WebDAVSource, password: String?) async -> URL? {
        guard !entry.isDirectory, entry.isPlayableVideo else { return nil }
        let key = EpisodeThumbPolicy.cacheKey(sourceID: source.id, path: entry.path, size: entry.size)
        if let cached = cachedURL(forKey: key) {
            statistics.diskHits += 1
            debug("disk", key: key, ms: 0)
            return cached
        }
        if failures.contains(key) { return nil }
        if let existing = inFlight[key] {
            statistics.mergedRequests += 1
            return await existing.value
        }
        guard let password else {
            debug("no-password", key: key, ms: 0)
            return nil
        }
        // Same header as playback (`MediaItem.webdav` / `WebDAVClient`).
        let headers: [String]
        if source.username.isEmpty && password.isEmpty {
            headers = []
        } else {
            let token = Data("\(source.username):\(password)".utf8).base64EncodedString()
            headers = ["Authorization: Basic \(token)"]
        }
        let task = Task { @MainActor in
            await self.capture(key: key, url: entry.url, headers: headers)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    func cachedURL(forKey key: String) -> URL? {
        let file = directory.appendingPathComponent(EpisodeThumbPolicy.fileName(forKey: key))
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    private func capture(key: String, url: URL, headers: [String]) async -> URL? {
        let started = CFAbsoluteTimeGetCurrent()
        let box = self.box
        let scratchDirectory = scratchDirectory
        let data: Data? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(
                    returning: Self.captureSync(box: box, url: url, headers: headers, scratchDirectory: scratchDirectory)
                )
            }
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        guard let data else {
            failures.insert(key)
            statistics.failures += 1
            debug("failure", key: key, ms: ms)
            return nil
        }
        let file = directory.appendingPathComponent(EpisodeThumbPolicy.fileName(forKey: key))
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            failures.insert(key)
            statistics.failures += 1
            debug("write-failure", key: key, ms: ms)
            return nil
        }
        statistics.captures += 1
        debug("capture", key: key, ms: ms)
        return file
    }

    // MARK: - Queue-only work

    nonisolated private static func captureSync(
        box: EngineBox,
        url: URL,
        headers: [String],
        scratchDirectory: URL
    ) -> Data? {
        if box.engine == nil || box.headers != headers {
            box.engine?.stop()
            box.engine = MPVEngine(
                httpHeaders: headers,
                thumbnailOutput: scratchDirectory,
                thumbnailFormat: "jpg",
                thumbnailWidth: 480
            )
            box.headers = headers
            // Installed once per engine, before any load, so the callback is
            // never swapped while mpv is still delivering the previous file's
            // end-of-file event.
            box.engine?.onEndFile = { reason in box.endFile.set(reason) }
        }
        guard let engine = box.engine else { return nil }
        let signal = box.endFile
        let isLocal = url.isFileURL
        for start in EpisodeThumbPolicy.startAttempts {
            signal.set(nil)
            let data = MPVFrameWriter.writeFrame(
                engine: engine,
                url: url,
                start: start,
                outputDirectory: scratchDirectory,
                extensions: ["jpg"],
                timeout: isLocal ? 5 : 15,
                shouldAbort: { engine in
                    // A load error (bad credentials, 404, unreadable container)
                    // ends the file before any frame; an unseekable stream
                    // cannot honour a percentage, so the plain-offset attempt
                    // follows. Waiting out the timeout would only delay the
                    // poster.
                    if signal.get() == "error" { return true }
                    return start.hasSuffix("%") && engine.getPropertyString("seekable") == "no"
                }
            )
            if let data { return data }
        }
        return nil
    }

    private func debug(_ event: String, key: String, ms: Int) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_EPISODE_THUMBS"] == "1" else { return }
        FileHandle.standardError.write(Data("[epthumb] \(event) key=\(key) ms=\(ms)\n".utf8))
    }
}

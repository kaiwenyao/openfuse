import AppKit
import CryptoKit
import ImageIO
import OpenFuseCore
import OpenFuseData

/// Shared loader for every poster, still and avatar the macOS app shows.
///
/// SwiftUI's `AsyncImage` downloads again on every appearance, waits out the
/// 60 s system timeout on a dead host and decodes multi-megabyte originals on
/// the main thread. This loader adds a memory + disk cache keyed by picture
/// identity (not by token), merges concurrent requests for one picture,
/// bounds the timeout, retries transient failures once, remembers failures for
/// a few minutes and downsamples off the main thread.
@MainActor
final class ImageLoader {
    enum Source: String, Sendable {
        case memory, disk, network, file, failure
    }

    struct Outcome: Sendable {
        var key: String
        var host: String
        var source: Source
        var ms: Int
        var bytes: Int
        var maxPixelSize: Int
        var retries: Int
    }

    enum LoadError: Error {
        /// The same picture failed moments ago; do not hammer the host again.
        case negative
        case badData
        case http(Int)
        case transport
    }

    /// What a download ended with, for the debug log.
    struct Failure: Error {
        let status: Int?
        let retries: Int
    }

    nonisolated static let memoryCostLimit = 96 * 1024 * 1024
    nonisolated static let diskMaxBytes: Int64 = 512 * 1024 * 1024
    nonisolated static let diskMaxFiles = 4000
    static let negativeTTL: TimeInterval = 5 * 60
    static let requestTimeout: TimeInterval = 15
    static let resourceTimeout: TimeInterval = 30

    /// Resolves a picture URL that lives on a WebDAV source. `fresh` asks for a
    /// client rebuilt after a 401 so a rotated password is picked up.
    var authenticatedClient: ((URL, _ fresh: Bool) -> (client: WebDAVClient, path: String)?)?

    private let memory = NSCache<NSString, NSImage>()
    private let diskDirectory: URL
    private let session: URLSession
    private let debugLogURL: URL?
    private let debugQueue = DispatchQueue(label: "openfuse.images.log", qos: .utility)
    /// One unit of work per cache identity, plus how many callers are still
    /// waiting on it. Reference counting is what makes cancellation possible:
    /// an unstructured `Task` never notices that every card which asked for it
    /// has scrolled out of view.
    private struct InFlight {
        let task: Task<(Data, Source, Int), Error>
        var waiters: Int
    }

    /// Idempotent release token, so the cancellation handler and the normal
    /// `defer` cannot both decrement the waiter count.
    private final class WaiterFlag {
        var released = false
    }

    private var inFlight: [String: InFlight] = [:]
    private var failures: [String: Date] = [:]
    /// Pruning enumerates and `stat`s the whole cache directory, so doing it
    /// after every write meant thousands of stat calls per downloaded poster.
    private var writesSincePrune = 0
    private static let pruneInterval = 32
    /// Caps concurrent ImageIO decodes; see `decode(_:maxPixelSize:)`.
    nonisolated private static let decodeGate = DecodeGate(limit: 3)
    private(set) var lastOutcome: Outcome?
    private(set) var statistics: [Source: Int] = [:]

    init(directory: URL, debugLogURL: URL? = nil) {
        diskDirectory = directory
        self.debugLogURL = debugLogURL
        memory.totalCostLimit = Self.memoryCostLimit
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.timeoutIntervalForResource = Self.resourceTimeout
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Synchronous memory hit, so a poster that was seen a moment ago appears
    /// in the same frame the view is laid out.
    func cachedImage(for url: URL, maxPixelSize: Int) -> NSImage? {
        guard let image = memory.object(forKey: Self.memoryKey(url: url, maxPixelSize: maxPixelSize)) else { return nil }
        record(url: url, maxPixelSize: maxPixelSize, source: .memory, ms: 0, bytes: 0, retries: 0)
        return image
    }

    func image(for url: URL, maxPixelSize: Int) async throws -> NSImage {
        if let cached = memory.object(forKey: Self.memoryKey(url: url, maxPixelSize: maxPixelSize)) {
            record(url: url, maxPixelSize: maxPixelSize, source: .memory, ms: 0, bytes: 0, retries: 0)
            return cached
        }
        let started = CFAbsoluteTimeGetCurrent()
        let (data, source, retries) = try await data(for: url)
        guard let image = await Self.decode(data, maxPixelSize: maxPixelSize) else {
            throw LoadError.badData
        }
        let cost = Self.cost(of: image)
        memory.setObject(image, forKey: Self.memoryKey(url: url, maxPixelSize: maxPixelSize), cost: cost)
        let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        record(url: url, maxPixelSize: maxPixelSize, source: source, ms: ms, bytes: data.count, retries: retries)
        return image
    }

    /// Puts a picture into the disk cache without decoding it.
    func prefetch(_ url: URL) async {
        let file = diskDirectory.appendingPathComponent(Self.diskKey(for: url) + ".img")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        _ = try? await data(for: url)
    }

    func removeAll() {
        memory.removeAllObjects()
        inFlight.removeAll()
        failures.removeAll()
    }

    func clearDisk() {
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Bytes

    /// Identity of the bytes behind a URL. Local files fold in size and
    /// modification date so an edited poster is not served from cache.
    nonisolated static func diskKey(for url: URL) -> String {
        if url.isFileURL {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            var items = components?.queryItems ?? []
            if let size = values?.fileSize { items.append(URLQueryItem(name: "size", value: String(size))) }
            if let modified = values?.contentModificationDate {
                items.append(URLQueryItem(name: "mtime", value: String(modified.timeIntervalSince1970)))
            }
            components?.queryItems = items
            if let stamped = components?.url { return ImageLoadPolicy.cacheKey(for: stamped) }
        }
        return ImageLoadPolicy.cacheKey(for: url)
    }

    private static func memoryKey(url: URL, maxPixelSize: Int) -> NSString {
        "\(diskKey(for: url))#\(maxPixelSize)" as NSString
    }

    private static func cost(of image: NSImage) -> Int {
        guard let representation = image.representations.first else { return 1 }
        return max(1, representation.pixelsWide * representation.pixelsHigh * 4)
    }

    /// Returns the encoded bytes for one picture. One download per identity is
    /// shared by every waiter; decoding happens per size afterwards.
    private func data(for url: URL) async throws -> (Data, Source, Int) {
        let key = Self.diskKey(for: url)
        if let failedAt = failures[key], Date().timeIntervalSince(failedAt) < Self.negativeTTL {
            record(url: url, maxPixelSize: 0, source: .failure, ms: 0, bytes: 0, retries: 0)
            throw LoadError.negative
        }
        let diskFile = diskDirectory.appendingPathComponent(key + ".img")

        if url.isFileURL {
            // Local frames are the hottest image path in the app: the same
            // episode still appears in the strip and in the continue-watching
            // card. This branch used to return *before* the in-flight table was
            // consulted, so that file was read and decoded twice in parallel.
            return try await shared(key: key, url: url) {
                guard let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: url) }).value,
                      !data.isEmpty
                else { throw LoadError.badData }
                return (data, .file, 0)
            }
        }

        let diskData = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: diskFile) }).value
        if let data = diskData, !data.isEmpty {
            return (data, .disk, 0)
        }

        return try await shared(key: key, url: url) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.download(url: url, diskFile: diskFile)
        }
    }

    /// Runs `operation` once per cache identity no matter how many callers ask
    /// at the same time, and cancels it once the last waiter is gone.
    private func shared(
        key: String,
        url: URL,
        operation: @escaping @Sendable () async throws -> (Data, Source, Int)
    ) async throws -> (Data, Source, Int) {
        let task: Task<(Data, Source, Int), Error>
        if let existing = inFlight[key] {
            task = existing.task
            inFlight[key]?.waiters += 1
        } else {
            let created = Task { try await operation() }
            task = created
            inFlight[key] = InFlight(task: created, waiters: 1)
        }

        let flag = WaiterFlag()
        defer { releaseWaiter(key, flag: flag) }

        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                // A card scrolled out of view. If it was the last one, stop the
                // download/decode instead of letting it finish behind the user.
                Task { @MainActor [weak self] in self?.releaseWaiter(key, flag: flag) }
            }
        } catch {
            failures[key] = Date()
            let failure = error as? Failure
            record(url: url, maxPixelSize: 0, source: .failure, ms: 0, bytes: 0, retries: failure?.retries ?? 0)
            throw error
        }
    }

    private func releaseWaiter(_ key: String, flag: WaiterFlag) {
        guard !flag.released else { return }
        flag.released = true
        guard var entry = inFlight[key] else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight[key] = nil
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private func download(url: URL, diskFile: URL) async throws -> (Data, Source, Int) {
        var attempt = 0
        var fresh = false
        while true {
            attempt += 1
            do {
                let (data, status) = try await fetch(url: url, fresh: fresh)
                if status == 401, attempt == 1 {
                    // The password rotated since the client was built.
                    fresh = true
                    continue
                }
                if let status, !(200...299).contains(status) {
                    throw LoadError.http(status)
                }
                guard !data.isEmpty else { throw LoadError.badData }
                await Task.detached(priority: .utility) {
                    try? data.write(to: diskFile, options: .atomic)
                }.value
                writesSincePrune += 1
                if writesSincePrune >= Self.pruneInterval {
                    writesSincePrune = 0
                    let directory = diskFile.deletingLastPathComponent()
                    await Task.detached(priority: .utility) {
                        Self.prune(directory: directory)
                    }.value
                }
                return (data, .network, attempt - 1)
            } catch {
                let status = Self.status(of: error)
                guard attempt == 1, ImageLoadPolicy.shouldRetry(status: status) else {
                    throw Failure(status: status, retries: attempt - 1)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// One HTTP attempt. WebDAV pictures go through the source's own client so
    /// they carry Basic auth like the listing does.
    private func fetch(url: URL, fresh: Bool) async throws -> (Data, Int?) {
        if let authenticatedClient, let (client, path) = authenticatedClient(url, fresh) {
            do {
                let (data, response) = try await client.fetch(path: path)
                return (data, response.statusCode)
            } catch let error as WebDAVError {
                if let status = Self.status(of: error) { throw LoadError.http(status) }
                throw LoadError.transport
            }
        }
        var request = URLRequest(url: url)
        request.setValue("OpenFuse/1.0 (https://github.com/kaiwenyao/openfuse)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode)
        } catch {
            throw LoadError.transport
        }
    }

    nonisolated static func status(of error: Error) -> Int? {
        switch error {
        case let error as WebDAVError:
            switch error {
            case .unauthorized: return 401
            case .notFound: return 404
            case .httpStatus(let code): return code
            default: return nil
            }
        case LoadError.http(let code): return code
        default: return nil
        }
    }

    // MARK: - Decode and disk housekeeping

    nonisolated static func decode(_ data: Data, maxPixelSize: Int) async -> NSImage? {
        // Three at a time. Flick-scrolling a 200-item folder used to spawn one
        // unbounded ImageIO decode per card, which is what starved the main
        // thread and turned scrolling into stutter.
        await decodeGate.acquire()
        let image: NSImage? = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }.value
        await decodeGate.release()
        return image
    }

    nonisolated private static func prune(directory: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return }
        let files: [ImageLoadPolicy.CachedFile] = urls.compactMap { url in
            guard url.pathExtension == "img" else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            return ImageLoadPolicy.CachedFile(
                url: url,
                size: Int64(values?.fileSize ?? 0),
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }
        for file in ImageLoadPolicy.evictions(files: files, maxFiles: diskMaxFiles, maxBytes: diskMaxBytes) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    // MARK: - Debug

    private func record(url: URL, maxPixelSize: Int, source: Source, ms: Int, bytes: Int, retries: Int) {
        statistics[source, default: 0] += 1
        lastOutcome = Outcome(
            key: Self.diskKey(for: url),
            host: url.host ?? "",
            source: source,
            ms: ms,
            bytes: bytes,
            maxPixelSize: maxPixelSize,
            retries: retries
        )
        guard debugLogURL != nil,
              ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_IMAGES"] == "1" else { return }
        let payload: [String: Any] = [
            "key": lastOutcome?.key ?? "",
            "host": url.host ?? "",
            "source": source.rawValue,
            "ms": ms,
            "bytes": bytes,
            "maxPixelSize": maxPixelSize,
            "retries": retries,
            "url": Self.redacted(url),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
        var line = data
        line.append(0x0A)
        debugQueue.async { [debugLogURL] in
            guard let debugLogURL else { return }
            if let handle = try? FileHandle(forWritingTo: debugLogURL) {
                handle.seekToEndOfFile()
                handle.write(line)
                try? handle.close()
            } else {
                try? line.write(to: debugLogURL, options: .atomic)
            }
        }
    }

    nonisolated static func redacted(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        components?.queryItems = items.map { item in
            URLQueryItem(name: item.name, value: ImageLoadPolicy.volatileQueryItems.contains(item.name.lowercased()) ? "REDACTED" : item.value)
        }
        return components?.url?.absoluteString ?? url.absoluteString
    }
}

/// Counting semaphore for image decoding.
///
/// `ImageLoader.decode` is `nonisolated static`, so an actor is the natural
/// place to hold the counter; the releaser hands its slot straight to the next
/// waiter instead of decrementing and re-incrementing.
actor DecodeGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

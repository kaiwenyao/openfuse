import Darwin
import Foundation

/// Measures how fast the playback engine is really receiving data, from the
/// kernel's per-connection counters (`TCP_CONNECTION_INFO`) of this process's
/// own sockets. It sends nothing and needs no cooperation from mpv, so it also
/// works before `file-loaded` and while a seek waits for the server.
///
/// Which sockets are playback: mpv's HTTP client (libcurl) enables
/// `SO_KEEPALIVE`; `URLSession` (artwork, metadata) does not. Preview engines
/// use the same client and announce themselves through `PreviewTransfers`.
/// If mpv ever falls back to another HTTP client nothing matches, and callers
/// use mpv's own `cache-speed`.
@MainActor
public final class PlaybackTransferMonitor {
    private var estimator = PlaybackTransferEstimator()
    private var previewToken = PreviewTransfers.shared.token()

    public init() {}

    /// False when nothing could be attributed to playback; use mpv's speed.
    public var hasTrackedConnection: Bool { estimator.hasTrackedConnection }

    /// Call right before `loadfile`. `loopbackPort` is the port of the in-app
    /// SMB stream server; its upstream SMB connection must not count twice.
    public func begin(loopbackPort: Int? = nil) {
        _ = PreviewTransfers.shared.wasActive(since: &previewToken)
        estimator.begin(
            existing: Self.openConnections(),
            remotePort: loopbackPort.flatMap(UInt16.init(exactly:)),
            at: Self.now
        )
    }

    public func beginStage() {
        // Book what arrived since the last sample to the previous stage.
        _ = sample()
        estimator.beginStage(at: Self.now)
    }

    public func sample() -> TransferReading {
        let ambiguous = PreviewTransfers.shared.wasActive(since: &previewToken)
        estimator.add(Self.openConnections(), ambiguous: ambiguous, at: Self.now)
        return estimator.reading
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Keep-alive TCP connections currently open in this process.
    nonisolated static func openConnections() -> [TransferSocket] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, &list, Int32(list.count * stride))
        guard used > 0 else { return [] }
        return list.prefix(Int(used) / stride)
            .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }
            .compactMap { connection(descriptor: $0.proc_fd) }
    }

    /// The descriptor may be closed by its owner at any time; every call here
    /// only reads and simply fails in that case.
    nonisolated private static func connection(descriptor: Int32) -> TransferSocket? {
        var keepAlive: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_KEEPALIVE, &keepAlive, &length) == 0, keepAlive != 0 else { return nil }
        var info = tcp_connection_info()
        length = socklen_t(MemoryLayout<tcp_connection_info>.size)
        guard getsockopt(descriptor, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &length) == 0,
              let localPort = port(descriptor, getsockname),
              let remotePort = port(descriptor, getpeername)
        else { return nil }
        return TransferSocket(
            descriptor: descriptor,
            localPort: localPort,
            remotePort: remotePort,
            receivedBytes: info.tcpi_rxbytes
        )
    }

    nonisolated private static func port(
        _ descriptor: Int32,
        _ query: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32
    ) -> UInt16? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        return withUnsafeMutablePointer(to: &storage) { pointer -> UInt16? in
            let status = pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { query(descriptor, $0, &length) }
            guard status == 0 else { return nil }
            switch Int32(pointer.pointee.ss_family) {
            case AF_INET:
                return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            case AF_INET6:
                return pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
            default:
                return nil
            }
        }
    }
}

/// Bookkeeping of preview-frame downloads (scrubber and episode thumbnails),
/// written from their capture queues and read by `PlaybackTransferMonitor`.
public final class PreviewTransfers: @unchecked Sendable {
    public static let shared = PreviewTransfers()

    private let lock = NSLock()
    private var active = 0
    private var started = 0
    private var held = false

    /// True while playback opens or seeks: captures give up their connections
    /// and wait, so they neither take bandwidth from it nor blur its speed.
    public var isHeld: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return held
        }
        set {
            lock.lock()
            held = newValue
            lock.unlock()
        }
    }

    public func track<T>(_ body: () -> T) -> T {
        lock.lock()
        active += 1
        started += 1
        lock.unlock()
        defer {
            lock.lock()
            active -= 1
            lock.unlock()
        }
        return body()
    }

    /// Opaque position in the history of captures.
    struct Token {
        var started: Int
        var active: Bool
    }

    func token() -> Token {
        lock.lock()
        defer { lock.unlock() }
        return Token(started: started, active: active > 0)
    }

    /// True when a capture ran at any moment since `token`, which moves on.
    func wasActive(since token: inout Token) -> Bool {
        let current = self.token()
        defer { token = current }
        return current.active || token.active || current.started != token.started
    }
}

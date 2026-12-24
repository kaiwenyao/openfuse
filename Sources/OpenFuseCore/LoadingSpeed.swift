import Foundation

/// One playback TCP connection as the kernel sees it.
public struct TransferSocket: Equatable, Sendable {
    /// A descriptor number is reused after `close`; the local port tells two
    /// connections on the same number apart.
    public struct Key: Hashable, Sendable {
        public var descriptor: Int32
        public var localPort: UInt16
        public init(descriptor: Int32, localPort: UInt16) {
            self.descriptor = descriptor
            self.localPort = localPort
        }
    }

    public var key: Key
    public var remotePort: UInt16
    public var receivedBytes: UInt64

    public init(descriptor: Int32, localPort: UInt16, remotePort: UInt16, receivedBytes: UInt64) {
        self.key = Key(descriptor: descriptor, localPort: localPort)
        self.remotePort = remotePort
        self.receivedBytes = receivedBytes
    }
}

/// What the loading HUD knows about the current transfer.
public struct TransferReading: Equatable, Sendable {
    /// Bytes received since the current stage (open, seek, reconnect) began.
    public var stageBytes: UInt64
    /// `nil` until enough time has passed since the first byte; a measured 0
    /// means a transfer that had started has stopped.
    public var bytesPerSecond: Double?
    /// Data is arriving on a connection that may belong to a preview capture;
    /// it is neither counted yet nor a reason to claim "connecting".
    public var isUndecided: Bool

    public init(stageBytes: UInt64 = 0, bytesPerSecond: Double? = nil, isUndecided: Bool = false) {
        self.stageBytes = stageBytes
        self.bytesPerSecond = bytesPerSecond
        self.isUndecided = isUndecided
    }
}

/// Turns per-connection byte counters into a download speed.
///
/// mpv has no speed before `file-loaded` (`cache-speed` needs a demuxer) and
/// keeps the old value while a seek waits for the server, so the counters come
/// from the kernel instead. Nothing here makes a request of its own.
public struct PlaybackTransferEstimator: Sendable {
    /// Averaging window. Long enough to smooth bursty servers.
    public static let window: TimeInterval = 3
    /// A shorter span would turn one burst into a wildly wrong number.
    public static let minimumSpan: TimeInterval = 0.9

    private var ignored: Set<TransferSocket.Key> = []
    private var counted: [TransferSocket.Key: UInt64] = [:]
    /// First seen while a preview capture ran. A capture closes its
    /// connections when it ends, so one that still receives afterwards is
    /// playback and is then counted from its first byte.
    private var undecided: [TransferSocket.Key: UInt64] = [:]
    private var remotePort: UInt16?
    private var total: UInt64 = 0
    /// False while no connection of this file could be identified.
    public private(set) var hasTrackedConnection = false
    private var stageStart: UInt64 = 0
    private var history: [(time: TimeInterval, total: UInt64)] = []

    public init() {}

    /// Starts a new file. `existing` connections belong to something else.
    /// `remotePort` limits the count to one server port (the SMB loopback).
    public mutating func begin(existing: [TransferSocket], remotePort: UInt16?, at now: TimeInterval) {
        ignored = Set(existing.map(\.key))
        counted = [:]
        undecided = [:]
        self.remotePort = remotePort
        total = 0
        hasTrackedConnection = false
        beginStage(at: now)
    }

    /// The transfer so far is about to be replaced (seek): its speed says
    /// nothing about the new one.
    public mutating func beginStage(at now: TimeInterval) {
        stageStart = total
        history = [(now, total)]
    }

    /// `ambiguous`: another engine (preview thumbnails) was downloading since
    /// the last sample, so a new connection cannot be attributed until the
    /// previews are over. Connections already counted keep counting.
    public mutating func add(_ sockets: [TransferSocket], ambiguous: Bool, at now: TimeInterval) {
        var settled = false
        for socket in sockets {
            if let remotePort, socket.remotePort != remotePort { continue }
            if ignored.contains(socket.key) { continue }
            if let previous = counted[socket.key] {
                total += socket.receivedBytes >= previous ? socket.receivedBytes - previous : 0
            } else if ambiguous || undecided[socket.key].map({ socket.receivedBytes <= $0 }) == true {
                undecided[socket.key] = socket.receivedBytes
                continue
            } else {
                total += socket.receivedBytes
            }
            if undecided.removeValue(forKey: socket.key) != nil { settled = true }
            counted[socket.key] = socket.receivedBytes
            hasTrackedConnection = true
        }
        // Forget closed connections so a reused descriptor/port pair is new.
        let live = Set(sockets.map(\.key))
        counted = counted.filter { live.contains($0.key) }
        undecided = undecided.filter { live.contains($0.key) }
        ignored.formIntersection(live)

        if total == stageStart || settled {
            // Still waiting for the first byte: the wait is not transfer time.
            // A settled connection's backlog did not arrive just now either.
            history = [(now, total)]
            return
        }
        history.append((now, total))
        while history.count > 2, now - history[1].time >= Self.window {
            history.removeFirst()
        }
    }

    public var reading: TransferReading {
        var speed: Double?
        if let first = history.first, let last = history.last, last.time - first.time >= Self.minimumSpan {
            speed = Double(last.total - first.total) / (last.time - first.time)
        }
        return TransferReading(
            stageBytes: total - stageStart,
            bytesPerSecond: speed,
            isUndecided: undecided.values.contains { $0 > 0 }
        )
    }
}

/// Remaining wait while mpv refills its cache, extrapolated from the progress
/// of `cache-buffering-state` in this very pause. Opening and seeking have no
/// known amount left, so they get no estimate.
public struct BufferingWaitEstimator: Sendable {
    static let minimumTime: TimeInterval = 2
    static let minimumProgress = 10
    static let longestWait: TimeInterval = 600

    private var first: (time: TimeInterval, percent: Int)?
    private var last: (time: TimeInterval, percent: Int)?

    public init() {}

    public mutating func reset() {
        first = nil
        last = nil
    }

    public mutating func add(percent: Int, at now: TimeInterval) {
        if let last, percent < last.percent { first = nil }
        if first == nil { first = (now, percent) }
        last = (now, percent)
    }

    /// Whole seconds left, or `nil` when the progress does not support one.
    public var secondsLeft: Int? {
        guard let first, let last, last.percent < 100 else { return nil }
        let elapsed = last.time - first.time
        let gained = last.percent - first.percent
        guard elapsed >= Self.minimumTime, gained >= Self.minimumProgress else { return nil }
        let left = Double(100 - last.percent) * elapsed / Double(gained)
        guard left <= Self.longestWait else { return nil }
        return max(1, Int(left.rounded(.up)))
    }
}

/// What the player is waiting for.
public enum PlaybackLoadingStage: Equatable, Sendable {
    case opening
    case seeking
    case buffering
    case reconnecting
    case stalled
}

/// Texts of the loading HUD.
public enum PlaybackLoadingText {
    public static func title(_ stage: PlaybackLoadingStage, percent: Int = 0) -> String {
        switch stage {
        case .opening: return "正在打开…"
        case .seeking: return "正在跳转…"
        case .reconnecting: return "正在重新连接…"
        case .stalled: return "连接中断"
        case .buffering:
            let percent = min(max(percent, 0), 100)
            return percent > 0 ? "缓冲中 \(percent)%" : "缓冲中…"
        }
    }

    /// Speed line. `cachedBytes` is mpv's forward cache, `secondsLeft` comes
    /// from `BufferingWaitEstimator`; both are only used while buffering.
    public static func detail(
        _ stage: PlaybackLoadingStage,
        reading: TransferReading,
        cachedBytes: Int64 = 0,
        secondsLeft: Int? = nil
    ) -> String {
        var pieces: [String] = []
        if let speed = reading.bytesPerSecond {
            pieces.append(self.speed(speed))
        } else if stage == .stalled {
            pieces.append(self.speed(0))
        } else if stage == .buffering || reading.stageBytes > 0 || reading.isUndecided {
            pieces.append("测速中…")
        } else {
            return stage == .seeking ? "正在等待服务器响应…" : "正在连接服务器…"
        }
        if stage == .buffering {
            if cachedBytes > 0 { pieces.append("已缓存 \(size(Double(cachedBytes)))") }
            if let secondsLeft, (reading.bytesPerSecond ?? 0) > 0 { pieces.append("约需 \(wait(secondsLeft))") }
        } else if stage != .stalled, reading.stageBytes > 0 {
            pieces.append("已加载 \(size(Double(reading.stageBytes)))")
        }
        return pieces.joined(separator: " · ")
    }

    public static func speed(_ bytesPerSecond: Double) -> String { size(bytesPerSecond) + "/s" }

    /// KB or larger (1024-based, like the rest of the player), never "Zero".
    public static func size(_ bytes: Double) -> String {
        let bytes = max(0, bytes)
        let units = ["KB", "MB", "GB"]
        var value = bytes / 1024
        var unit = 0
        // 999.5 rounds to a four-digit "1000 KB"; move on to the next unit.
        while value >= 999.5, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if value > 0, value < 0.05 { return "< 0.1 \(units[unit])" }
        let digits = value == 0 || value >= 99.95 || (unit == 0 && value >= 9.95) ? 0 : 1
        return String(format: "%.\(digits)f %@", locale: Locale(identifier: "en_US_POSIX"), value, units[unit])
    }

    private static func wait(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) 秒" : "\((seconds + 59) / 60) 分钟"
    }
}

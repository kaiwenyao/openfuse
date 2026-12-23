import Foundation

/// Who is asking the public metadata sites, carried through the call chain as
/// a task-local so the resolver's signatures stay unchanged.
///
/// It also counts failed requests per resolve. The resolver used to keep one
/// `requestFailed` flag for the whole service; with the background pass and an
/// opened folder running at the same time, one could reset or trip the flag of
/// the other and an outage would be stored as "no such work".
public final class MetadataRequestContext: @unchecked Sendable {
    @TaskLocal public static var current: MetadataRequestContext?

    /// Background requests are spaced out per host and wait while a video plays.
    public let isBackground: Bool
    private let waitWhilePaused: (@Sendable () async -> Void)?
    private let lock = NSLock()
    private var failureCount = 0

    public init(isBackground: Bool = false, waitWhilePaused: (@Sendable () async -> Void)? = nil) {
        self.isBackground = isBackground
        self.waitWhilePaused = waitWhilePaused
    }

    /// A fresh failure count for one work, with the caller's priority.
    static func child() -> MetadataRequestContext {
        MetadataRequestContext(
            isBackground: current?.isBackground ?? false,
            waitWhilePaused: current?.waitWhilePaused
        )
    }

    public var failures: Int {
        lock.lock(); defer { lock.unlock() }
        return failureCount
    }

    func recordFailure() {
        lock.lock(); failureCount += 1; lock.unlock()
    }

    func pauseIfNeeded() async {
        await waitWhilePaused?()
    }
}

/// Admission to the metadata sites for one client, following `MetadataHostGate`
/// and reporting failures to the current request context.
actor MetadataGatekeeper {
    private var gate = MetadataHostGate()

    /// Waits for a slot. False when the host is backing off or the task ended.
    func admit(_ host: String) async -> Bool {
        let context = MetadataRequestContext.current
        await context?.pauseIfNeeded()
        while !Task.isCancelled {
            switch gate.admit(host: host, isBackground: context?.isBackground == true, now: Date()) {
            case .go: return true
            case .refuse: return false
            case .wait(let seconds): try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
        return false
    }

    /// Notes the answer; true when it is one the caller may use.
    func accept(_ response: URLResponse, host: String) -> Bool {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        guard status == 429 || status >= 500 else {
            gate.succeeded(host: host)
            return true
        }
        let retryAfter = MetadataHostGate.retryAfter(http?.value(forHTTPHeaderField: "Retry-After"))
        gate.failed(host: host, throttled: status == 429 || retryAfter != nil, retryAfter: retryAfter, now: Date())
        return false
    }

    /// The request got no answer. One the app cancelled says nothing about the host.
    func noAnswer(from host: String) {
        guard !Task.isCancelled else { return }
        gate.failed(host: host, throttled: false, retryAfter: nil, now: Date())
    }

    func forgetOutages() { gate.forgetOutages() }
}

/// Per-host spacing and backoff for the public metadata sites. Pure state with
/// the clock passed in, so the rules are unit tested without a network.
struct MetadataHostGate {
    enum Decision: Equatable {
        case go
        case wait(TimeInterval)
        /// The host is backing off; fail now instead of waiting for a timeout.
        case refuse
    }

    private struct Host {
        var nextSlot = Date.distantPast
        var failures = 0
        var blockedUntil = Date.distantPast
        /// The server asked for the pause itself (429 / Retry-After).
        var serverRequested = false
    }

    /// TVmaze allows 20 requests per 10 seconds and Wikipedia asks for serial
    /// access; 0.5 s keeps a long background pass below both.
    static let backgroundSpacing: TimeInterval = 0.5
    static let longestWait: TimeInterval = 15
    static let longestBackoff: TimeInterval = 10 * 60

    private var hosts: [String: Host] = [:]

    mutating func admit(host: String, isBackground: Bool, now: Date) -> Decision {
        var state = hosts[host] ?? Host()
        let blocked = state.blockedUntil.timeIntervalSince(now)
        // A page the user opens is asked for even during an outage, which may be
        // over by now; only a pause the server itself requested stops it.
        if blocked > 0, isBackground || state.serverRequested {
            return isBackground && blocked <= Self.longestWait ? .wait(blocked) : .refuse
        }
        if isBackground {
            let delay = state.nextSlot.timeIntervalSince(now)
            if delay > 0 { return .wait(delay) }
        }
        state.nextSlot = now.addingTimeInterval(Self.backgroundSpacing)
        hosts[host] = state
        return .go
    }

    mutating func succeeded(host: String) {
        hosts[host]?.failures = 0
        hosts[host]?.serverRequested = false
    }

    /// A single failure is not a reason to back off: a momentary drop is
    /// usually followed by a working request. From the second one in a row the
    /// pause doubles from 30 s up to ten minutes.
    mutating func failed(host: String, throttled: Bool, retryAfter: TimeInterval?, now: Date) {
        var state = hosts[host] ?? Host()
        state.failures += 1
        if throttled {
            let pause = min(Self.longestBackoff, max(1, retryAfter ?? 10 * pow(2, Double(min(state.failures, 7) - 1))))
            state.blockedUntil = now.addingTimeInterval(pause)
            state.serverRequested = true
        } else if state.failures >= 2 {
            let pause = min(Self.longestBackoff, 30 * pow(2, Double(min(state.failures, 8) - 2)))
            state.blockedUntil = now.addingTimeInterval(pause)
            state.serverRequested = false
        }
        hosts[host] = state
    }

    /// The user asked to try again: forget outages, but keep a pause the server
    /// itself requested.
    mutating func forgetOutages() {
        for (host, state) in hosts where !state.serverRequested {
            hosts[host] = Host(nextSlot: state.nextSlot)
        }
    }

    /// `Retry-After` in seconds; the HTTP-date form is rare enough to fall back
    /// to the default pause.
    static func retryAfter(_ value: String?) -> TimeInterval? {
        value.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}

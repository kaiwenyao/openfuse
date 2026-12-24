import Darwin
import XCTest
@testable import OpenFuseCore

final class LoadingSpeedTests: XCTestCase {
    private func socket(_ received: UInt64, descriptor: Int32 = 5, localPort: UInt16 = 50_000, remotePort: UInt16 = 443) -> TransferSocket {
        TransferSocket(descriptor: descriptor, localPort: localPort, remotePort: remotePort, receivedBytes: received)
    }

    // MARK: Estimator

    func testNoSpeedWhileConnecting() {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: nil, at: 0)
        for step in 1...20 { estimator.add([socket(0)], ambiguous: false, at: Double(step) / 2) }
        XCTAssertEqual(estimator.reading, TransferReading(stageBytes: 0, bytesPerSecond: nil))
    }

    func testSteadyTransferMatchesTheRateAndExcludesTheWait() throws {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: nil, at: 0)
        for step in 1...10 { estimator.add([socket(0)], ambiguous: false, at: Double(step) / 2) }
        estimator.add([socket(150_000)], ambiguous: false, at: 5.5)
        XCTAssertNil(estimator.reading.bytesPerSecond, "one burst is not a speed yet")
        XCTAssertEqual(estimator.reading.stageBytes, 150_000)
        for step in 2...20 {
            estimator.add([socket(UInt64(step) * 150_000)], ambiguous: false, at: 5 + Double(step) / 2)
            XCTAssertEqual(try XCTUnwrap(estimator.reading.bytesPerSecond), 300_000, accuracy: 1)
        }
    }

    func testStoppedTransferDropsToZero() {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: nil, at: 0)
        for step in 1...4 { estimator.add([socket(UInt64(step) * 1000)], ambiguous: false, at: Double(step)) }
        for step in 5...9 { estimator.add([socket(4000)], ambiguous: false, at: Double(step)) }
        XCTAssertEqual(estimator.reading.bytesPerSecond, 0)
        XCTAssertEqual(estimator.reading.stageBytes, 4000)
    }

    func testSeekForgetsTheOldSpeed() {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: nil, at: 0)
        for step in 1...4 { estimator.add([socket(UInt64(step) * 1000)], ambiguous: false, at: Double(step)) }
        estimator.beginStage(at: 4)
        XCTAssertEqual(estimator.reading, TransferReading())
        // Same descriptor, new connection: its counter starts over.
        estimator.add([socket(0, localPort: 50_001)], ambiguous: false, at: 5)
        XCTAssertEqual(estimator.reading, TransferReading())
        estimator.add([socket(700, localPort: 50_001)], ambiguous: false, at: 6)
        XCTAssertEqual(estimator.reading, TransferReading(stageBytes: 700, bytesPerSecond: 700))
    }

    func testForeignConnectionsAreNotCounted() {
        var estimator = PlaybackTransferEstimator()
        let old = socket(9000, descriptor: 3, localPort: 40_000)
        estimator.begin(existing: [old], remotePort: nil, at: 0)
        var busy = old
        busy.receivedBytes = 90_000
        estimator.add([busy], ambiguous: false, at: 1)
        XCTAssertFalse(estimator.hasTrackedConnection)
        // A finished preview's connection receives nothing more.
        let preview = socket(500, descriptor: 6, localPort: 40_001)
        estimator.add([busy, preview], ambiguous: true, at: 2)
        estimator.add([busy, preview], ambiguous: false, at: 3)
        estimator.add([busy], ambiguous: false, at: 4)
        XCTAssertEqual(estimator.reading, TransferReading())
        XCTAssertFalse(estimator.hasTrackedConnection)
    }

    func testPlaybackConnectionOpenedDuringAPreviewIsCountedAfterIt() {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: nil, at: 0)
        // An earlier connection was tracked normally, then the user seeks.
        estimator.add([socket(1000)], ambiguous: false, at: 1)
        estimator.beginStage(at: 1)
        let preview = socket(9000, descriptor: 6, localPort: 40_001)
        func playback(_ bytes: UInt64) -> TransferSocket { socket(bytes, localPort: 50_001) }
        estimator.add([preview, playback(1000)], ambiguous: true, at: 2)
        XCTAssertEqual(estimator.reading, TransferReading(isUndecided: true))
        XCTAssertEqual(PlaybackLoadingText.detail(.seeking, reading: estimator.reading), "测速中…")
        estimator.add([playback(2000)], ambiguous: false, at: 3)
        XCTAssertEqual(estimator.reading.stageBytes, 2000)
        XCTAssertFalse(estimator.reading.isUndecided)
        // The whole count arrives at once, so the speed starts with the next.
        estimator.add([playback(3000)], ambiguous: false, at: 4)
        XCTAssertEqual(estimator.reading, TransferReading(stageBytes: 3000, bytesPerSecond: 1000))
    }

    func testLoopbackPortFilter() {
        var estimator = PlaybackTransferEstimator()
        estimator.begin(existing: [], remotePort: 8000, at: 0)
        let upstream = socket(1000, descriptor: 7, remotePort: 445)
        let loopback = socket(1000, descriptor: 8, remotePort: 8000)
        estimator.add([upstream, loopback], ambiguous: false, at: 1)
        XCTAssertEqual(estimator.reading.stageBytes, 1000)
    }

    // MARK: Remaining wait

    func testWaitComesFromProgress() {
        var wait = BufferingWaitEstimator()
        wait.add(percent: 0, at: 0)
        XCTAssertNil(wait.secondsLeft)
        wait.add(percent: 20, at: 1)
        XCTAssertNil(wait.secondsLeft, "too early")
        wait.add(percent: 40, at: 4)
        XCTAssertEqual(wait.secondsLeft, 6)
        wait.add(percent: 100, at: 10)
        XCTAssertNil(wait.secondsLeft)
    }

    func testNoWaitWithoutProgress() {
        var wait = BufferingWaitEstimator()
        for second in 0...30 { wait.add(percent: 5, at: Double(second)) }
        XCTAssertNil(wait.secondsLeft)
        // Progress going backwards starts a new measurement.
        wait.add(percent: 50, at: 31)
        wait.add(percent: 10, at: 32)
        XCTAssertNil(wait.secondsLeft)
    }

    // MARK: Texts

    func testUnits() {
        XCTAssertEqual(PlaybackLoadingText.speed(0), "0 KB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(-5), "0 KB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(10), "< 0.1 KB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(1536), "1.5 KB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(300_000), "293 KB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(1023 * 1024), "1.0 MB/s")
        XCTAssertEqual(PlaybackLoadingText.speed(3 * 1024 * 1024), "3.0 MB/s")
        XCTAssertEqual(PlaybackLoadingText.size(1.25 * 1024 * 1024 * 1024), "1.2 GB")
    }

    func testStageTexts() {
        let connecting = TransferReading()
        let measuring = TransferReading(stageBytes: 131_072)
        let running = TransferReading(stageBytes: 5 * 1_048_576, bytesPerSecond: 1_048_576)
        XCTAssertEqual(PlaybackLoadingText.detail(.opening, reading: connecting), "正在连接服务器…")
        XCTAssertEqual(PlaybackLoadingText.detail(.reconnecting, reading: connecting), "正在连接服务器…")
        XCTAssertEqual(PlaybackLoadingText.detail(.seeking, reading: connecting), "正在等待服务器响应…")
        XCTAssertEqual(PlaybackLoadingText.detail(.opening, reading: measuring), "测速中… · 已加载 128 KB")
        XCTAssertEqual(PlaybackLoadingText.detail(.opening, reading: running), "1.0 MB/s · 已加载 5.0 MB")
        XCTAssertEqual(
            PlaybackLoadingText.detail(.buffering, reading: running, cachedBytes: 2_097_152, secondsLeft: 7),
            "1.0 MB/s · 已缓存 2.0 MB · 约需 7 秒"
        )
        XCTAssertEqual(
            PlaybackLoadingText.detail(.buffering, reading: TransferReading(stageBytes: 9, bytesPerSecond: 0), secondsLeft: 61),
            "0 KB/s",
            "no estimate while nothing arrives"
        )
        XCTAssertEqual(PlaybackLoadingText.detail(.stalled, reading: connecting), "0 KB/s")
        XCTAssertEqual(PlaybackLoadingText.title(.buffering, percent: 42), "缓冲中 42%")
        XCTAssertEqual(PlaybackLoadingText.title(.buffering), "缓冲中…")
    }

    // MARK: Kernel counters

    /// Real loopback connection: only the keep-alive client side is reported,
    /// with the exact number of bytes it was sent.
    func testKernelCountersSeeKeepAliveConnections() throws {
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        let client = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(listener); close(client) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                XCTAssertEqual(Darwin.bind(listener, $0, length), 0)
                XCTAssertEqual(listen(listener, 1), 0)
                XCTAssertEqual(getsockname(listener, $0, &length), 0)
                try XCTSkipIf(connect(client, $0, length) != 0, "loopback unavailable")
            }
        }
        let server = accept(listener, nil, nil)
        defer { close(server) }
        let port = UInt16(bigEndian: address.sin_port)
        func seen() -> [TransferSocket] {
            PlaybackTransferMonitor.openConnections().filter { $0.remotePort == port }
        }
        XCTAssertTrue(seen().isEmpty, "without keep-alive it is not mpv's client")
        var yes: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_KEEPALIVE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let payload = [UInt8](repeating: 1, count: 12_345)
        XCTAssertEqual(send(server, payload, payload.count, 0), payload.count)
        let deadline = Date().addingTimeInterval(2)
        while seen().first?.receivedBytes != 12_345, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(seen().map(\.key.descriptor), [client])
        XCTAssertEqual(seen().first?.receivedBytes, 12_345)
    }
}

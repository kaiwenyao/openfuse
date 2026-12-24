import Foundation

/// Acceptance: walks through a background download without synthetic input.
///
///     --prefetch-log <file>            progress line and longest main-thread stall, once a second
///     --prefetch-stop-after <s>        the same call as the stop button
///     --prefetch-remove-after <s>      the same call as 「移除来源」, for every WebDAV source
@MainActor
enum MetadataPrefetchAcceptance {
    private static var timer: Timer?

    static func start(model: AppModel, arguments: [String]) {
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        guard let log = value("--prefetch-log").map(URL.init(fileURLWithPath:)) else { return }
        let start = Date()
        var lines: [String] = []
        func write(_ text: String) {
            lines.append(String(format: "%.1f ", Date().timeIntervalSince(start)) + text)
            try? Data(lines.joined(separator: "\n").utf8).write(to: log)
        }
        func after(_ flag: String, _ action: @escaping @MainActor () -> Void) {
            guard let delay = value(flag).flatMap(Double.init) else { return }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                action()
                write(flag)
            }
        }
        after("--prefetch-stop-after") { model.metadataPrefetch.cancel() }
        after("--prefetch-remove-after") { model.sources.forEach(model.removeSource) }

        // Due every 20 ms; anything later was waiting for the main thread.
        var last = Date(), written = Date(), stall = 0.0
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                stall = max(stall, now.timeIntervalSince(last) - 0.02)
                last = now
                guard now.timeIntervalSince(written) >= 1 else { return }
                write(String(format: "stall=%.0fms works=%d ", stall * 1000, model.libraryWorkCount)
                    + (model.metadataPrefetch.status?.text ?? "-"))
                (written, stall, last) = (now, 0, Date())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

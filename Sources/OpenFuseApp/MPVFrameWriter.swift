import Foundation
import OpenFuseCore

/// Writes one decoded frame of a video with a private libmpv engine
/// (`vo=image`, `frames=1`). The scrubber hover preview and the episode
/// thumbnails share it, so the playback engine is never touched.
enum MPVFrameWriter {
    /// Seeks `engine` to `start`, loads `url` and returns the first image
    /// written to `outputDirectory` once its size has stopped growing.
    /// Returns nil on timeout or when `shouldAbort` turns true (polled while
    /// waiting, with the engine so a load error or an unseekable stream can
    /// end the wait early). The caller owns the engine and the directory, so
    /// two writers never share them.
    static func writeFrame(
        engine: MPVEngine,
        url: URL,
        start: String,
        outputDirectory: URL,
        extensions: Set<String>,
        timeout: TimeInterval,
        shouldAbort: (MPVEngine) -> Bool = { _ in false }
    ) -> Data? {
        // The loading HUD must not count this download as playback.
        PreviewTransfers.shared.track {
            captureFrame(
                engine: engine, url: url, start: start, outputDirectory: outputDirectory,
                extensions: extensions, timeout: timeout, shouldAbort: shouldAbort
            )
        }
    }

    private static func captureFrame(
        engine: MPVEngine,
        url: URL,
        start: String,
        outputDirectory: URL,
        extensions: Set<String>,
        timeout: TimeInterval,
        shouldAbort: (MPVEngine) -> Bool
    ) -> Data? {
        let fm = FileManager.default
        try? fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        removeImages(in: outputDirectory, extensions: extensions)

        engine.setProperty("start", start)
        engine.load(url: url)
        engine.play()

        // Local seeks finish in a few hundred ms; a remote seek has to fetch a
        // new range first, so the caller allows more time.
        let deadline = Date().addingTimeInterval(timeout)
        var lastSize = -1

        while Date() < deadline {
            if shouldAbort(engine) { return nil }
            if let file = imageFiles(in: outputDirectory, extensions: extensions).first {
                let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                if size > 0, size == lastSize {
                    return try? Data(contentsOf: file)
                }
                lastSize = size
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    static func imageFiles(in directory: URL, extensions: Set<String>) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
    }

    static func removeImages(in directory: URL, extensions: Set<String>) {
        for file in imageFiles(in: directory, extensions: extensions) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

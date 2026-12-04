import AppKit
import SwiftUI

/// Replaces `AsyncImage` for every remote or local picture in the macOS app.
///
/// The loader is shared through `AppModel.imageLoader`; a memory hit shows up
/// in the same frame, anything slower gets a small spinner only after 0.4 s,
/// and a failure keeps the placeholder instead of an empty rectangle.
///
/// `candidates` is tried in order, so a card can ask for its episode still and
/// fall back to the work poster before giving up.
struct RemoteImage<Placeholder: View>: View {
    @EnvironmentObject private var model: AppModel
    let candidates: [URL]
    var maxPixelSize: Int = 512
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: NSImage?
    @State private var failed = false
    @State private var showSpinner = false

    init(url: URL?, maxPixelSize: Int = 512, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.init(candidates: url.map { [$0] } ?? [], maxPixelSize: maxPixelSize, placeholder: placeholder)
    }

    init(candidates: [URL], maxPixelSize: Int = 512, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.candidates = candidates
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholder()
                if showSpinner && !failed {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .task(id: candidates) { await load() }
    }

    private func load() async {
        guard !candidates.isEmpty else {
            image = nil
            failed = true
            return
        }
        for candidate in candidates {
            if let cached = model.imageLoader.cachedImage(for: candidate, maxPixelSize: maxPixelSize) {
                image = cached
                failed = false
                showSpinner = false
                return
            }
        }
        image = nil
        failed = false
        let spinner = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { showSpinner = true }
        }
        defer { spinner.cancel() }
        for candidate in candidates {
            do {
                let loaded = try await model.imageLoader.image(for: candidate, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                image = loaded
                return
            } catch is CancellationError {
                // The view went away or switched pictures; the shared download
                // still finishes and lands in the disk cache.
                return
            } catch {
                continue
            }
        }
        failed = true
    }
}

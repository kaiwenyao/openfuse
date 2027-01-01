import SwiftUI
import OpenFuseData
import UIKit

enum MobileTheme {
    static let background = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x16/255, green: 0x16/255, blue: 0x18/255, alpha: 1) : .white })
    static let backgroundAlt = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x1c/255, green: 0x1c/255, blue: 0x1f/255, alpha: 1) : UIColor(red: 0xf5/255, green: 0xf5/255, blue: 0xf7/255, alpha: 1) })
    static let panel = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x22/255, green: 0x22/255, blue: 0x25/255, alpha: 1) : UIColor(red: 0xf5/255, green: 0xf5/255, blue: 0xf7/255, alpha: 1) })
    static let elevated = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x2c/255, green: 0x2c/255, blue: 0x30/255, alpha: 1) : UIColor(red: 0xeb/255, green: 0xeb/255, blue: 0xef/255, alpha: 1) })
    static let accent = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x5c/255, green: 0xc7/255, blue: 0xfa/255, alpha: 1) : UIColor(red: 0x0a/255, green: 0x5f/255, blue: 0xb8/255, alpha: 1) })
    static let accentFill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x0a/255, green: 0x6c/255, blue: 0xd6/255, alpha: 1) : UIColor(red: 0x0a/255, green: 0x5f/255, blue: 0xb8/255, alpha: 1) })
    static let danger = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0x8a/255, blue: 0x80/255, alpha: 1) : UIColor(red: 0xb3/255, green: 0x26/255, blue: 0x1e/255, alpha: 1) })
    static let text = Color.primary
    static let secondary = Color.secondary
}

private enum ImageMemoryCache {
    static let shared = NSCache<NSURL, UIImage>()
}

/// Poster/remote image with disk memory cache, request headers and a stable frame.
struct MobileRemoteImage: View {
    let url: URL?
    var headers: [String: String] = [:]
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MobileTheme.elevated)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                } else {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: url?.absoluteString) { await load() }
    }

    private func load() async {
        guard let url else { failed = true; return }
        let cacheKey = url as NSURL
        if let cached = ImageMemoryCache.shared.object(forKey: cacheKey) {
            image = cached
            return
        }
        if url.isFileURL, let local = UIImage(contentsOfFile: url.path) {
            ImageMemoryCache.shared.setObject(local, forKey: cacheKey)
            image = local
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return }
            guard let decoded = UIImage(data: data) else { return }
            ImageMemoryCache.shared.setObject(decoded, forKey: cacheKey)
            image = decoded
        } catch { failed = true }
    }
}

struct MobilePosterView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let work: LibraryWork

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                ZStack {
                    MobileRemoteImage(url: model.posterURL(for: work))
                    if model.posterURL(for: work) == nil {
                        Text(work.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(8)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct MobileExpandableOverview: View {
    let text: String
    var lineLimit: Int = 4
    var note: String? = nil
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
            if let note, !note.isEmpty {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
            if text.count > 80 {
                Button(expanded ? "收起简介" : "展开简介") {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(MobileTheme.accent)
                .buttonStyle(.plain)
            }
        }
    }
}

struct MobileStillImage: View {
    let url: URL?
    var fallbackURL: URL? = nil
    var progress: Double? = nil

    @State private var failedPrimary = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            MobileRemoteImage(url: failedPrimary ? (fallbackURL ?? url) : (url ?? fallbackURL))
                .aspectRatio(16 / 9, contentMode: .fill)
            if let progress, progress > 0, progress < 1 {
                GeometryReader { geo in
                    Rectangle().fill(MobileTheme.accent).frame(width: geo.size.width * progress, height: 4)
                }
                .frame(maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: url?.absoluteString) { _, _ in failedPrimary = false }
        .task(id: url?.absoluteString) {
            // If the primary URL is a missing Jellyfin Thumb, MobileRemoteImage
            // shows a placeholder; episode rows also provide work poster below.
            failedPrimary = false
        }
    }
}

func mobileTimecode(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "00:00" }
    let total = Int(seconds.rounded())
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

func mobileResumeText(_ seconds: TimeInterval) -> String {
    let minutes = max(1, Int(seconds / 60))
    return minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分后继续" : "\(minutes) 分钟后继续"
}


/// Remote image that falls back to `fallbackURL` on HTTP or decode failure.
struct MobileFallbackRemoteImage: View {
    let url: URL?
    let fallbackURL: URL?
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MobileTheme.elevated)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.rectangle").font(.title3).foregroundStyle(.secondary)
                }
            }
            .clipped()
        .task(id: (url?.absoluteString ?? "") + "|" + (fallbackURL?.absoluteString ?? "")) {
            if let image = await fetch(url) { self.image = image }
            else if let image = await fetch(fallbackURL) { self.image = image }
        }
    }

    private func fetch(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        let key = url as NSURL
        if let cached = ImageMemoryCache.shared.object(forKey: key) { return cached }
        if url.isFileURL { return UIImage(contentsOfFile: url.path) }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let decoded = UIImage(data: data) else { return nil }
        ImageMemoryCache.shared.setObject(decoded, forKey: key)
        return decoded
    }
}


/// Identical geometry for primary and secondary page actions (fixes oversized
/// pill label + minHeight-inside-label vs outside-button mismatches).
struct MobileActionButtonStyle: ButtonStyle {
    var prominent: Bool = true
    var height: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.white : MobileTheme.accent)
            .padding(.horizontal, 18)
            .frame(height: height)
            .background(
                configuration.isPressed ? (prominent ? MobileTheme.accentFill.opacity(0.8) : MobileTheme.accent.opacity(0.18))
                                        : (prominent ? MobileTheme.accentFill : MobileTheme.accent.opacity(0.10)),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct MobilePreparingPlaybackOverlay: View {
    let fileName: String
    var onCancel: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().controlSize(.large).tint(MobileTheme.accent)
                Text("正在准备播放…").font(.headline)
                Text(fileName)
                    .font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.center)
                if let onCancel {
                    Button("取消") { onCancel() }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(radius: 20)
        }
        .transition(.opacity)
    }
}

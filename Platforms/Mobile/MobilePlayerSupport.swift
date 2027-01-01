import AVKit
import OpenFuseData
import SwiftUI
import UIKit

/// App-wide orientation policy. Browsing respects the user's system rotation
/// lock; entering player fullscreen explicitly requests landscape geometry via
/// the public iOS 16+ API even when the system portrait lock is on.
final class OpenFuseMobileAppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .allButUpsideDown
    }
}

@MainActor
final class MobilePlayerOrientation: ObservableObject {
    @Published private(set) var isLandscapeFullscreen = false
    static let shared = MobilePlayerOrientation()
    weak var activeHost: MobilePlayerHostingController?

    private init() {}

    func attachHost(_ host: MobilePlayerHostingController) {
        activeHost = host
        isLandscapeFullscreen = false
    }

    func setLandscapeFullscreen(_ enabled: Bool) {
        isLandscapeFullscreen = enabled
        activeHost?.setLandscapeFullscreen(enabled)
    }

    func reset() {
        isLandscapeFullscreen = false
    }
}

/// Bare AVPlayerLayer host (no overlapping AVKit transport chrome).
struct MobilePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?
    let videoGravity: AVLayerVideoGravity
    let onLayerReady: (AVPlayerLayer) -> Void

    init(player: AVPlayer?, videoGravity: AVLayerVideoGravity = .resizeAspect, onLayerReady: @escaping (AVPlayerLayer) -> Void) {
        self.player = player
        self.videoGravity = videoGravity
        self.onLayerReady = onLayerReady
    }

    final class LayerHostView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    func makeUIView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        let layer = view.playerLayer
        DispatchQueue.main.async { onLayerReady(layer) }
        return view
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        if uiView.playerLayer.videoGravity != videoGravity { uiView.playerLayer.videoGravity = videoGravity }
    }
}

struct MobileAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = .white
        uiView.activeTintColor = .white
    }
}

enum MobilePlayerSupport {
    static func timecode(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func speedText(_ rate: Double) -> String {
        rate == 1 ? "1x" : "\(SubtitleOffsetText.valueText(rate))x"
    }

    static func byteRateText(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "下载速度 --" }
        if bytesPerSecond >= 1_048_576 { return String(format: "下载速度 %.1f MB/s", bytesPerSecond / 1_048_576) }
        return String(format: "下载速度 %.0f KB/s", bytesPerSecond / 1024)
    }

    static let playbackRates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    private static let offsetKeyPrefix = "openfuse.mobile.subtitleOffset."

    static func loadSubtitleOffset(resumeKey: String) -> Double {
        let key = offsetKeyPrefix + resumeKey
        guard UserDefaults.standard.object(forKey: key) != nil else { return 0 }
        return SubtitleOffsetText.normalized(UserDefaults.standard.double(forKey: key))
    }

    static func saveSubtitleOffset(_ value: Double, resumeKey: String) {
        let key = offsetKeyPrefix + resumeKey
        let normalized = SubtitleOffsetText.normalized(value)
        if normalized == 0 { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(normalized, forKey: key) }
    }
}

/// Shared compact icon-button look for player chrome.
struct PlayerIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var minimumSize: CGFloat = 40
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: minimumSize, minHeight: minimumSize)
            .foregroundStyle(.white)
            .background(configuration.isPressed ? Color.white.opacity(0.18) : Color.clear, in: Circle())
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
    }
}

/// Track option row with an explicit checkmark that is guaranteed to render.
struct MobileTrackOption: Identifiable, Hashable {
    var id: String
    var title: String
    var detail: String?
}

/// Shared episode picker for both players.
struct MobileEpisodeListSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let currentItem: MobilePlaybackItem
    let onSelect: (MergedLibraryVersion) -> Void

    private var episodes: [MergedLibraryEpisode] {
        model.adjacentEpisodeItems(for: currentItem)
    }

    var body: some View {
        NavigationStack {
            Group {
                if episodes.isEmpty {
                    ContentUnavailableView("暂无剧集列表", systemImage: "list.bullet")
                } else {
                    List(episodes) { episode in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(episode.episodeLabel ?? "第 \(episode.episodeNumber) 集")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                Text(episode.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Spacer()
                                if episode.seasonNumber == currentItem.seasonNumber,
                                   episode.episodeNumber == currentItem.episodeNumber {
                                    Image(systemName: "checkmark").foregroundStyle(MobileTheme.accent)
                                }
                            }
                            VStack(spacing: 4) {
                                ForEach(episode.versions) { version in
                                    Button {
                                        dismiss()
                                        onSelect(version)
                                    } label: {
                                        HStack {
                                            Text(version.label).font(.footnote).lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption2)
                                        }
                                        .padding(.horizontal, 12).padding(.vertical, 9)
                                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("剧集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Offset controls shared by AVPlayer sidecar subtitles and MPV sub-delay.
struct MobileSubtitleOffsetSection: View {
    @Binding var offset: Double
    let onChange: (Double) -> Void
    @State private var input = ""
    @State private var invalidInput = false
    private let steps: [Double] = [0.1, 0.5, 1]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("字幕偏移").font(.headline)
                Spacer()
                Text(SubtitleOffsetText.summary(offset)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            ForEach([-1.0, 1.0], id: \.self) { sign in
                HStack(spacing: 10) {
                    Text(sign < 0 ? "提前" : "延后").frame(width: 40, alignment: .leading)
                    ForEach(steps, id: \.self) { step in
                        Button { apply(offset + sign * step) } label: {
                            Text("\(sign < 0 ? "−" : "+")\(SubtitleOffsetText.valueText(step))s").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            HStack(spacing: 10) {
                TextField("输入秒数，如 1.5 或 -0.5", text: $input)
                    .keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder).onSubmit(applyInput)
                Button("应用", action: applyInput).buttonStyle(.borderedProminent)
            }
            if invalidInput {
                Text("无法识别该数值，请输入如 1.5、-0.5 或“提前 0.5”").font(.caption).foregroundStyle(.red)
            }
            HStack { Spacer(); Button("重置为 0") { apply(0) }.disabled(offset == 0) }
        }
        .padding()
        .onAppear { input = SubtitleOffsetText.valueText(offset) }
    }

    private func applyInput() {
        guard let value = SubtitleOffsetText.parse(input) else { invalidInput = true; return }
        apply(value)
    }

    private func apply(_ value: Double) {
        let normalized = SubtitleOffsetText.normalized(value)
        offset = normalized
        input = SubtitleOffsetText.valueText(normalized)
        invalidInput = false
        onChange(normalized)
    }
}

enum MobilePlayerPanelKind: String, Identifiable {
    case subtitles, audio, timing, speed
    var id: String { rawValue }
}

/// In-player overlay card: in landscape a compact right-hand flyout (like Infuse)
/// so most of the video stays visible and presentation never triggers a modal
/// orientation cycle; in portrait a compact bottom card.
struct MobileTrackOverlayCard: View {
    let title: String
    let options: [MobileTrackOption]
    let includeNone: Bool
    let noneTitle: String
    let selectedKey: String?
    let landscape: Bool
    var footerTitle: String? = nil
    var footerAction: (() -> Void)? = nil
    let onClose: () -> Void
    let onSelect: (String?) -> Void

    @State private var selection: String?

    init(
        title: String, options: [MobileTrackOption], includeNone: Bool, noneTitle: String,
        selectedKey: String?, landscape: Bool, footerTitle: String? = nil, footerAction: (() -> Void)? = nil,
        onClose: @escaping () -> Void, onSelect: @escaping (String?) -> Void
    ) {
        self.title = title
        self.options = options
        self.includeNone = includeNone
        self.noneTitle = noneTitle
        self.selectedKey = selectedKey
        self.landscape = landscape
        self.footerTitle = footerTitle
        self.footerAction = footerAction
        self.onClose = onClose
        self.onSelect = onSelect
        _selection = State(initialValue: selectedKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).foregroundStyle(.white)
                Spacer()
                Button("完成", action: onClose)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minWidth: 52, minHeight: 36)
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)

            HStack {
                Text("当前：\(currentTitle)").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 2) {
                    if includeNone { row(title: noneTitle, detail: nil, key: nil) }
                    ForEach(options) { option in row(title: option.title, detail: option.detail, key: option.id) }
                    if let footerTitle, let footerAction {
                        Divider().background(Color.white.opacity(0.15)).padding(.vertical, 6)
                        Button(footerTitle) { onClose(); footerAction() }
                            .font(.subheadline.weight(.medium)).foregroundStyle(MobileTheme.accent)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 10)
            }
        }
        .background(Color(white: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 20, y: 8)
        .environment(\.colorScheme, .dark)
    }

    private var currentTitle: String {
        if let selection, let match = options.first(where: { $0.id == selection }) { return match.title }
        return includeNone ? noneTitle : (options.first?.title ?? "默认")
    }

    private func row(title: String, detail: String?, key: String?) -> some View {
        let isSelected = selection == key
        return Button {
            selection = key
            onSelect(key)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.white).multilineTextAlignment(.leading).lineLimit(3)
                    if let detail, !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.white.opacity(0.6)) }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(MobileTheme.accent)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(isSelected ? MobileTheme.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("track-option-\(key ?? "none")")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "\(title)，已选中" : title)
    }
}

struct MobileOverlayHost<Content: View>: View {
    let landscape: Bool
    let size: CGSize
    let onDismiss: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.001)
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            if landscape {
                HStack {
                    Spacer()
                    content
                        .frame(width: min(320, size.width * 0.38))
                        .frame(maxHeight: max(150, size.height - 132))
                }
                .padding(.trailing, 18)
                .padding(.top, 54).padding(.bottom, 74)
            } else {
                VStack {
                    Spacer()
                    content
                        .frame(maxHeight: size.height * 0.56)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
        }
        .zIndex(40)
    }
}


// MARK: - Dedicated full-screen player modal VC (never uses SwiftUI fullScreenCover)

final class MobilePlayerHostingController: UIHostingController<AnyView> {
    private var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown
    private var closeNotified = false
    var onClosed: (() -> Void)?

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { orientationMask }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    func setLandscapeFullscreen(_ enabled: Bool) {
        orientationMask = enabled ? .landscape : .allButUpsideDown
        setNeedsUpdateOfSupportedInterfaceOrientations()
        presentingViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let window = view.window, let root = window.rootViewController {
            var controller: UIViewController? = root
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
    }

    func requestClose() {
        guard !closeNotified else { return }
        closeNotified = true
        let callback = onClosed
        dismiss(animated: true, completion: { callback?() })
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !closeNotified, presentingViewController == nil || isBeingDismissed else { return }
        closeNotified = true
        onClosed?()
    }
}

private final class MobilePlayerModalPresenterView: UIView {
    let coordinator: MobilePlayerModalCoordinator
    init(coordinator: MobilePlayerModalCoordinator) {
        self.coordinator = coordinator
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator.scheduleSync()
    }
}

@MainActor
private final class MobilePlayerModalCoordinator: NSObject {
    var binding: Binding<MobilePlaybackItem?>
    let model: MobileLibraryModel
    weak var host: MobilePlayerHostingController?
    private var isTransitioning = false
    private var disposed = false

    init(binding: Binding<MobilePlaybackItem?>, model: MobileLibraryModel) {
        self.binding = binding
        self.model = model
    }

    func scheduleSync() {
        Task { @MainActor [weak self] in
            self?.sync()
        }
    }

    private func topPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.flatMap(\.windows).first
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            if presented is MobilePlayerHostingController { break }
            controller = presented
        }
        return controller
    }

    func sync() {
        guard !disposed else { return }
        guard let item = binding.wrappedValue else {
            if let current = host {
                host = nil
                current.requestClose()
            }
            return
        }
        guard host == nil, !isTransitioning else { return }
        guard let presenter = topPresenter(), !(presenter is MobilePlayerHostingController) else { return }

        let host = MobilePlayerHostingController(rootView: AnyView(EmptyView()))
        host.modalPresentationStyle = .fullScreen
        host.modalTransitionStyle = .crossDissolve
        host.isModalInPresentation = true
        let root = MobilePlayerView(item: item, onClose: { [weak host] in host?.requestClose() })
            .environmentObject(model)
            .environment(\.colorScheme, .dark)
        host.rootView = AnyView(root)
        host.onClosed = { [weak self, weak host] in
            Task { @MainActor in
                guard let self else { return }
                if self.host === host { self.host = nil }
                if self.binding.wrappedValue != nil { self.binding.wrappedValue = nil }
                if MobilePlayerOrientation.shared.activeHost === host {
                    MobilePlayerOrientation.shared.activeHost = nil
                }
                self.scheduleSync()
            }
        }
        self.host = host
        isTransitioning = true
        MobilePlayerOrientation.shared.attachHost(host)
        presenter.present(host, animated: true) { [weak self] in
            Task { @MainActor in self?.isTransitioning = false }
        }
    }

    func dispose() {
        disposed = true
        if let current = host {
            host = nil
            current.dismiss(animated: false)
        }
    }
}

private struct MobilePlayerModalBridge: UIViewRepresentable {
    @EnvironmentObject private var model: MobileLibraryModel
    @Binding var item: MobilePlaybackItem?

    func makeCoordinator() -> MobilePlayerModalCoordinator {
        MobilePlayerModalCoordinator(binding: $item, model: model)
    }

    func makeUIView(context: Context) -> MobilePlayerModalPresenterView {
        MobilePlayerModalPresenterView(coordinator: context.coordinator)
    }

    func updateUIView(_ uiView: MobilePlayerModalPresenterView, context: Context) {
        context.coordinator.binding = $item
        context.coordinator.scheduleSync()
    }

    static func dismantleUIView(_ uiView: MobilePlayerModalPresenterView, coordinator: MobilePlayerModalCoordinator) {
        coordinator.dispose()
    }
}

extension View {
    func mobilePlayerCover(_ item: Binding<MobilePlaybackItem?>) -> some View {
        background(MobilePlayerModalBridge(item: item))
    }
}



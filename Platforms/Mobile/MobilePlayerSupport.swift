import AVKit
import MediaPlayer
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

/// Hosts a UIKit long-press recognizer on the player controller's root view.
/// Unlike SwiftUI `LongPressGesture` (10pt movement cap and loses to chrome
/// backgrounds/buttons), this tolerates real thumb drift, works over the chrome
/// background, and cancels button touches on recognition so release never pauses.
private final class MobileLongPressAnchorView: UIView, UIGestureRecognizerDelegate {
    var isPlaying: Bool = true
    var onActiveChange: (Bool) -> Void = { _ in }
    private var activeRecognizer: UILongPressGestureRecognizer?
    private var boostActive = false

    private lazy var recognizer: UILongPressGestureRecognizer = {
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        lp.minimumPressDuration = 0.45
        lp.allowableMovement = 50
        lp.cancelsTouchesInView = true
        lp.delaysTouchesBegan = false
        lp.delegate = self
        return lp
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if activeRecognizer == nil, let targetView = owningViewController?.view ?? superview {
                targetView.addGestureRecognizer(recognizer)
                activeRecognizer = recognizer
            }
        } else if let lp = activeRecognizer {
            lp.view?.removeGestureRecognizer(lp)
            activeRecognizer = nil
            setBoost(false)
        }
    }

    private var owningViewController: UIViewController? {
        var responder: UIResponder? = next
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }

    @objc private func handleLongPress(_ lp: UILongPressGestureRecognizer) {
        switch lp.state {
        case .began: setBoost(true)
        case .ended, .cancelled, .failed: setBoost(false)
        default: break
        }
    }

    func detach() {
        if let lp = activeRecognizer {
            lp.view?.removeGestureRecognizer(lp)
            activeRecognizer = nil
        }
        setBoost(false)
    }

    private func setBoost(_ active: Bool) {
        guard active != boostActive else { return }
        boostActive = active
        onActiveChange(active)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isPlaying else { return false }
        var v: UIView? = touch.view
        while let current = v {
            if current is UIControl || current.accessibilityTraits.contains(.button) { return false }
            v = current.superview
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }
}

private struct MobileLongPressSpeedBridge: UIViewRepresentable {
    let isPlaying: Bool
    let onActiveChange: (Bool) -> Void

    func makeUIView(context: Context) -> MobileLongPressAnchorView {
        let view = MobileLongPressAnchorView(frame: .zero)
        view.isPlaying = isPlaying
        view.onActiveChange = onActiveChange
        return view
    }

    func updateUIView(_ uiView: MobileLongPressAnchorView, context: Context) {
        uiView.isPlaying = isPlaying
        uiView.onActiveChange = onActiveChange
    }

    static func dismantleUIView(_ uiView: MobileLongPressAnchorView, coordinator: ()) {
        uiView.detach()
    }
}

struct MobileLongPressSpeedHUD: View {
    let rate: Double
    let appliedRate: Double
    let topPadding: CGFloat

    var body: some View {
        VStack {
            HStack(spacing: 6) {
                Image(systemName: "forward.fill")
                Text("\(MobilePlayerSupport.speedText(rate)) 加速中")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .mobilePlayerGlass(in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("长按倍速")
            .accessibilityValue(String(format: "%.2f", appliedRate))
            .accessibilityIdentifier("player-long-press-speed")
            .padding(.top, topPadding)
            Spacer()
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Temporary 2x playback while held; UIKit recognizer keeps the boost active until finger release.
    func mobileLongPressSpeedGesture(isPlaying: Bool, onActiveChange: @escaping (Bool) -> Void) -> some View {
        overlay(
            MobileLongPressSpeedBridge(isPlaying: isPlaying, onActiveChange: onActiveChange)
                .allowsHitTesting(false)
                .frame(width: 0, height: 0)
        )
    }

    /// Native Liquid Glass on iOS 26+, ultra-thin material fallback on older systems.
    @ViewBuilder
    func mobilePlayerGlass<S: InsettableShape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.tint(Color.black.opacity(0.22)), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
    }
}

/// System output volume via a hidden MPVolumeView slider (works for AVPlayer and mpv).
@MainActor
final class MobileSystemVolumeController {
    static let shared = MobileSystemVolumeController()
    private let volumeView = MPVolumeView(frame: CGRect(x: 6, y: 6, width: 44, height: 44))

    private init() {
        volumeView.alpha = 0.01
        volumeView.isHidden = false
        volumeView.showsVolumeSlider = true
    }

    private var slider: UISlider? {
        attachIfNeeded()
        func find(_ view: UIView) -> UISlider? {
            for sub in view.subviews {
                if let s = sub as? UISlider { return s }
                if let found = find(sub) { return found }
            }
            return nil
        }
        return find(volumeView)
    }

    private func attachIfNeeded() {
        guard volumeView.superview == nil || volumeView.window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.flatMap(\.windows).first else { return }
        volumeView.removeFromSuperview()
        volumeView.frame = CGRect(x: 6, y: 6, width: 44, height: 44)
        window.addSubview(volumeView)
        volumeView.layoutIfNeeded()
    }

    var volume: Double {
        Double(slider?.value ?? AVAudioSession.sharedInstance().outputVolume)
    }

    func setVolume(_ value: Double) {
        let clamped = Float(min(max(value, 0), 1))
        slider?.setValue(clamped, animated: false)
    }
}

private struct MobileGestureHUD: Equatable {
    enum Kind { case brightness, volume }
    var kind: Kind
    var value: Double
}

/// Landscape-only left-half brightness / right-half volume vertical swipe layer.
/// Sits above the video and below the floating chrome so buttons and slider still win.
struct MobileLandscapeSwipeLayer: View {
    let size: CGSize
    let onTap: () -> Void
    let onActivity: () -> Void

    @State private var hud: MobileGestureHUD?
    @State private var dragStartValue: Double?
    @State private var hudHideTask: Task<Void, Never>?

    private var screen: UIScreen {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.flatMap(\.windows).first)?.windowScene?.screen ?? UIScreen.main
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                half(isLeft: true)
                half(isLeft: false)
            }
            .frame(width: size.width, height: size.height)

            if let hud {
                HStack(spacing: 12) {
                    Image(systemName: iconName(for: hud))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Color.white).frame(width: max(4, geo.size.width * hud.value))
                        }
                    }
                    .frame(width: 110, height: 6)
                    Text("\(Int((hud.value * 100).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .mobilePlayerGlass(in: Capsule())
                .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hud.kind == .brightness ? "屏幕亮度" : "音量")
                .accessibilityValue("\(Int((hud.value * 100).rounded()))%")
                .accessibilityIdentifier(hud.kind == .brightness ? "player-brightness-hud" : "player-volume-hud")
                .position(x: size.width * (hud.kind == .brightness ? 0.24 : 0.76), y: size.height * 0.36)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func half(isLeft: Bool) -> some View {
        Color.black.opacity(0.001)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in updateDrag(isLeft: isLeft, translationY: value.translation.height) }
                    .onEnded { _ in
                        dragStartValue = nil
                        scheduleHUDHide()
                        onActivity()
                    }
            )
            .onTapGesture(perform: onTap)
            .accessibilityHidden(true)
    }

    private func iconName(for hud: MobileGestureHUD) -> String {
        switch hud.kind {
        case .brightness: return hud.value < 0.35 ? "sun.min.fill" : "sun.max.fill"
        case .volume: return hud.value == 0 ? "speaker.slash.fill" : (hud.value < 0.45 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
        }
    }

    private func updateDrag(isLeft: Bool, translationY: CGFloat) {
        hudHideTask?.cancel()
        if dragStartValue == nil {
            dragStartValue = isLeft ? Double(screen.brightness) : MobileSystemVolumeController.shared.volume
        }
        let start = dragStartValue ?? 0.5
        let next = min(1, max(0, start - Double(translationY) / Double(size.height * 0.65)))
        if isLeft {
            screen.brightness = CGFloat(next)
        } else {
            MobileSystemVolumeController.shared.setVolume(next)
        }
        withAnimation(.smooth(duration: 0.15)) {
            hud = MobileGestureHUD(kind: isLeft ? .brightness : .volume, value: next)
        }
    }

    private func scheduleHUDHide() {
        hudHideTask?.cancel()
        hudHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { hud = nil }
        }
    }
}

/// Unified Infuse-style floating Liquid Glass control panel combining title/header
/// actions, timeline and transport/track controls in one lower-middle capsule.
struct MobileFloatingPlayerChrome: View {
    let itemTitle: String
    let subtitleLine: String
    let landscape: Bool
    let isPlaying: Bool
    let isLandscapeFullscreen: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var scrubPosition: Double?
    let playbackRate: Double
    let hasSelectedSubtitle: Bool
    let hasAudioOptions: Bool
    let hasEpisodes: Bool
    let hasPreviousEpisode: Bool
    let hasNextEpisode: Bool
    let canToggleJellyfinMode: Bool
    let isTranscoded: Bool
    var fillScreen: Bool? = nil
    var showPipButton: Bool = false
    var showAirPlay: Bool = false

    let onClose: () -> Void
    let onTogglePlay: () -> Void
    let onSeekBy: (TimeInterval) -> Void
    let onSeek: (TimeInterval) -> Void
    let onToggleFullscreen: () -> Void
    let onToggleFillScreen: () -> Void
    let onToggleJellyfinMode: () -> Void
    let onShowEpisodes: () -> Void
    let onOpenPanel: (MobilePlayerPanelKind) -> Void
    let onShowInfo: () -> Void
    let onPip: () -> Void
    let onSwitchAdjacent: (Int) -> Void
    let onInteraction: () -> Void

    var body: some View {
        VStack(spacing: landscape ? 6 : 8) {
            headerRow
            timelineRow
            if landscape {
                HStack(spacing: 2) {
                    transportButtons(compact: true)
                    Spacer(minLength: 4)
                    trackButtons(compact: true)
                }
            } else {
                HStack(spacing: 28) {
                    if hasEpisodes {
                        Button { onSwitchAdjacent(-1) } label: { Image(systemName: "backward.end.fill").font(.system(size: 16)) }
                            .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).disabled(!hasPreviousEpisode).accessibilityLabel("上一集")
                    }
                    transportButtons(compact: false)
                    if hasEpisodes {
                        Button { onSwitchAdjacent(1) } label: { Image(systemName: "forward.end.fill").font(.system(size: 16)) }
                            .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).disabled(!hasNextEpisode).accessibilityLabel("下一集")
                    }
                }
                trackButtons(compact: false)
            }
        }
        .padding(.horizontal, landscape ? 12 : 14)
        .padding(.vertical, landscape ? 8 : 10)
        .frame(maxWidth: landscape ? 740 : .infinity)
        .modifier(MobileChromeGlassModifier(cornerRadius: landscape ? 28 : 30))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        .environment(\.colorScheme, .dark)
        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottom)))
    }

    private var headerRow: some View {
        HStack(spacing: landscape ? 8 : 6) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("关闭播放器")
            .accessibilityIdentifier("player-close-button")

            VStack(alignment: .leading, spacing: 1) {
                Text(itemTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                if !subtitleLine.isEmpty {
                    Text(subtitleLine).font(.caption2).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
            }
            .frame(maxWidth: landscape ? 200 : .infinity, alignment: .leading)

            if landscape { Spacer(minLength: 4) }

            Button(action: onToggleFullscreen) {
                Image(systemName: isLandscapeFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(PlayerIconButtonStyle(minimumSize: 34))
            .accessibilityLabel(isLandscapeFullscreen ? "退出全屏" : "全屏播放")
            .accessibilityIdentifier("player-fullscreen-button")
            .accessibilityValue(isLandscapeFullscreen ? "landscape-fullscreen" : "normal")

            if showPipButton {
                Button(action: onPip) { Image(systemName: "pip.enter").font(.body) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34))
                    .accessibilityLabel("画中画")
            }
            if showAirPlay {
                MobileAirPlayButton().frame(width: 32, height: 34)
            }
            Button(action: onShowInfo) { Image(systemName: "info.circle").font(.body) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 34))
                .accessibilityLabel("播放信息")
        }
    }

    private var timelineRow: some View {
        HStack(spacing: 8) {
            Text(MobilePlayerSupport.timecode(scrubPosition ?? currentTime))
                .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.9))
                .frame(width: 40)
            Slider(
                value: Binding(get: { scrubPosition ?? (duration > 0 ? min(currentTime, duration) : 0) }, set: { scrubPosition = $0 }),
                in: 0...max(duration, 0.1),
                onEditingChanged: { editing in
                    if !editing, let target = scrubPosition { onSeek(target); scrubPosition = nil }
                    onInteraction()
                }
            )
            .tint(.white)
            .frame(minWidth: 50, maxWidth: .infinity)
            .accessibilityLabel("播放进度")
            .accessibilityValue(String(format: "%.1f", scrubPosition ?? currentTime))
            Text(MobilePlayerSupport.timecode(duration))
                .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                .frame(width: 40)
        }
    }

    private func transportButtons(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 22) {
            Button { onSeekBy(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: compact ? 16 : 20)) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: compact ? 34 : 40)).accessibilityLabel("快退 10 秒")
            Button(action: onTogglePlay) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 15 : 22, weight: .bold))
                    .frame(width: compact ? 36 : 48, height: compact ? 36 : 48)
                    .background(.white, in: Circle()).foregroundStyle(.black)
            }
            .accessibilityLabel(isPlaying ? "暂停" : "播放")
            Button { onSeekBy(10) } label: { Image(systemName: "goforward.10").font(.system(size: compact ? 16 : 20)) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: compact ? 34 : 40)).accessibilityLabel("快进 10 秒")
        }
    }

    private func trackButtons(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 0) {
            if hasEpisodes {
                Button(action: onShowEpisodes) { Image(systemName: "list.bullet").font(.body) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("选集")
                if !compact { Spacer(minLength: 0) }
            }
            Button { onOpenPanel(.subtitles) } label: {
                Image(systemName: hasSelectedSubtitle ? "captions.bubble.fill" : "captions.bubble").font(.body)
            }
            .buttonStyle(PlayerIconButtonStyle(minimumSize: 34))
            .accessibilityLabel("字幕")
            .accessibilityIdentifier("player-subtitle-button")
            if !compact { Spacer(minLength: 0) }
            if hasAudioOptions {
                Button { onOpenPanel(.audio) } label: { Image(systemName: "waveform").font(.body) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("音轨")
                if !compact { Spacer(minLength: 0) }
            }
            Button { onOpenPanel(.speed) } label: {
                Text(MobilePlayerSupport.speedText(playbackRate)).font(.subheadline.weight(.semibold))
            }
            .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("倍速")
            if !compact { Spacer(minLength: 0) }
            Button { onOpenPanel(.timing) } label: { Image(systemName: "timer").font(.body) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("字幕同步")
            if !compact { Spacer(minLength: 0) }
            Menu {
                if let fillScreen {
                    Button(fillScreen ? "适应画面（不裁切）" : "填满屏幕", action: onToggleFillScreen)
                }
                if canToggleJellyfinMode {
                    Button(isTranscoded ? "切换为原画直连" : "切换为服务器转码", action: onToggleJellyfinMode)
                }
                Button("播放信息", action: onShowInfo)
            } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)) }
                .frame(width: 34, height: 34)
                .foregroundStyle(.white)
                .accessibilityLabel("更多播放设置")
        }
        .frame(maxWidth: compact ? nil : .infinity)
    }
}

private struct MobileChromeGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 16) {
                content.glassEffect(.regular.tint(Color.black.opacity(0.22)), in: shape)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        }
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
        .mobilePlayerGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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

import AVFoundation
import Combine
import AVKit
import CoreMedia
import OpenFuseData
import SwiftUI

struct MobilePlayerView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let item: MobilePlaybackItem
    var onClose: (() -> Void)? = nil

    @State private var currentItem: MobilePlaybackItem?
    @ObservedObject private var orientation = MobilePlayerOrientation.shared

    private var playback: MobilePlaybackItem { currentItem ?? item }

    var body: some View {
        Group {
            if playback.requiresMPV {
                MobileMPVPlayerView(item: playback, onClose: onClose, onItemChange: { next in currentItem = next })
                    .environmentObject(model)
                    .id(playback.fingerprint.resumeKey)
            } else {
                AVPlayerMobileCore(item: playback, onClose: onClose, onSwitchItem: { next in currentItem = next })
                    .environmentObject(model)
                    .id(playback.fingerprint.resumeKey)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear { model.isPlayerPresented = true }
        .onDisappear {
            model.isPlayerPresented = false
            orientation.reset()
        }
    }
}

private struct AVPlayerMobileCore: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MobilePlaybackItem
    var onClose: (() -> Void)? = nil
    var onSwitchItem: ((MobilePlaybackItem) -> Void)?

    @State private var player: AVPlayer?
    @State private var playerLayer: AVPlayerLayer?
    @State private var resourceLoader: AuthenticatedAssetLoader?
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var failedObserver: NSObjectProtocol?
    @State private var pipController: AVPictureInPictureController?

    @State private var lastPosition: TimeInterval = 0
    @State private var currentTime: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var loadedSeconds: TimeInterval = 0
    @State private var observedBitrate: Double = 0
    @State private var isLoading = true
    @State private var isBuffering = false
    @State private var isInterrupted = false
    @State private var interruptedPosition: TimeInterval = 0
    @State private var didFinishNaturally = false
    @State private var videoRect: CGRect = .zero

    @State private var audioGroup: AVMediaSelectionGroup?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var audioOptions: [AVMediaSelectionOption] = []
    @State private var subtitleOptions: [AVMediaSelectionOption] = []
    @State private var audioLabels: [String] = []
    @State private var subtitleLabels: [String] = []
    @State private var audioTrackKeys: [String] = []
    @State private var subtitleTrackKeys: [String] = []

    @State private var selectedAudioKey = ""
    @State private var selectedSubtitleKey: String? = nil
    @State private var sidecarIndex: Int? = nil
    @State private var cues: [SubtitleCue] = []
    @State private var subtitleText = ""
    @State private var subtitleOffset: TimeInterval = 0

    @State private var chromeVisible = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?
    @State private var stopAfterTask: Task<Void, Never>?
    @State private var setupGeneration = 0
    @State private var didCleanUp = false
    @State private var lastReportedAt: TimeInterval = -100
    @State private var didPauseAtTarget = false
    @State private var playbackRate: Double = 1
    @State private var fillScreen = false
    @State private var scrubPosition: Double?

    @State private var showingEpisodes = false
    @State private var activePanel: MobilePlayerPanelKind?
    @State private var showingPlaybackInfo = false
    @State private var errorText: String?
    @State private var seekError: String?
    @ObservedObject private var orientation = MobilePlayerOrientation.shared

    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    private var sidecarTracks: [SubtitleTrack] { item.sidecarSubtitles }
    private var pipSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    private var isAutoplayAcceptance: Bool {
        ProcessInfo.processInfo.arguments.contains("--autoplay-sample")
            || ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] == "1"
    }

    private var selectedSubtitleLabel: String {
        guard let key = selectedSubtitleKey else { return "关闭字幕（无字幕）" }
        if let idx = sidecarTracks.firstIndex(where: { key == "sub-sidecar:\($0.id)" }) {
            return sidecarTracks[idx].displayName
        }
        if let idx = subtitleTrackKeys.firstIndex(of: key), subtitleLabels.indices.contains(idx) {
            return subtitleLabels[idx]
        }
        return "关闭字幕（无字幕）"
    }

    private var selectedAudioLabel: String {
        if let idx = audioTrackKeys.firstIndex(of: selectedAudioKey), audioLabels.indices.contains(idx) { return audioLabels[idx] }
        return item.serverAudioLabel ?? (audioLabels.first ?? "默认音轨")
    }

    private var adjacentEpisodes: [MergedLibraryEpisode] { model.adjacentEpisodeItems(for: item) }
    private var adjacentIndex: Int? {
        adjacentEpisodes.firstIndex { $0.seasonNumber == item.seasonNumber && $0.episodeNumber == item.episodeNumber }
    }
    private var hasPreviousEpisode: Bool { if let i = adjacentIndex { return i > 0 }; return false }
    private var hasNextEpisode: Bool { if let i = adjacentIndex { return i + 1 < adjacentEpisodes.count }; return false }
    private var isPlaying: Bool { player.map { $0.rate != 0 || $0.timeControlStatus == .playing } ?? false }
    private var canToggleJellyfinMode: Bool {
        (item.sourceKind == "jellyfin" || item.sourceKind == "emby") && item.workID != nil && item.episodeID != nil
    }
    private var bitrateText: String {
        let mbps = observedBitrate / 1_000_000
        return mbps >= 0.05 ? String(format: "%.1f Mbps · 已加载 %.0fs", mbps, loadedSeconds) : String(format: "已加载 %.0fs", loadedSeconds)
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if player != nil {
                    MobilePlayerLayerView(player: player, videoGravity: fillScreen ? .resizeAspectFill : .resizeAspect) { layer in
                        playerLayer = layer
                        if pipController == nil, pipSupported { pipController = AVPictureInPictureController(playerLayer: layer) }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { toggleChrome() }
                }

                if !subtitleText.isEmpty {
                    VStack(spacing: 0) {
                        Spacer()
                        Text(subtitleText)
                            .font(.system(size: landscape ? 18 : 20, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .accessibilityIdentifier("player-subtitle-text")
                            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 7))
                            .padding(.horizontal, landscape ? 60 : 20)
                            .padding(.bottom, subtitleBottomPadding(in: geo.size, landscape: landscape))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)
                }

                if (isLoading || isBuffering) && !isInterrupted {
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(isLoading ? "正在打开视频…" : "正在缓冲…").font(.caption).foregroundStyle(.white)
                        if observedBitrate > 0 {
                            Text(bitrateText).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    .padding(14)
                    .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
                }

                if chromeVisible {
                    VStack {
                        topBar(landscape: landscape)
                        Spacer()
                        bottomPanel(landscape: landscape)
                    }
                }

                if activePanel != nil {
                    MobileOverlayHost(landscape: landscape, size: geo.size, onDismiss: { closePanel() }) {
                        overlayPanelContent(landscape: landscape)
                    }
                }

                if isInterrupted {
                    interruptedBanner
                } else if let errorText {
                    VStack {
                        Text(errorText).font(.footnote).foregroundStyle(.orange).padding(10)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                        Spacer()
                    }
                    .padding(.top, 80)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                subtitleOffset = MobilePlayerSupport.loadSubtitleOffset(resumeKey: item.fingerprint.resumeKey)
                setupPlayer()
                scheduleAutoHide()
                if let raw = ProcessInfo.processInfo.environment["OPENFUSE_DEVICE_VERIFY_CLOSE_AFTER"], let sec = Double(raw), sec > 0 {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(sec * 1_000_000_000))
                        guard !Task.isCancelled, !didCleanUp else { return }
                        closePlayer()
                    }
                }
            }
        }
        .ignoresSafeArea()
        .onDisappear { cleanup() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveProgress() } }
        .onReceive(ticker) { _ in tick() }
        .sheet(isPresented: $showingEpisodes) {
            MobileEpisodeListSheet(currentItem: item) { version in
                Task { @MainActor in
                    if let next = await model.playbackItem(for: version) { onSwitchItem?(next) }
                }
            }
            .environmentObject(model)
        }
        .sheet(isPresented: $showingPlaybackInfo) {
            NavigationStack {
                List {
                    Section("播放") {
                        LabeledContent("标题", value: item.title)
                        if let subtitle = item.subtitle { LabeledContent("集数", value: subtitle) }
                        if let version = item.versionLabel { LabeledContent("版本", value: version) }
                        LabeledContent("位置", value: "\(MobilePlayerSupport.timecode(currentTime)) / \(MobilePlayerSupport.timecode(duration))")
                    }
                    Section("网络与缓冲") {
                        LabeledContent("Observed 码率", value: formatBitrate(observedBitrate))
                        LabeledContent("已加载时长", value: String(format: "%.1f 秒", loadedSeconds))
                        LabeledContent("状态", value: isInterrupted ? "连接中断" : (isBuffering ? "缓冲中" : "播放就绪"))
                    }
                    Section("轨道") {
                        LabeledContent("音轨", value: selectedAudioLabel)
                        LabeledContent("字幕", value: selectedSubtitleLabel)
                    }
                }
                .navigationTitle("播放信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingPlaybackInfo = false } } }
            }
            .presentationDetents([.medium])
            .environment(\.colorScheme, .dark)
        }
    }

    // MARK: - Chrome

    private func topBar(landscape: Bool) -> some View {
        HStack(spacing: 10) {
            Button { closePlayer() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel("关闭播放器")
            .accessibilityIdentifier("player-close-button")

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                let subtitleLine = [item.subtitle, orientation.isLandscapeFullscreen ? selectedSubtitleLabel : item.versionLabel]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !subtitleLine.isEmpty {
                    Text(subtitleLine).font(.caption2).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)

            Button { toggleLandscapeFullscreen() } label: {
                Image(systemName: orientation.isLandscapeFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.body.weight(.semibold))
            }
            .buttonStyle(PlayerIconButtonStyle())
            .accessibilityLabel(orientation.isLandscapeFullscreen ? "退出全屏" : "全屏播放")
            .accessibilityIdentifier("player-fullscreen-button")
            .accessibilityValue(orientation.isLandscapeFullscreen ? "landscape-fullscreen" : "normal")

            if pipSupported, pipController != nil || !landscape {
                Button {
                    if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
                    else { pipController?.startPictureInPicture() }
                } label: { Image(systemName: "pip.enter").font(.body) }
                .buttonStyle(PlayerIconButtonStyle())
                .accessibilityLabel("画中画")
            }
            MobileAirPlayButton().frame(width: 36, height: 36)
            Button { showingPlaybackInfo = true } label: { Image(systemName: "info.circle").font(.body) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 36))
                .accessibilityLabel("播放信息")
        }
        .padding(.horizontal, landscape ? 22 : 14)
        .padding(.top, landscape ? 4 : 6)
        .padding(.bottom, 10)
        .background(Color(white: 0.06).opacity(0.96))
    }

    @ViewBuilder
    private func bottomPanel(landscape: Bool) -> some View {
        if landscape {
            // Infuse-style single slim row in landscape (no tall stacked box).
            HStack(spacing: 4) {
                Button { togglePlayback() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 34, height: 34)
                        .background(.white, in: Circle()).foregroundStyle(.black)
                }
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
                Button { seekBy(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("快退 10 秒")
                Button { seekBy(10) } label: { Image(systemName: "goforward.10").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("快进 10 秒")

                Text(MobilePlayerSupport.timecode(scrubPosition ?? currentTime))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.9))
                    .frame(width: 42)
                Slider(
                    value: Binding(get: { scrubPosition ?? (duration > 0 ? min(currentTime, duration) : 0) }, set: { scrubPosition = $0 }),
                    in: 0...max(duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition { seek(to: target); scrubPosition = nil }
                        scheduleAutoHide()
                    }
                )
                .tint(.white)
                .frame(minWidth: 80)
                .accessibilityLabel("播放进度")
                Text(MobilePlayerSupport.timecode(duration))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 42)

                if !adjacentEpisodes.isEmpty {
                    Button { showingEpisodes = true } label: { Image(systemName: "list.bullet").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("选集")
                }
                Button { openPanel(.subtitles) } label: {
                    Image(systemName: selectedSubtitleKey == nil ? "captions.bubble" : "captions.bubble.fill").font(.body)
                }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 36))
                .accessibilityLabel("字幕")
                .accessibilityIdentifier("player-subtitle-button")
                if !audioOptions.isEmpty {
                    Button { openPanel(.audio) } label: { Image(systemName: "waveform").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("音轨")
                }
                Button { openPanel(.speed) } label: {
                    Text(MobilePlayerSupport.speedText(playbackRate)).font(.subheadline.weight(.semibold))
                }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 36))
                .frame(minWidth: 40)
                .accessibilityLabel("倍速")

                Menu {
                    Button(fillScreen ? "适应画面（不裁切）" : "填满屏幕") { fillScreen.toggle() }
                    if canToggleJellyfinMode {
                        Button(item.isTranscoded ? "切换为原画直连" : "切换为服务器转码") { toggleJellyfinMode() }
                    }
                    Button("播放信息") { showingPlaybackInfo = true }
                } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)) }
                    .frame(width: 36, height: 36)
                    .accessibilityLabel("更多播放设置")
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(Color(white: 0.08).opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.bottom, 4)
        } else {
            portraitBottomPanel
        }
    }

    private var portraitBottomPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(MobilePlayerSupport.timecode(scrubPosition ?? currentTime)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.9))
                Slider(
                    value: Binding(get: { scrubPosition ?? (duration > 0 ? min(currentTime, duration) : 0) }, set: { scrubPosition = $0 }),
                    in: 0...max(duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition { seek(to: target); scrubPosition = nil }
                        scheduleAutoHide()
                    }
                )
                .tint(.white).accessibilityLabel("播放进度")
                Text(MobilePlayerSupport.timecode(duration)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 26) {
                Button { switchAdjacent(offset: -1) } label: { Image(systemName: "backward.end.fill").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle()).disabled(!hasPreviousEpisode).accessibilityLabel("上一集")
                Button { seekBy(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: 20)) }
                    .buttonStyle(PlayerIconButtonStyle()).accessibilityLabel("快退 10 秒")
                Button { togglePlayback() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24, weight: .bold))
                        .frame(width: 52, height: 52).background(.white, in: Circle()).foregroundStyle(.black)
                }
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
                Button { seekBy(10) } label: { Image(systemName: "goforward.10").font(.system(size: 20)) }
                    .buttonStyle(PlayerIconButtonStyle()).accessibilityLabel("快进 10 秒")
                Button { switchAdjacent(offset: 1) } label: { Image(systemName: "forward.end.fill").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle()).disabled(!hasNextEpisode).accessibilityLabel("下一集")
            }
            HStack(spacing: 0) {
                if !adjacentEpisodes.isEmpty {
                    Button { showingEpisodes = true } label: { Image(systemName: "list.bullet").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("选集")
                    Spacer(minLength: 0)
                }
                Button { openPanel(.subtitles) } label: {
                    Image(systemName: selectedSubtitleKey == nil ? "captions.bubble" : "captions.bubble.fill").font(.body)
                }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("字幕").accessibilityIdentifier("player-subtitle-button")
                Spacer(minLength: 0)
                if !audioOptions.isEmpty {
                    Button { openPanel(.audio) } label: { Image(systemName: "waveform").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("音轨")
                    Spacer(minLength: 0)
                }
                Button { openPanel(.speed) } label: { Text(MobilePlayerSupport.speedText(playbackRate)).font(.subheadline.weight(.semibold)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("倍速")
                Spacer(minLength: 0)
                Button { openPanel(.timing) } label: { Image(systemName: "timer").font(.body) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("字幕同步")
                Spacer(minLength: 0)
                Menu {
                    Button(fillScreen ? "适应画面（不裁切）" : "填满屏幕") { fillScreen.toggle() }
                    if canToggleJellyfinMode { Button(item.isTranscoded ? "切换为原画直连" : "切换为服务器转码") { toggleJellyfinMode() } }
                    Button("播放信息") { showingPlaybackInfo = true }
                } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)) }
                    .frame(width: 38, height: 38).accessibilityLabel("更多播放设置")
            }
            HStack {
                Text("字幕：\(selectedSubtitleLabel)").font(.caption2).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                Spacer(minLength: 8)
                Text("音轨：\(selectedAudioLabel)").font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
        .background(Color(white: 0.08).opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    @ViewBuilder
    private func overlayPanelContent(landscape: Bool) -> some View {
        switch activePanel {
        case .subtitles:
            MobileTrackOverlayCard(
                title: "字幕", options: subtitleSheetOptions(), includeNone: true, noneTitle: "关闭字幕（无字幕）",
                selectedKey: selectedSubtitleKey, landscape: landscape,
                footerTitle: "调整字幕偏移（当前：\(SubtitleOffsetText.summary(subtitleOffset))）",
                footerAction: { activePanel = .timing },
                onClose: { closePanel() },
                onSelect: { key in applySubtitleSelection(key, persist: true) }
            )
        case .audio:
            MobileTrackOverlayCard(
                title: "音轨",
                options: audioOptions.indices.map { MobileTrackOption(id: audioTrackKeys[$0], title: audioLabels[$0], detail: nil) },
                includeNone: false, noneTitle: "",
                selectedKey: selectedAudioKey.isEmpty ? audioTrackKeys.first : selectedAudioKey, landscape: landscape,
                onClose: { closePanel() },
                onSelect: { key in if let key { selectAudioKey(key, persist: true) } }
            )
        case .speed:
            MobileTrackOverlayCard(
                title: "播放倍速",
                options: MobilePlayerSupport.playbackRates.map { MobileTrackOption(id: "\($0)", title: MobilePlayerSupport.speedText($0), detail: nil) },
                includeNone: false, noneTitle: "", selectedKey: "\(playbackRate)", landscape: landscape,
                onClose: { closePanel() },
                onSelect: { key in if let key, let rate = Double(key) { setPlaybackRate(rate) } }
            )
        case .timing:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("字幕同步").font(.headline).foregroundStyle(.white)
                    Spacer()
                    Button("完成") { closePanel() }.foregroundStyle(MobileTheme.accent)
                }.padding()
                MobileSubtitleOffsetSection(offset: $subtitleOffset) { value in setSubtitleOffset(value) }
                    .foregroundStyle(.white)
            }
            .background(Color(white: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .environment(\.colorScheme, .dark)
        case nil:
            EmptyView()
        }
    }

    private func openPanel(_ kind: MobilePlayerPanelKind) {
        autoHideTask?.cancel()
        activePanel = kind
        chromeVisible = true
    }

    private func closePanel() {
        activePanel = nil
        scheduleAutoHide()
    }

    private func subtitleBottomPadding(in size: CGSize, landscape: Bool) -> CGFloat {
        let bottomBar: CGFloat
        if videoRect.height > 1, videoRect.maxY > 0 {
            bottomBar = max(0, size.height - videoRect.maxY)
        } else {
            bottomBar = max(0, (size.height - size.width * 9.0 / 16.0) / 2)
        }
        let panelHeight: CGFloat = landscape ? 60 : 206
        let padding = chromeVisible ? max(bottomBar + 28, panelHeight + 12) : bottomBar + 28
        return min(padding, size.height * 0.68)
    }

    private var interruptedBanner: some View {
        VStack(spacing: 10) {
            Text("连接中断").font(.headline).foregroundStyle(.white)
            if let errorText { Text(errorText).font(.caption2).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center) }
            Button("重试") { retryPlayback() }.buttonStyle(.borderedProminent)
        }
        .padding(20).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Subtitle sheet helpers

    private func subtitleSheetOptions() -> [MobileTrackOption] {
        let embedded = subtitleOptions.indices.map {
            MobileTrackOption(id: subtitleTrackKeys[$0], title: subtitleLabels[$0], detail: "内嵌字幕")
        }
        let external = sidecarTracks.map {
            MobileTrackOption(id: "sub-sidecar:\($0.id)", title: $0.displayName, detail: "外挂字幕 · \($0.format.displayName)")
        }
        // External tracks first so 简体 is easy to spot, matching Mac ordering.
        return external + embedded
    }

    // MARK: - Setup & teardown

    private func setupPlayer() {
        teardownPlayerObjects()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)

        isLoading = true
        isInterrupted = false
        didFinishNaturally = false
        errorText = nil
        let (newPlayer, loader) = model.makePlayer(for: item)
        player = newPlayer
        resourceLoader = loader
        newPlayer.appliesMediaSelectionCriteriaAutomatically = false

        if let avItem = newPlayer.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main
            ) { _ in
                Task { @MainActor in self.handlePlaybackEnded(newPlayer) }
            }
            failedObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: avItem, queue: .main
            ) { note in
                let reason = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in
                    if let reason { self.errorText = reason.localizedDescription }
                    self.handleStreamInterrupted(newPlayer)
                }
            }
        }

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { time in
            Task { @MainActor in
                guard self.player === newPlayer else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.lastPosition = max(0, seconds)
                    self.currentTime = max(0, seconds)
                }
                if let d = newPlayer.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
            }
        }

        let generation = setupGeneration
        loadTask = Task { @MainActor in
            let asset = newPlayer.currentItem?.asset ?? AVURLAsset(url: item.url)
            if let loaded = try? await asset.load(.duration), loaded.seconds.isFinite {
                duration = loaded.seconds
            }
            configureTracks(restorePreferences: true)
            await waitUntilReady(newPlayer)
            guard !Task.isCancelled, setupGeneration == generation, player === newPlayer else { return }
            configureTracks(restorePreferences: false)
            isLoading = newPlayer.currentItem?.status != .readyToPlay

            let env = ProcessInfo.processInfo.environment
            if let raw = env["OPENFUSE_AUTOPLAY_SEEK"], let seconds = Double(raw) {
                newPlayer.pause()
                let ok = await preciseSeek(newPlayer, to: seconds)
                seekError = ok ? nil : "精确 seek 未完成"
                try? await Task.sleep(nanoseconds: 300_000_000)
                if env["OPENFUSE_AUTOPLAY_PAUSE"] == "1" { newPlayer.pause() } else { newPlayer.play() }
                applyRate()
            } else {
                if let resume = item.resumePosition, resume > 0 { _ = await preciseSeek(newPlayer, to: resume) }
                newPlayer.play()
                applyRate()
            }
            reportStartIfNeeded(newPlayer)

            if let raw = env["OPENFUSE_AUTOPLAY_STOP_AFTER"], let seconds = Double(raw), seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                closePlayer()
            }
        }
    }

    private func teardownPlayerObjects() {
        setupGeneration &+= 1
        loadTask?.cancel(); loadTask = nil
        stopAfterTask?.cancel(); stopAfterTask = nil
        if let token = endObserver { NotificationCenter.default.removeObserver(token) }
        endObserver = nil
        if let token = failedObserver { NotificationCenter.default.removeObserver(token) }
        failedObserver = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        pipController?.stopPictureInPicture()
        pipController = nil
        playerLayer = nil
        player?.pause()
        player = nil
        resourceLoader = nil
    }

    private func cleanup() {
        guard !didCleanUp else { return }
        didCleanUp = true
        saveProgress()
        model.reportPlaybackStopped(item, position: lastPosition)
        autoHideTask?.cancel()
        teardownPlayerObjects()
    }

    private func closePlayer() {
        if ProcessInfo.processInfo.environment["OPENFUSE_DEVICE_VERIFY_CLOSE_AFTER"] != nil {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("close-test.log")
            if let fh = try? FileHandle(forWritingTo: url) { fh.seekToEndOfFile(); fh.write(Data("close\n".utf8)); try? fh.close() }
            else { try? Data("close\n".utf8).write(to: url) }
        }
        cleanup()
        if let onClose { onClose() } else { dismiss() }
    }

    // MARK: - Playback actions

    private func configureTracks(restorePreferences: Bool) {
        guard let player, let asset = player.currentItem?.asset else { return }
        let newAudioGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .audible)
        let newSubGroup = asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
        audioGroup = newAudioGroup
        subtitleGroup = newSubGroup
        audioOptions = newAudioGroup?.options ?? []
        subtitleOptions = (newSubGroup?.options ?? []).filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        audioTrackKeys = audioOptions.indices.map { "audio:\($0)" }
        subtitleTrackKeys = subtitleOptions.indices.map { "sub-embedded:\($0)" }
        let tracks = asset.tracks(withMediaType: .audio)
        audioLabels = audioOptions.indices.map { index in
            let codec = tracks.indices.contains(index) ? Self.audioCodec(tracks[index]) : audioOptions[index].displayName
            return "音轨 \(index + 1) · \(codec)"
        }
        if audioLabels.count == 1, let server = item.serverAudioLabel { audioLabels[0] = "音轨 1 · \(server)" }
        subtitleLabels = subtitleOptions.map(\.displayName)

        if audioTrackKeys.isEmpty { selectedAudioKey = "" }
        else if restorePreferences {
            let saved = model.playbackRecord(for: item)?.preferredAudioTrackID
            if let saved, audioTrackKeys.contains(saved) { selectAudioKey(saved, persist: false) }
            else {
                let current = audioGroup.flatMap { group in
                    player.currentItem?.currentMediaSelection.selectedMediaOption(in: group)
                }.flatMap { audioOptions.firstIndex(of: $0) }
                selectedAudioKey = "audio:\(current ?? 0)"
            }
        }

        if restorePreferences {
            let saved = model.playbackRecord(for: item)?.preferredSubtitleTrackID
            if let saved, saved == "off" || subtitleTrackKeys.contains(saved) || sidecarTracks.contains(where: { saved == "sub-sidecar:\($0.id)" }) {
                applySubtitleSelection(saved == "off" ? nil : saved, persist: false)
            } else {
                let preferred = preferredChineseSidecarIndex()
                if let preferred { applySubtitleSelection("sub-sidecar:\(sidecarTracks[preferred].id)", persist: false) }
                else {
                    let current = subtitleGroup.flatMap { group in
                        player.currentItem?.currentMediaSelection.selectedMediaOption(in: group)
                    }.flatMap { subtitleOptions.firstIndex(of: $0) }
                    selectedSubtitleKey = current.map { subtitleTrackKeys[$0] }
                    if current == nil { sidecarIndex = nil; cues = []; subtitleText = "" }
                }
            }
        }

        let env = ProcessInfo.processInfo.environment
        if restorePreferences, let raw = env["OPENFUSE_AUTOPLAY_AUDIO_INDEX"], let n = Int(raw), audioOptions.indices.contains(n - 1) {
            selectAudioKey(audioTrackKeys[n - 1], persist: false)
        }
        if restorePreferences, let raw = env["OPENFUSE_AUTOPLAY_SUBTITLE_INDEX"], let n = Int(raw) {
            if n == 0 { applySubtitleSelection(nil, persist: false) }
            else if sidecarTracks.indices.contains(n - 1) { applySubtitleSelection("sub-sidecar:\(sidecarTracks[n - 1].id)", persist: false) }
            else if subtitleOptions.indices.contains(n - 1) { applySubtitleSelection(subtitleTrackKeys[n - 1], persist: false) }
        }
    }

    private func preferredChineseSidecarIndex() -> Int? {
        sidecarTracks.firstIndex {
            let lang = ($0.language ?? "").lowercased()
            return lang.hasPrefix("zh-hans") || lang.hasPrefix("zh-cn") || lang == "zh" || $0.displayName.contains("简体")
        } ?? sidecarTracks.firstIndex { ($0.language ?? "").lowercased().hasPrefix("zh") }
    }

    private func selectAudioKey(_ key: String, persist: Bool) {
        guard let idx = audioTrackKeys.firstIndex(of: key), audioOptions.indices.contains(idx),
              let player, let group = audioGroup else { return }
        player.currentItem?.select(audioOptions[idx], in: group)
        selectedAudioKey = key
        if persist { saveProgress(finished: false) }
    }

    private func applySubtitleSelection(_ key: String?, persist: Bool) {
        guard let player else { return }
        sidecarIndex = nil
        cues = []
        subtitleText = ""
        if let key, key.hasPrefix("sub-sidecar:"),
           let idx = sidecarTracks.firstIndex(where: { "sub-sidecar:\($0.id)" == key }) {
            if let group = subtitleGroup { player.currentItem?.select(nil, in: group) }
            sidecarIndex = idx
            selectedSubtitleKey = key
            if let url = sidecarTracks[idx].url {
                cues = (try? SubtitleParser.parse(url: url)) ?? []
            }
        } else if let key, let idx = subtitleTrackKeys.firstIndex(of: key), subtitleOptions.indices.contains(idx) {
            if let group = subtitleGroup { player.currentItem?.select(subtitleOptions[idx], in: group) }
            selectedSubtitleKey = key
        } else {
            if let group = subtitleGroup { player.currentItem?.select(nil, in: group) }
            selectedSubtitleKey = nil
        }
        if persist { saveProgress(finished: false) }
    }

    private func setSubtitleOffset(_ value: Double) {
        subtitleOffset = SubtitleOffsetText.normalized(value)
        MobilePlayerSupport.saveSubtitleOffset(subtitleOffset, resumeKey: item.fingerprint.resumeKey)
        tick()
    }

    private func applyRate() {
        guard isPlaying || player?.rate != 0 else { return }
        player?.rate = Float(playbackRate)
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play(); applyRate() }
        chromeVisible = true
        scheduleAutoHide()
    }

    private func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        player?.rate = Float(rate)
        scheduleAutoHide()
    }

    private func seekBy(_ delta: TimeInterval) { seek(to: max(0, currentTime + delta)); scheduleAutoHide() }

    private func seek(to seconds: TimeInterval) {
        player?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        currentTime = max(0, seconds)
    }

    private func preciseSeek(_ player: AVPlayer, to seconds: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                continuation.resume(returning: finished)
            }
        }
    }

    private func waitUntilReady(_ player: AVPlayer) async {
        for _ in 0..<40 {
            if Task.isCancelled || player.currentItem?.status == .readyToPlay { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func reportStartIfNeeded(_ target: AVPlayer) {
        guard lastReportedAt < -50 else { return }
        lastReportedAt = target.currentTime().seconds
        model.reportPlaybackStart(item, position: max(0, target.currentTime().seconds))
    }

    private func handlePlaybackEnded(_ endedPlayer: AVPlayer) {
        guard player === endedPlayer, !didFinishNaturally else { return }
        didFinishNaturally = true
        isBuffering = false
        isLoading = false
        let currentDuration = duration > 0 ? duration : (endedPlayer.currentItem?.duration.seconds ?? 0)
        if currentDuration.isFinite, currentDuration > 0 {
            model.recordProgress(item: item, duration: currentDuration, position: 0, finished: true, audioTrackID: selectedAudioKey.isEmpty ? nil : selectedAudioKey, subtitleTrackID: selectedSubtitleKey)
        }
        model.reportPlaybackStopped(item, position: 0)
        Task { @MainActor in
            guard ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] != "0",
                  let next = await model.nextEpisodeItem(after: item) else { return }
            onSwitchItem?(next)
        }
    }

    private func handleStreamInterrupted(_ failedPlayer: AVPlayer) {
        guard player === failedPlayer, !isInterrupted, !didFinishNaturally else { return }
        saveProgress(finished: false)
        let pos = failedPlayer.currentTime().seconds
        interruptedPosition = pos.isFinite ? max(0, pos) : lastPosition
        isInterrupted = true
        isLoading = false
        isBuffering = false
        if let err = failedPlayer.currentItem?.error?.localizedDescription { errorText = err }
        failedPlayer.pause()
        chromeVisible = true
        autoHideTask?.cancel()
        model.reportPlaybackProgress(item, position: interruptedPosition, isPaused: true)
    }

    private func retryPlayback() {
        let target = interruptedPosition
        teardownPlayerObjects()
        interruptedPosition = target
        setupPlayerWithResume(target)
        chromeVisible = true
        scheduleAutoHide()
    }

    private func setupPlayerWithResume(_ resume: TimeInterval) {
        teardownPlayerObjects()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        isInterrupted = false
        errorText = nil
        isLoading = true
        didFinishNaturally = false
        let (newPlayer, loader) = model.makePlayer(for: item)
        player = newPlayer
        resourceLoader = loader
        newPlayer.appliesMediaSelectionCriteriaAutomatically = false
        if let avItem = newPlayer.currentItem {
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main) { _ in
                Task { @MainActor in self.handlePlaybackEnded(newPlayer) }
            }
            failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: avItem, queue: .main) { _ in
                Task { @MainActor in self.handleStreamInterrupted(newPlayer) }
            }
        }
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { time in
            Task { @MainActor in
                guard self.player === newPlayer, time.seconds.isFinite else { return }
                self.currentTime = max(0, time.seconds)
                self.lastPosition = self.currentTime
                if let d = newPlayer.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
            }
        }
        let generation = setupGeneration
        loadTask = Task { @MainActor in
            let asset = newPlayer.currentItem?.asset ?? AVURLAsset(url: item.url)
            if let loaded = try? await asset.load(.duration), loaded.seconds.isFinite { duration = loaded.seconds }
            configureTracks(restorePreferences: true)
            await waitUntilReady(newPlayer)
            guard !Task.isCancelled, setupGeneration == generation, player === newPlayer else { return }
            _ = await preciseSeek(newPlayer, to: resume)
            newPlayer.play()
            applyRate()
            reportStartIfNeeded(newPlayer)
        }
    }

    private func switchAdjacent(offset: Int) {
        guard let index = adjacentIndex, adjacentEpisodes.indices.contains(index + offset) else { return }
        let target = adjacentEpisodes[index + offset]
        isLoading = true
        Task { @MainActor in
            for version in target.versions {
                if let next = await model.playbackItem(for: version) { onSwitchItem?(next); return }
            }
            isLoading = false
        }
    }

    private func toggleJellyfinMode() {
        guard canToggleJellyfinMode, let workID = item.workID, let episodeID = item.episodeID,
              let episode = model.episodes(for: workID).first(where: { $0.id == episodeID }),
              let source = model.jellyfinSources.first(where: { $0.id == item.sourceID }) else { return }
        let itemID = episode.serverID ?? episode.remotePath ?? ""
        guard !itemID.isEmpty else { return }
        isLoading = true
        let position = currentTime
        Task { @MainActor in
            var next = await model.jellyfinPlaybackItem(
                source: source, itemID: itemID, title: item.title, subtitle: item.subtitle,
                workID: workID, episodeID: episode.id, seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber,
                forceHLS: !item.isTranscoded
            )
            next?.resumePosition = position
            if let next { onSwitchItem?(next) } else { isLoading = false }
        }
    }

    private func toggleChrome() {
        chromeVisible.toggle()
        if chromeVisible { scheduleAutoHide() } else { autoHideTask?.cancel() }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard chromeVisible, !isAutoplayAcceptance, !isInterrupted, activePanel == nil else { return }
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, chromeVisible else { return }
            chromeVisible = false
        }
    }

    private func toggleLandscapeFullscreen() {
        orientation.setLandscapeFullscreen(!orientation.isLandscapeFullscreen)
        chromeVisible = true
        scheduleAutoHide()
    }

    private func tick() {
        guard let player else { return }
        if player.currentItem?.status == .readyToPlay { isLoading = false }
        isBuffering = !isInterrupted && !didFinishNaturally && (player.timeControlStatus == .waitingToPlayAtSpecifiedRate || player.currentItem?.status != .readyToPlay)
        if let layer = playerLayer {
            let rect = layer.videoRect
            if abs(rect.maxY - videoRect.maxY) > 1 || abs(rect.height - videoRect.height) > 1 { videoRect = rect }
        }
        if let event = player.currentItem?.accessLog()?.events.last { observedBitrate = event.observedBitrate }
        if let ranges = player.currentItem?.loadedTimeRanges {
            loadedSeconds = ranges.reduce(0) { $0 + max(0, $1.timeRangeValue.duration.seconds) }
        }
        if player.currentItem?.status == .failed, !isInterrupted { handleStreamInterrupted(player) }
        if !didFinishNaturally, abs(currentTime - lastReportedAt) >= 10 {
            lastReportedAt = currentTime
            model.reportPlaybackProgress(item, position: currentTime, isPaused: player.rate == 0)
        }
        let cueTime = currentTime - subtitleOffset
        if let cue = cues.first(where: { cueTime >= $0.start && cueTime < $0.end }) { subtitleText = cue.text }
        else if !cues.isEmpty { subtitleText = "" }
        if !didPauseAtTarget, let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_PAUSE_AT"], let target = Double(raw), currentTime >= target {
            didPauseAtTarget = true
            player.pause()
            saveProgress()
        }
        // Configure media groups once async groups finish loading.
        if restoreNeedsRefresh, audioOptions.count <= 1 { configureTracks(restorePreferences: false) }
    }

    private var restoreNeedsRefresh: Bool {
        guard let asset = player?.currentItem?.asset else { return false }
        return asset.mediaSelectionGroup(forMediaCharacteristic: .legible)?.options.count != subtitleOptions.count
    }

    private func saveProgress(finished: Bool? = nil) {
        guard let player, !didFinishNaturally || finished == true else { return }
        let pos = player.currentTime().seconds
        guard pos.isFinite else { return }
        let currentDuration = duration > 0 ? duration : (player.currentItem?.duration.seconds ?? 0)
        guard currentDuration.isFinite, currentDuration > 0 else { return }
        let resolvedFinished = finished ?? ResumePolicy.isFinished(position: pos, duration: currentDuration)
        model.recordProgress(
            item: item, duration: currentDuration, position: resolvedFinished ? 0 : pos,
            finished: resolvedFinished,
            audioTrackID: selectedAudioKey.isEmpty ? nil : selectedAudioKey,
            subtitleTrackID: selectedSubtitleKey ?? "off"
        )
    }

    private static func audioCodec(_ track: AVAssetTrack) -> String {
        guard let description = track.formatDescriptions.first else { return "音频" }
        let format = description as! CMFormatDescription
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kAudioFormatEnhancedAC3: return "E-AC-3"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatAC3: return "AC-3"
        default: return "音频"
        }
    }

    private func formatBitrate(_ value: Double) -> String {
        value > 0 ? String(format: "%.2f Mbps", value / 1_000_000) : "—"
    }
}

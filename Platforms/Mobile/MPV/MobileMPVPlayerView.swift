/// Container that rebuilds a fresh libmpv session (new engine + new CAMetalLayer)
/// when the player flips between portrait and landscape geometry. MoltenVK wid
/// mode cannot re-target an existing Metal surface reliably; a fresh layer at
/// the settled orientation size always renders correctly.
struct MobileMPVPlayerView: View {
    let item: MobilePlaybackItem
    var onClose: (() -> Void)? = nil
    var onItemChange: ((MobilePlaybackItem) -> Void)? = nil

    @State private var sessionID = UUID()
    @State private var positionMirror: TimeInterval = 0
    @State private var lastContainerWidth: CGFloat = 0
    @State private var rebuildTask: Task<Void, Never>?

    var body: some View {
        MPVSessionPlayerView(
            item: item,
            initialResume: positionMirror > 0.5 ? positionMirror : nil,
            positionMirror: $positionMirror,
            onClose: onClose,
            onItemChange: onItemChange
        )
        .id(sessionID)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { newSize in
            guard lastContainerWidth > 0 else { lastContainerWidth = newSize.width; return }
            guard abs(newSize.width - lastContainerWidth) > 80 else { return }
            lastContainerWidth = newSize.width
            scheduleSessionRebuild()
        }
        .onDisappear { rebuildTask?.cancel() }
    }

    private func scheduleSessionRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            sessionID = UUID()
        }
    }
}

import Combine
import OpenFuseData
import SwiftUI
import UIKit

/// libmpv player with the same touch chrome as the AVPlayer path.
private struct MPVSessionPlayerView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MobilePlaybackItem
    var initialResume: TimeInterval? = nil
    @Binding var positionMirror: TimeInterval
    var onClose: (() -> Void)? = nil
    var onItemChange: ((MobilePlaybackItem) -> Void)? = nil

    @StateObject private var engine = MobileMPVEngine()
    @State private var didStart = false
    @State private var didCleanUp = false
    @State private var chromeVisible = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var trackRestoreTask: Task<Void, Never>?
    @State private var showingEpisodes = false
    @State private var activePanel: MobilePlayerPanelKind?
    @State private var showingInfo = false
    @State private var subtitleOffset: Double = 0
    @State private var subtitleDrift: SubtitleDriftCorrection = .none
    @State private var playbackRate: Double = 1
    @State private var explicitSubtitleSelection = false
    @State private var isInterrupted = false
    @State private var didFinishNaturally = false
    @State private var interruptedPosition: TimeInterval = 0
    @State private var lastReportedAt: TimeInterval = -100
    @State private var scrubPosition: Double?
    @State private var lastViewSize: CGSize = .zero
    @State private var lastSubtitleMargin: Double = -1
    @ObservedObject private var orientation = MobilePlayerOrientation.shared

    private let ticker = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()
    private var currentItem: MobilePlaybackItem { item }
    private var isAutoplayAcceptance: Bool {
        ProcessInfo.processInfo.arguments.contains("--autoplay-sample")
            || ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] == "1"
    }
    private var subtitleSelectionKey: String? {
        explicitSubtitleSelection && engine.selectedSubtitleID == nil ? nil : engine.selectedSubtitleID.map { "mpv-sub:\($0)" }
    }
    private var selectedSubtitleName: String {
        if let id = engine.selectedSubtitleID, let track = engine.subtitleTracks.first(where: { $0.id == id }) { return track.displayName }
        return "关闭字幕（无字幕）"
    }
    private var selectedAudioName: String {
        if let id = engine.selectedAudioID, let track = engine.audioTracks.first(where: { $0.id == id }) { return track.displayName }
        return engine.audioTracks.first?.displayName ?? "默认音轨"
    }
    private var adjacentEpisodes: [MergedLibraryEpisode] { model.adjacentEpisodeItems(for: item) }
    private var adjacentIndex: Int? {
        adjacentEpisodes.firstIndex { $0.seasonNumber == item.seasonNumber && $0.episodeNumber == item.episodeNumber }
    }
    private var hasPreviousEpisode: Bool { if let i = adjacentIndex { return i > 0 }; return false }
    private var hasNextEpisode: Bool { if let i = adjacentIndex { return i + 1 < adjacentEpisodes.count }; return false }
    private var canToggleJellyfinMode: Bool {
        (item.sourceKind == "jellyfin" || item.sourceKind == "emby") && item.workID != nil && item.episodeID != nil
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                MobileMPVSurface(engine: engine)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { toggleChrome() }

                if (!engine.isReady || engine.isBuffering) && !didFinishNaturally && !isInterrupted {
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(engine.isReady ? "正在缓冲…" : "正在打开视频…").font(.caption).foregroundStyle(.white)
                        if engine.cacheSpeed > 0 {
                            Text(MobilePlayerSupport.byteRateText(engine.cacheSpeed))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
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
                    VStack(spacing: 10) {
                        Text("连接中断").font(.headline).foregroundStyle(.white)
                        Text("播放进度已保留，可从当前位置重试").font(.caption).foregroundStyle(.white.opacity(0.75))
                        Button("重试") { retryInterrupted() }.buttonStyle(.borderedProminent)
                    }
                    .padding(20).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
                } else if didFinishNaturally && onItemChange != nil {
                    VStack(spacing: 12) {
                        Text("播放完毕").font(.headline).foregroundStyle(.white)
                        HStack(spacing: 14) {
                            Button("重播") {
                                didFinishNaturally = false
                                play(currentItem, resumeOverride: 0)
                            }.buttonStyle(.bordered)
                            Button("关闭") { closePlayer() }.buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(20).background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .onAppear {
                lastViewSize = geo.size
                startIfNeeded()
                updateSubtitleMargin(for: geo.size)
                if let raw = ProcessInfo.processInfo.environment["OPENFUSE_DEVICE_VERIFY_CLOSE_AFTER"], let sec = Double(raw), sec > 0 {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(sec * 1_000_000_000))
                        guard !Task.isCancelled, !didCleanUp else { return }
                        closePlayer()
                    }
                }
            }
            .onChange(of: geo.size) { _, newSize in
                lastViewSize = newSize
                updateSubtitleMargin(for: newSize)
            }
            .onChange(of: chromeVisible) { _, _ in updateSubtitleMargin(for: geo.size) }
            .onChange(of: engine.videoAspect) { _, _ in updateSubtitleMargin(for: geo.size) }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .onDisappear { cleanup() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveProgress() } }
        .onChange(of: engine.isReady) { _, ready in if ready { reportStartIfNeeded() } }
        .onReceive(ticker) { _ in tick() }
        .task {
            guard let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_STOP_AFTER"],
                  let seconds = Double(raw), seconds > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            closePlayer()
        }
        .sheet(isPresented: $showingEpisodes) {
            MobileEpisodeListSheet(currentItem: item) { version in
                Task { @MainActor in
                    if let next = await model.playbackItem(for: version) { onItemChange?(next) }
                }
            }
            .environmentObject(model)
        }
        .sheet(isPresented: $showingInfo) {
            NavigationStack {
                List {
                    Section("播放") {
                        LabeledContent("标题", value: item.title)
                        LabeledContent("位置", value: "\(MobilePlayerSupport.timecode(engine.position)) / \(MobilePlayerSupport.timecode(engine.duration))")
                        LabeledContent("缓存速度", value: engine.cacheSpeed > 0 ? MobilePlayerSupport.byteRateText(engine.cacheSpeed) : "—")
                        if let bytes = engine.bytePosition, let total = engine.byteSize, total > 0 {
                            LabeledContent("已读取", value: "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        }
                    }
                    Section("轨道") {
                        LabeledContent("音轨", value: selectedAudioName)
                        LabeledContent("字幕", value: selectedSubtitleName)
                    }
                }
                .navigationTitle("播放信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingInfo = false } } }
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
                    .foregroundStyle(.white).frame(width: 36, height: 36)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel("关闭播放器")
            .accessibilityIdentifier("player-close-button")
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(.white)
                let line = [item.subtitle, orientation.isLandscapeFullscreen ? selectedSubtitleName : item.versionLabel]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !line.isEmpty { Text(line).font(.caption2).foregroundStyle(.white.opacity(0.78)).lineLimit(1) }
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
            Button { showingInfo = true } label: { Image(systemName: "info.circle").font(.body) }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("播放信息")
        }
        .padding(.horizontal, landscape ? 22 : 14).padding(.top, landscape ? 4 : 6).padding(.bottom, 10)
        .background(Color(white: 0.06).opacity(0.96))
    }

    @ViewBuilder
    private func bottomPanel(landscape: Bool) -> some View {
        if landscape {
            HStack(spacing: 4) {
                Button { togglePlayback() } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 34, height: 34).background(.white, in: Circle()).foregroundStyle(.black)
                }
                .accessibilityLabel(engine.isPaused ? "播放" : "暂停")
                Button { engine.seek(to: max(0, engine.position - 10)); scheduleAutoHide() } label: { Image(systemName: "gobackward.10").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("快退 10 秒")
                Button { engine.seek(to: engine.position + 10); scheduleAutoHide() } label: { Image(systemName: "goforward.10").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 34)).accessibilityLabel("快进 10 秒")

                Text(MobilePlayerSupport.timecode(scrubPosition ?? engine.position)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.9)).frame(width: 42)
                Slider(
                    value: Binding(get: { scrubPosition ?? min(engine.position, max(engine.duration, 0.1)) }, set: { scrubPosition = $0 }),
                    in: 0...max(engine.duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition { engine.seek(to: target); scrubPosition = nil }
                        scheduleAutoHide()
                    }
                )
                .tint(.white).frame(minWidth: 80)
                Text(MobilePlayerSupport.timecode(engine.duration)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7)).frame(width: 42)

                if !adjacentEpisodes.isEmpty {
                    Button { showingEpisodes = true } label: { Image(systemName: "list.bullet").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("选集")
                }
                Button { openPanel(.subtitles) } label: {
                    Image(systemName: engine.selectedSubtitleID == nil ? "captions.bubble" : "captions.bubble.fill").font(.body)
                }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("字幕").accessibilityIdentifier("player-subtitle-button")
                if !engine.audioTracks.isEmpty {
                    Button { openPanel(.audio) } label: { Image(systemName: "waveform").font(.body) }
                        .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).accessibilityLabel("音轨")
                }
                Button { openPanel(.speed) } label: { Text(MobilePlayerSupport.speedText(playbackRate)).font(.subheadline.weight(.semibold)) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 36)).frame(minWidth: 40).accessibilityLabel("倍速")
                Menu {
                    Button("字幕帧率校正：\(subtitleDrift.shortTitle)") { openPanel(.timing) }
                    if canToggleJellyfinMode { Button(item.isTranscoded ? "切换为原画直连" : "切换为服务器转码") { toggleJellyfinMode() } }
                    Button("播放信息") { showingInfo = true }
                } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)) }
                    .frame(width: 36, height: 36).accessibilityLabel("更多播放设置")
            }
            .padding(.horizontal, 10).frame(height: 52)
            .background(Color(white: 0.08).opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 14).padding(.bottom, 4)
        } else {
            portraitBottomPanel
        }
    }

    private var portraitBottomPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(MobilePlayerSupport.timecode(scrubPosition ?? engine.position)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.9))
                Slider(
                    value: Binding(get: { scrubPosition ?? min(engine.position, max(engine.duration, 0.1)) }, set: { scrubPosition = $0 }),
                    in: 0...max(engine.duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition { engine.seek(to: target); scrubPosition = nil }
                        scheduleAutoHide()
                    }
                ).tint(.white)
                Text(MobilePlayerSupport.timecode(engine.duration)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 26) {
                Button { switchAdjacent(offset: -1) } label: { Image(systemName: "backward.end.fill").font(.system(size: 17)) }
                    .buttonStyle(PlayerIconButtonStyle()).disabled(!hasPreviousEpisode).accessibilityLabel("上一集")
                Button { engine.seek(to: max(0, engine.position - 10)); scheduleAutoHide() } label: { Image(systemName: "gobackward.10").font(.system(size: 20)) }
                    .buttonStyle(PlayerIconButtonStyle()).accessibilityLabel("快退 10 秒")
                Button { togglePlayback() } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill").font(.system(size: 24, weight: .bold))
                        .frame(width: 52, height: 52).background(.white, in: Circle()).foregroundStyle(.black)
                }.accessibilityLabel(engine.isPaused ? "播放" : "暂停")
                Button { engine.seek(to: engine.position + 10); scheduleAutoHide() } label: { Image(systemName: "goforward.10").font(.system(size: 20)) }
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
                    Image(systemName: engine.selectedSubtitleID == nil ? "captions.bubble" : "captions.bubble.fill").font(.body)
                }
                .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("字幕").accessibilityIdentifier("player-subtitle-button")
                Spacer(minLength: 0)
                if !engine.audioTracks.isEmpty {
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
                Button { openPanel(.subtitles) } label: { Image(systemName: "slider.horizontal.3").font(.body) }
                    .buttonStyle(PlayerIconButtonStyle(minimumSize: 38)).accessibilityLabel("更多字幕设置")
            }
            HStack {
                Text("字幕：\(selectedSubtitleName)").font(.caption2).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                Spacer(minLength: 8)
                Text(selectedAudioName).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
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
                title: "字幕",
                options: engine.subtitleTracks.map { track in
                    MobileTrackOption(id: "mpv-sub:\(track.id)", title: track.displayName, detail: (track.external ? "外挂字幕" : "内嵌字幕") + (track.language.map { " · \($0)" } ?? ""))
                },
                includeNone: true, noneTitle: "关闭字幕（无字幕）", selectedKey: subtitleSelectionKey, landscape: landscape,
                footerTitle: "字幕偏移与帧率校正…", footerAction: { activePanel = .timing },
                onClose: { closePanel() },
                onSelect: { key in
                    explicitSubtitleSelection = true
                    if let key, key.hasPrefix("mpv-sub:"), let id = Int64(key.dropFirst("mpv-sub:".count)) { engine.selectSubtitle(id) }
                    else { engine.selectSubtitle(nil) }
                    savePreferences()
                }
            )
        case .audio:
            MobileTrackOverlayCard(
                title: "音轨",
                options: engine.audioTracks.map { MobileTrackOption(id: "mpv-audio:\($0.id)", title: $0.displayName, detail: $0.language) },
                includeNone: false, noneTitle: "", selectedKey: engine.selectedAudioID.map { "mpv-audio:\($0)" }, landscape: landscape,
                onClose: { closePanel() },
                onSelect: { key in
                    if let key, key.hasPrefix("mpv-audio:"), let id = Int64(key.dropFirst("mpv-audio:".count)) { engine.selectAudio(id); savePreferences() }
                }
            )
        case .speed:
            MobileTrackOverlayCard(
                title: "播放倍速",
                options: MobilePlayerSupport.playbackRates.map { MobileTrackOption(id: "\($0)", title: MobilePlayerSupport.speedText($0), detail: nil) },
                includeNone: false, noneTitle: "", selectedKey: "\(playbackRate)", landscape: landscape,
                onClose: { closePanel() },
                onSelect: { key in if let key, let rate = Double(key) { playbackRate = rate; engine.setPlaybackSpeed(rate) } }
            )
        case .timing:
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("字幕同步").font(.headline).foregroundStyle(.white)
                        Spacer()
                        Button("完成") { closePanel() }.foregroundStyle(MobileTheme.accent)
                    }.padding([.horizontal, .top])
                    MobileSubtitleOffsetSection(offset: $subtitleOffset) { value in setSubtitleOffset(value) }.foregroundStyle(.white)
                    Picker("字幕帧率校正", selection: $subtitleDrift) {
                        ForEach(SubtitleDriftCorrection.allCases, id: \.self) { Text($0.shortTitle).tag($0) }
                    }
                    .pickerStyle(.menu).padding(.horizontal).onChange(of: subtitleDrift) { _, option in engine.setSubtitleSpeed(option.factor) }
                }
            }
            .background(Color(white: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .environment(\.colorScheme, .dark)
        case nil:
            EmptyView()
        }
    }

    private func openPanel(_ kind: MobilePlayerPanelKind) { autoHideTask?.cancel(); activePanel = kind; chromeVisible = true }
    private func closePanel() { activePanel = nil; scheduleAutoHide() }

    // MARK: - Engine lifecycle & playback

    private func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        subtitleOffset = MobilePlayerSupport.loadSubtitleOffset(resumeKey: item.fingerprint.resumeKey)
        engine.onEndFile = { finished in handleEnd(finished: finished) }
        play(item)
    }

    private func handleEnd(finished: Bool) {
        if finished {
            guard !didFinishNaturally else { return }
            didFinishNaturally = true
            saveProgress(finished: true, positionOverride: 0)
            model.reportPlaybackStopped(currentItem, position: 0)
            Task { @MainActor in
                guard ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] != "0",
                      let next = await model.nextEpisodeItem(after: currentItem) else { return }
                onItemChange?(next)
            }
        } else {
            let pos = engine.position
            interruptedPosition = pos
            saveProgress(finished: false)
            isInterrupted = true
            chromeVisible = true
            autoHideTask?.cancel()
        }
    }

    private func play(_ playback: MobilePlaybackItem, resumeOverride: TimeInterval? = nil) {
        didFinishNaturally = false
        isInterrupted = false
        lastReportedAt = -100
        explicitSubtitleSelection = false
        var sidecars = playback.sidecarSubtitles.compactMap { track -> (String, URL, String?)? in
            guard let url = track.url else { return nil }
            return (track.displayName, url, track.language)
        }
        if let raw = ProcessInfo.processInfo.environment["OPENFUSE_TEST_MPV_SUB_INDEX"], let index = Int(raw), index > 0, index <= sidecars.count {
            sidecars = [sidecars[index - 1]]
        }
        engine.reopen(
            url: playback.url, headers: playback.httpHeaders,
            startAt: max(0, resumeOverride ?? initialResume ?? playback.resumePosition ?? 0),
            externalSubtitles: sidecars, isRemote: !playback.url.isFileURL
        )
        engine.setPlaybackSpeed(playbackRate)
        engine.setSubtitleSpeed(subtitleDrift.factor)
        restoreTracks(for: playback)
    }

    private func restoreTracks(for playback: MobilePlaybackItem) {
        trackRestoreTask?.cancel()
        let saved = model.playbackRecord(for: playback)
        trackRestoreTask = Task { @MainActor in
            var restoredAudio = false
            var restoredSubtitle = false
            var appliedTiming = false
            for _ in 0..<20 {
                if Task.isCancelled { return }
                if !restoredAudio, !engine.audioTracks.isEmpty {
                    if let raw = saved?.preferredAudioTrackID, raw.hasPrefix("mpv-audio:"), let id = Int64(raw.dropFirst("mpv-audio:".count)) {
                        if engine.audioTracks.contains(where: { $0.id == id }) { engine.selectAudio(id) }
                    }
                    restoredAudio = true
                }
                if !restoredSubtitle, !engine.subtitleTracks.isEmpty {
                    if let raw = envSubtitleOverride(playback: playback) {
                        applyEnvOrExplicit(raw)
                        restoredSubtitle = true
                    } else if let raw = saved?.preferredSubtitleTrackID {
                        if raw == "off" || raw == "mpv-sub:none" {
                            explicitSubtitleSelection = true
                            engine.selectSubtitle(nil)
                        } else if raw.hasPrefix("mpv-sub:"), let id = Int64(raw.dropFirst("mpv-sub:".count)),
                                  engine.subtitleTracks.contains(where: { $0.id == id }) {
                            engine.selectSubtitle(id)
                        }
                        restoredSubtitle = true
                    } else if let simplified = simplifiedSidecar(in: engine.subtitleTracks) {
                        engine.selectSubtitle(simplified.id)
                        restoredSubtitle = true
                    } else if playback.sidecarSubtitles.isEmpty {
                        restoredSubtitle = true
                    }
                }
                if !appliedTiming, engine.isReady, (engine.position > 0 || playback.resumePosition == nil) {
                    if subtitleOffset != 0 { engine.setSubtitleDelay(subtitleOffset) }
                    if subtitleDrift != .none { engine.setSubtitleSpeed(subtitleDrift.factor) }
                    appliedTiming = true
                }
                if restoredAudio && restoredSubtitle && appliedTiming { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func envSubtitleOverride(playback: MobilePlaybackItem) -> String? {
        let env = ProcessInfo.processInfo.environment
        if let raw = env["OPENFUSE_AUTOPLAY_SUBTITLE_INDEX"], let n = Int(raw) {
            if n == 0 { return "off" }
            if sidecarAtOffset(playback.sidecarSubtitles, n - 1) != nil {
                // Select after sidecars appear by matching index below in explicit branch.
                return "env-index:\(n - 1)"
            }
        }
        return nil
    }

    private func sidecarAtOffset(_ list: [SubtitleTrack], _ offset: Int) -> SubtitleTrack? {
        list.indices.contains(offset) ? list[offset] : nil
    }

    private func applyEnvOrExplicit(_ raw: String) {
        if raw == "off" { explicitSubtitleSelection = true; engine.selectSubtitle(nil) }
        else if raw.hasPrefix("env-index:"), let index = Int(raw.dropFirst("env-index:".count)) {
            let sidecars = engine.subtitleTracks.filter(\.external)
            if sidecars.indices.contains(index) { engine.selectSubtitle(sidecars[index].id) }
        }
    }

    private func simplifiedSidecar(in tracks: [MobileMPVTrack]) -> MobileMPVTrack? {
        func score(_ track: MobileMPVTrack) -> Int {
            guard track.external else { return 0 }
            let lang = (track.language ?? "").lowercased()
            let text = "\(track.title ?? "") \(track.displayName)"
            if lang.hasPrefix("zh-hans") || lang.hasPrefix("zh-cn") || text.contains("简体") || text.contains("简中") { return 3 }
            if lang == "zh" || lang.hasPrefix("zh") { return 2 }
            return 0
        }
        return tracks.filter { score($0) > 0 }.max { score($0) < score($1) }
    }

    private func retryInterrupted() {
        let target = interruptedPosition
        isInterrupted = false
        play(currentItem, resumeOverride: target)
        chromeVisible = true
        scheduleAutoHide()
    }

    private func togglePlayback() { engine.togglePause(); chromeVisible = true; scheduleAutoHide() }

    private func toggleJellyfinMode() {
        guard canToggleJellyfinMode, let workID = item.workID, let episodeID = item.episodeID,
              let episode = model.episodes(for: workID).first(where: { $0.id == episodeID }),
              let source = model.jellyfinSources.first(where: { $0.id == item.sourceID }) else { return }
        let itemID = episode.serverID ?? episode.remotePath ?? ""
        guard !itemID.isEmpty else { return }
        let position = engine.position
        saveProgress(finished: false)
        Task { @MainActor in
            var next = await model.jellyfinPlaybackItem(
                source: source, itemID: itemID, title: item.title, subtitle: item.subtitle,
                workID: workID, episodeID: episode.id, seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber,
                forceHLS: !item.isTranscoded
            )
            next?.resumePosition = position
            if let next { onItemChange?(next) }
        }
    }

    private func switchAdjacent(offset: Int) {
        guard let index = adjacentIndex, adjacentEpisodes.indices.contains(index + offset) else { return }
        let target = adjacentEpisodes[index + offset]
        Task { @MainActor in
            for version in target.versions {
                if let next = await model.playbackItem(for: version) { onItemChange?(next); return }
            }
        }
    }

    private func setSubtitleOffset(_ value: Double) {
        subtitleOffset = SubtitleOffsetText.normalized(value)
        MobilePlayerSupport.saveSubtitleOffset(subtitleOffset, resumeKey: item.fingerprint.resumeKey)
        engine.setSubtitleDelay(subtitleOffset)
    }

    private func updateSubtitleMargin(for size: CGSize) {
        let aspect = engine.videoAspect > 0 ? engine.videoAspect : 16.0 / 9.0
        let pictureHeight = min(size.height, size.width / aspect)
        let bottomBlackBar = max(0, (size.height - pictureHeight) / 2)
        let landscape = size.width > size.height
        let pictureBottom = size.height - bottomBlackBar
        // mpv `sub-pos` is the subtitle TOP offset from the top of the window.
        // Keep subtitle box above picture bottom and above the bottom control bar.
        let panelClearance: CGFloat = landscape ? 72 : 214
        let textHeight: CGFloat = 30
        let targetTopY = max(30, min(pictureBottom - (chromeVisible ? 50 : 40), size.height - panelClearance - textHeight))
        let percent = ((targetTopY / max(size.height, 1) * 100) * 2).rounded() / 2
        if abs(Double(percent) - lastSubtitleMargin) > 0.1 {
            lastSubtitleMargin = Double(percent)
            engine.setSubtitleBottomMargin(Double(percent))
        }
    }

    private func tick() {
        positionMirror = engine.position
        if engine.duration > 0, engine.position - lastReportedAt >= 10 {
            lastReportedAt = engine.position
            model.reportPlaybackProgress(currentItem, position: engine.position, isPaused: engine.isPaused)
        }
        if let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_PAUSE_AT"],
           let target = Double(raw), engine.position >= target, !engine.isPaused {
            engine.pause()
        }
        if lastViewSize.width > 0 { updateSubtitleMargin(for: lastViewSize) }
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

    private func closePlayer() {
        if ProcessInfo.processInfo.environment["OPENFUSE_DEVICE_VERIFY_CLOSE_AFTER"] != nil {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("close-test.log")
            if let fh = try? FileHandle(forWritingTo: url) { fh.seekToEndOfFile(); fh.write(Data("close\n".utf8)); try? fh.close() }
            else { try? Data("close\n".utf8).write(to: url) }
        }
        cleanup()
        if let onClose { onClose() } else { dismiss() }
    }

    private func cleanup() {
        guard !didCleanUp else { return }
        didCleanUp = true
        autoHideTask?.cancel()
        trackRestoreTask?.cancel()
        engine.onEndFile = nil
        engine.pause()
        saveProgress()
        model.reportPlaybackStopped(currentItem, position: engine.position)
        // Destroy asynchronously off MainActor when view leaves hierarchy.
        engine.shutdown()
    }

    private func savePreferences() { saveProgress(finished: false) }

    private func saveProgress(finished: Bool? = nil, positionOverride: TimeInterval? = nil) {
        guard engine.duration > 0, engine.duration.isFinite else { return }
        let position = positionOverride ?? engine.position
        guard position.isFinite else { return }
        let resolvedFinished = finished ?? (didFinishNaturally || ResumePolicy.isFinished(position: position, duration: engine.duration))
        model.recordProgress(
            item: currentItem, duration: engine.duration,
            position: resolvedFinished ? 0 : max(0, position), finished: resolvedFinished,
            audioTrackID: engine.selectedAudioID.map { "mpv-audio:\($0)" },
            subtitleTrackID: explicitSubtitleSelection && engine.selectedSubtitleID == nil ? "off" : engine.selectedSubtitleID.map { "mpv-sub:\($0)" }
        )
    }

    private func reportStartIfNeeded() {
        guard lastReportedAt < -50 else { return }
        lastReportedAt = engine.position
        model.reportPlaybackStart(currentItem, position: max(0, engine.position))
    }
}

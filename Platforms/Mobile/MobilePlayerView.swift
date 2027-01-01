import AVFoundation
import AVKit
import Combine
import CoreMedia
import OpenFuseData
import SwiftUI

struct MobilePlayerView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MobilePlaybackItem

    /// Routed item: switching to an MKV/other engine item swaps the root branch.
    @State private var currentItem: MobilePlaybackItem?

    @State private var player: AVPlayer?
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
    @State private var indicatedBitrate: Double = 0
    @State private var isLoading = true
    @State private var isBuffering = false
    @State private var isInterrupted = false
    @State private var interruptedPosition: TimeInterval = 0
    @State private var didFinishNaturally = false

    @State private var audioGroup: AVMediaSelectionGroup?
    @State private var subtitleGroup: AVMediaSelectionGroup?
    @State private var audioOptions: [AVMediaSelectionOption] = []
    @State private var subtitleOptions: [AVMediaSelectionOption] = []
    @State private var audioLabels: [String] = []
    @State private var subtitleLabels: [String] = []
    @State private var selectedAudioTrackID: String?
    @State private var selectedSubtitleTrackID: String?
    @State private var selectedAudioLabel = "默认音轨"
    @State private var selectedSubtitleLabel = "关闭"
    @State private var selectedSidecarIndex: Int?
    @State private var selectedEmbeddedIndex: Int?
    @State private var cues: [SubtitleCue] = []
    @State private var subtitleText = ""
    @State private var subtitleOffset: TimeInterval = 0

    @State private var chromeVisible = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?
    @State private var stopAfterTask: Task<Void, Never>?
    @State private var setupGeneration = 0
    @State private var lastAVItem: MobilePlaybackItem?
    @State private var scrubPosition: Double?
    @State private var playbackRate: Double = 1

    @State private var showingEpisodes = false
    @State private var showingSubtitleTiming = false
    @State private var showingPlaybackInfo = false
    @State private var didReportStart = false
    @State private var didPauseAtTarget = false
    @State private var seekError: String?
    @State private var errorText: String?
    @State private var lastReportedAt: TimeInterval = -100
    @State private var didSetup = false

    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    private var activeItem: MobilePlaybackItem { currentItem ?? item }
    private var sidecarTracks: [SubtitleTrack] { activeItem.sidecarSubtitles }
    private var pipSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    private var isAutoplayAcceptance: Bool {
        ProcessInfo.processInfo.arguments.contains("--autoplay-sample")
            || ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] == "1"
    }

    var body: some View {
        let playback = currentItem ?? item
        if playback.requiresMPV {
            MobileMPVPlayerView(item: playback, onItemChange: { next in
                currentItem = next
            })
            .environmentObject(model)
        } else {
            avPlayerBody
        }
    }

    private var avPlayerBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player {
                MobilePlayerLayerView(player: player) { layer in
                    if pipController == nil, pipSupported {
                        pipController = AVPictureInPictureController(playerLayer: layer)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { toggleChrome() }
            } else {
                ProgressView().tint(.white)
            }

            if chromeVisible {
                VStack {
                    topBar
                    Spacer()
                }
                VStack {
                    Spacer()
                    bottomPanel
                }
            }

            if !subtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(subtitleText)
                        .font(.system(size: 20, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 24)
                        .padding(.bottom, chromeVisible ? 210 : 70)
                }
                .allowsHitTesting(false)
            }

            if (isLoading || isBuffering) && !isInterrupted {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        ProgressView().tint(.white).scaleEffect(0.85)
                        Text(isLoading ? "正在加载…" : "正在缓冲…")
                            .font(.caption)
                        Text(bitrateSummary)
                            .font(.caption2.monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(.bottom, chromeVisible ? 230 : 36)
                }
                .allowsHitTesting(false)
            }

            if isInterrupted {
                VStack(spacing: 10) {
                    Text("连接中断")
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let errorText {
                        Text(errorText)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                    }
                    Button("重试") { retryPlayback() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(20)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
            } else if let errorText {
                VStack {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(10)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                }
                .padding(.top, 90)
            }

            if let seekError {
                VStack {
                    Text(seekError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                }
                .padding(.top, 120)
            }
        }
        .onAppear {
            model.isPlayerPresented = true
            if !didSetup {
                didSetup = true
                setupPlayer()
            }
            scheduleAutoHide()
        }
        .onDisappear {
            saveProgress()
            model.reportPlaybackStopped(lastAVItem ?? activeItem, position: lastPosition)
            model.isPlayerPresented = false
            autoHideTask?.cancel()
            loadTask?.cancel()
            stopAfterTask?.cancel()
            teardownPlayer()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveProgress() }
        }
        .onReceive(ticker) { _ in tick() }
        .sheet(isPresented: $showingEpisodes) {
            MobileEpisodeListSheet(currentItem: activeItem) { version in
                Task { @MainActor in
                    if let next = await model.playbackItem(for: version) {
                        switchToItem(next)
                    }
                }
            }
            .environmentObject(model)
        }
        .sheet(isPresented: $showingSubtitleTiming) {
            NavigationStack {
                ScrollView {
                    MobileSubtitleOffsetSection(offset: $subtitleOffset) { value in
                        setSubtitleOffset(value)
                    }
                }
                .navigationTitle("字幕同步")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingSubtitleTiming = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingPlaybackInfo) {
            NavigationStack {
                List {
                    Section("播放") {
                        LabeledContent("标题", value: activeItem.title)
                        if let subtitle = activeItem.subtitle {
                            LabeledContent("集数", value: subtitle)
                        }
                        if let version = activeItem.versionLabel {
                            LabeledContent("版本", value: version)
                        }
                        LabeledContent("来源", value: activeItem.sourceKind)
                        LabeledContent("位置", value: "\(MobilePlayerSupport.timecode(currentTime)) / \(MobilePlayerSupport.timecode(duration))")
                    }
                    Section("网络与缓冲") {
                        LabeledContent("Observed 码率", value: formatBitrate(observedBitrate))
                        LabeledContent("Indicated 码率", value: formatBitrate(indicatedBitrate))
                        LabeledContent("已加载时长", value: String(format: "%.1f 秒", loadedSeconds))
                        LabeledContent("状态", value: isInterrupted ? "连接中断" : (isBuffering ? "缓冲中" : (isLoading ? "加载中" : "播放就绪")))
                    }
                    Section("轨道") {
                        LabeledContent("音轨", value: selectedAudioLabel)
                        LabeledContent("字幕", value: selectedSubtitleLabel)
                    }
                }
                .navigationTitle("播放信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingPlaybackInfo = false }
                    }
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                saveProgress(finished: false)
                model.reportPlaybackStopped(activeItem, position: lastPosition)
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .padding(10)
                    .background(.black.opacity(0.55), in: Circle())
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(activeItem.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                let info = [activeItem.subtitle, activeItem.versionLabel]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !info.isEmpty {
                    Text(info)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                if pipController?.isPictureInPictureActive == true {
                    pipController?.stopPictureInPicture()
                } else {
                    pipController?.startPictureInPicture()
                }
            } label: {
                Image(systemName: "pip.enter")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
            }
            .disabled(!pipSupported || pipController == nil)
            .opacity(pipSupported ? 1 : 0.4)

            MobileAirPlayButton()
                .frame(width: 30, height: 30)

            Button { showingPlaybackInfo = true } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.45))
    }

    private var adjacentEpisodes: [MergedLibraryEpisode] {
        model.adjacentEpisodeItems(for: activeItem)
    }

    private var adjacentIndex: Int? {
        adjacentEpisodes.firstIndex {
            $0.seasonNumber == activeItem.seasonNumber && $0.episodeNumber == activeItem.episodeNumber
        }
    }

    private var hasPreviousEpisode: Bool {
        guard let index = adjacentIndex, index > 0 else { return false }
        return !adjacentEpisodes[index - 1].versions.isEmpty
    }

    private var hasNextEpisode: Bool {
        guard let index = adjacentIndex, index + 1 < adjacentEpisodes.count else { return false }
        return !adjacentEpisodes[index + 1].versions.isEmpty
    }

    private var canToggleJellyfinMode: Bool {
        activeItem.sourceKind == "jellyfin"
            && activeItem.workID != nil && activeItem.episodeID != nil
    }

    private var bitrateSummary: String {
        if observedBitrate > 0 { return formatBitrate(observedBitrate) }
        if indicatedBitrate > 0 { return "指示 \(formatBitrate(indicatedBitrate))" }
        return "已加载 \(String(format: "%.0f", loadedSeconds))s"
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(MobilePlayerSupport.timecode(scrubPosition ?? currentTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                Slider(
                    value: Binding(
                        get: { scrubPosition ?? min(currentTime, max(duration, 0.1)) },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0...max(duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition {
                            player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
                            currentTime = target
                            lastPosition = target
                            scrubPosition = nil
                        }
                        scheduleAutoHide()
                    }
                )
                .tint(.white)
                Text(MobilePlayerSupport.timecode(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }

            HStack(spacing: 24) {
                Button { switchAdjacent(offset: -1) } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 20))
                }
                .disabled(!hasPreviousEpisode)
                Button { seekBy(-10) } label: {
                    Image(systemName: "gobackward.10").font(.system(size: 24))
                }
                Button { togglePlayback() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .frame(width: 58, height: 58)
                        .background(.white, in: Circle())
                        .foregroundStyle(.black)
                }
                Button { seekBy(10) } label: {
                    Image(systemName: "goforward.10").font(.system(size: 24))
                }
                Button { switchAdjacent(offset: 1) } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 20))
                }
                .disabled(!hasNextEpisode)
            }
            .foregroundStyle(.white)
            .opacity((player == nil || isInterrupted) ? 0.5 : 1)

            HStack(spacing: 10) {
                Text("音轨：\(selectedAudioLabel) · 字幕：\(selectedSubtitleLabel)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                Spacer()
                if chromeVisible, observedBitrate > 0 || loadedSeconds > 0 {
                    Text(bitrateSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    Button { showingEpisodes = true } label: {
                        Label("剧集", systemImage: "list.bullet")
                    }
                    if !audioOptions.isEmpty {
                        Menu {
                            ForEach(audioOptions.indices, id: \.self) { index in
                                Button {
                                    selectAudio(index)
                                } label: {
                                    if selectedAudioTrackID == "audio:\(index)" {
                                        Label(audioLabels[index], systemImage: "checkmark")
                                    } else {
                                        Text(audioLabels[index])
                                    }
                                }
                            }
                        } label: {
                            Label("音轨", systemImage: "waveform")
                        }
                    }
                    if !subtitleOptions.isEmpty || !sidecarTracks.isEmpty {
                        Menu {
                            Button("关闭字幕") { selectSubtitle(nil) }
                            if !subtitleOptions.isEmpty {
                                Section("内嵌字幕") {
                                    ForEach(subtitleOptions.indices, id: \.self) { index in
                                        Button {
                                            selectSubtitle(index)
                                        } label: {
                                            if selectedSubtitleTrackID == "sub-embedded:\(index)" {
                                                Label(subtitleLabels[index], systemImage: "checkmark")
                                            } else {
                                                Text(subtitleLabels[index])
                                            }
                                        }
                                    }
                                }
                            }
                            if !sidecarTracks.isEmpty {
                                Section("外挂字幕") {
                                    ForEach(sidecarTracks.indices, id: \.self) { index in
                                        Button {
                                            selectSidecar(index)
                                        } label: {
                                            if selectedSidecarIndex == index {
                                                Label(sidecarTracks[index].displayName, systemImage: "checkmark")
                                            } else {
                                                Text(sidecarTracks[index].displayName)
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("字幕", systemImage: "captions.bubble")
                        }
                    }
                    Menu {
                        ForEach(MobilePlayerSupport.playbackRates, id: \.self) { rate in
                            Button(MobilePlayerSupport.speedText(rate)) { setPlaybackRate(rate) }
                        }
                    } label: {
                        Label(MobilePlayerSupport.speedText(playbackRate), systemImage: "speedometer")
                    }
                    if canToggleJellyfinMode {
                        Button { toggleJellyfinMode() } label: {
                            Label(activeItem.isTranscoded ? "转码" : "直连", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    Button { showingSubtitleTiming = true } label: {
                        Label("字幕同步", systemImage: "captions.bubble.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .environment(\.colorScheme, .dark)
    }

    private var isPlaying: Bool {
        guard let player else { return false }
        return player.rate != 0 || player.timeControlStatus == .playing
    }

    private func toggleChrome() {
        chromeVisible.toggle()
        if chromeVisible { scheduleAutoHide() } else { autoHideTask?.cancel() }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard chromeVisible, !isAutoplayAcceptance, !isInterrupted else { return }
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if let player, player.rate != 0, scrubPosition == nil, !isInterrupted {
                chromeVisible = false
            }
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if player.rate != 0 {
            player.pause()
            autoHideTask?.cancel()
        } else {
            playPlayback()
            scheduleAutoHide()
        }
    }

    private func playPlayback() {
        guard let player else { return }
        player.play()
        player.rate = Float(playbackRate)
        startReportingIfNeeded(player)
        scheduleAutoHide()
    }

    private func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        if let player, isPlaying {
            player.rate = Float(rate)
        }
        scheduleAutoHide()
    }

    private func seekBy(_ delta: TimeInterval) {
        guard let player else { return }
        let time = player.currentTime().seconds
        let target = max(0, (time.isFinite ? time : lastPosition) + delta)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        currentTime = target
        lastPosition = target
        scheduleAutoHide()
    }

    private func startReportingIfNeeded(_ player: AVPlayer) {
        guard !didReportStart else { return }
        didReportStart = true
        model.reportPlaybackStart(activeItem, position: max(0, player.currentTime().seconds))
    }

    private func configureTracks(
        _ player: AVPlayer,
        audioGroup: AVMediaSelectionGroup?,
        subtitleGroup: AVMediaSelectionGroup?,
        audioTracks: [AVAssetTrack],
        restorePreferences: Bool
    ) {
        self.audioGroup = audioGroup
        self.subtitleGroup = subtitleGroup
        audioOptions = audioGroup?.options ?? []
        // Embedded options stay visible even when sidecars exist.
        subtitleOptions = (subtitleGroup?.options ?? []).filter {
            !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        }
        audioLabels = audioOptions.enumerated().map { index, option in
            let codec = audioTracks.indices.contains(index) ? Self.audioCodec(audioTracks[index]) : option.displayName
            return "音轨 \(index + 1) · \(codec)"
        }
        if audioLabels.count == 1, let server = activeItem.serverAudioLabel {
            audioLabels[0] = "音轨 1 · \(server)"
        }
        subtitleLabels = subtitleOptions.enumerated().map { index, option in
            if subtitleOptions.count == 2 { return index == 0 ? "简体中文" : "繁體中文" }
            return option.displayName
        }
        if subtitleLabels.count == 1, let server = activeItem.serverSubtitleLabel,
           sidecarTracks.isEmpty {
            subtitleLabels[0] = server
        }

        if restorePreferences {
            let record = model.playbackRecord(for: activeItem)
            if !restoreAudioPreference(record?.preferredAudioTrackID, player: player) {
                if let group = audioGroup,
                   let selected = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group),
                   let index = audioOptions.firstIndex(of: selected), audioLabels.indices.contains(index) {
                    selectedAudioTrackID = "audio:\(index)"
                    selectedAudioLabel = audioLabels[index]
                } else if !audioLabels.isEmpty {
                    selectedAudioTrackID = "audio:0"
                    selectedAudioLabel = audioLabels[0]
                }
            }
            if !restoreSubtitlePreference(record?.preferredSubtitleTrackID, player: player) {
                restoreDefaultSubtitle(player)
            }
            applyEnvironmentTrackOverrides()
        } else {
            if let index = selectedAudioIndex(from: "audio:"), audioLabels.indices.contains(index) {
                selectedAudioLabel = audioLabels[index]
            } else if let group = audioGroup,
                      let selected = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group),
                      let index = audioOptions.firstIndex(of: selected), audioLabels.indices.contains(index) {
                selectedAudioTrackID = "audio:\(index)"
                selectedAudioLabel = audioLabels[index]
            }
            if let selectedSidecarIndex, sidecarTracks.indices.contains(selectedSidecarIndex) {
                selectedSubtitleLabel = sidecarTracks[selectedSidecarIndex].displayName
            } else if let selectedEmbeddedIndex, subtitleLabels.indices.contains(selectedEmbeddedIndex) {
                selectedSubtitleLabel = subtitleLabels[selectedEmbeddedIndex]
            }
        }
    }

    private func selectedAudioIndex(from prefix: String) -> Int? {
        guard let id = selectedAudioTrackID, id.hasPrefix(prefix) else { return nil }
        return Int(id.dropFirst(prefix.count))
    }

    private func restoreAudioPreference(_ raw: String?, player: AVPlayer) -> Bool {
        guard let raw else { return false }
        if raw.hasPrefix("audio:"), let index = Int(raw.dropFirst(6)),
           audioOptions.indices.contains(index) {
            selectAudio(index, persist: false)
            return true
        }
        if let index = audioLabels.firstIndex(of: raw) ?? audioOptions.firstIndex(where: { $0.displayName == raw }) {
            selectAudio(index, persist: false)
            return true
        }
        return false
    }

    private func restoreSubtitlePreference(_ raw: String?, player: AVPlayer) -> Bool {
        guard let raw else { return false }
        if raw == "sub-off" || raw == "off" {
            selectSubtitle(nil, persist: false)
            return true
        }
        if raw.hasPrefix("sub-sidecar:") {
            let id = String(raw.dropFirst("sub-sidecar:".count))
            if let index = sidecarTracks.firstIndex(where: { $0.id == id }) {
                selectSidecar(index, persist: false)
                return true
            }
        }
        if raw.hasPrefix("sub-embedded:"), let index = Int(raw.dropFirst("sub-embedded:".count)),
           subtitleOptions.indices.contains(index) {
            selectSubtitle(index, persist: false)
            return true
        }
        if let index = sidecarTracks.firstIndex(where: { $0.displayName == raw }) {
            selectSidecar(index, persist: false)
            return true
        }
        if let index = subtitleLabels.firstIndex(of: raw) {
            selectSubtitle(index, persist: false)
            return true
        }
        return false
    }

    private func restoreDefaultSubtitle(_ player: AVPlayer) {
        // 简体 sidecar first when there is no saved preference.
        let simplified = sidecarTracks.firstIndex { track in
            let language = (track.language ?? "").lowercased()
            return language.hasPrefix("zh-hans") || language.hasPrefix("zh-cn") || track.displayName.contains("简体")
        } ?? sidecarTracks.firstIndex { track in
            (track.language ?? "").lowercased().hasPrefix("zh")
        }
        if let simplified {
            selectSidecar(simplified, persist: false)
        } else if let group = subtitleGroup,
                  let selected = player.currentItem?.currentMediaSelection.selectedMediaOption(in: group),
                  let index = subtitleOptions.firstIndex(of: selected), subtitleLabels.indices.contains(index) {
            selectedEmbeddedIndex = index
            selectedSubtitleLabel = subtitleLabels[index]
            selectedSubtitleTrackID = "sub-embedded:\(index)"
        } else {
            selectSubtitle(nil, persist: false)
        }
    }

    private func applyEnvironmentTrackOverrides() {
        let env = ProcessInfo.processInfo.environment
        if let raw = env["OPENFUSE_AUTOPLAY_AUDIO_INDEX"], let number = Int(raw), number > 0,
           audioOptions.indices.contains(number - 1) {
            selectAudio(number - 1, persist: false)
        }
        if let raw = env["OPENFUSE_AUTOPLAY_SUBTITLE_INDEX"], let number = Int(raw) {
            if number == 0 {
                selectSubtitle(nil, persist: false)
            } else if !sidecarTracks.isEmpty, sidecarTracks.indices.contains(number - 1) {
                selectSidecar(number - 1, persist: false)
            } else {
                selectSubtitle(number - 1, persist: false)
            }
        }
    }

    private func selectAudio(_ index: Int, persist: Bool = true) {
        guard let player, let group = audioGroup, audioOptions.indices.contains(index) else { return }
        player.currentItem?.select(audioOptions[index], in: group)
        selectedAudioLabel = audioLabels.indices.contains(index) ? audioLabels[index] : audioOptions[index].displayName
        selectedAudioTrackID = "audio:\(index)"
        if persist { saveProgress(finished: false) }
    }

    private func selectSidecar(_ index: Int?, persist: Bool = true) {
        guard let player else { return }
        if let index, sidecarTracks.indices.contains(index) {
            if let group = subtitleGroup { player.currentItem?.select(nil, in: group) }
            selectedEmbeddedIndex = nil
            selectedSidecarIndex = index
            selectedSubtitleLabel = sidecarTracks[index].displayName
            selectedSubtitleTrackID = "sub-sidecar:\(sidecarTracks[index].id)"
            if let url = sidecarTracks[index].url {
                cues = (try? SubtitleParser.parse(url: url)) ?? []
            } else {
                cues = []
            }
        } else {
            selectSubtitle(nil, persist: persist)
            return
        }
        subtitleText = ""
        if persist { saveProgress(finished: false) }
    }

    private func selectSubtitle(_ index: Int?, persist: Bool = true) {
        guard let player else { return }
        selectedSidecarIndex = nil
        cues = []
        subtitleText = ""
        if let index, subtitleOptions.indices.contains(index), let group = subtitleGroup {
            player.currentItem?.select(subtitleOptions[index], in: group)
            selectedEmbeddedIndex = index
            selectedSubtitleLabel = subtitleLabels.indices.contains(index) ? subtitleLabels[index] : subtitleOptions[index].displayName
            selectedSubtitleTrackID = "sub-embedded:\(index)"
        } else {
            if let group = subtitleGroup { player.currentItem?.select(nil, in: group) }
            selectedEmbeddedIndex = nil
            selectedSubtitleLabel = "关闭"
            selectedSubtitleTrackID = nil
        }
        if persist { saveProgress(finished: false) }
    }

    private static func audioCodec(_ track: AVAssetTrack) -> String {
        guard let description = track.formatDescriptions.first else { return "音频" }
        let format = description as! CMFormatDescription
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kAudioFormatEnhancedAC3: return "E-AC-3 5.1"
        case kAudioFormatMPEG4AAC: return "AAC 立体声"
        case kAudioFormatAC3: return "AC-3"
        default: return "音频"
        }
    }

    private func setupPlayer(resumeOverride: TimeInterval? = nil) {
        teardownPlayer()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            errorText = "音频会话失败：\(error.localizedDescription)"
        }

        let playback = activeItem
        lastAVItem = playback
        didFinishNaturally = false
        isInterrupted = false
        didReportStart = false
        lastReportedAt = -100
        didPauseAtTarget = false
        lastPosition = 0
        currentTime = 0
        duration = 0
        loadedSeconds = 0
        observedBitrate = 0
        indicatedBitrate = 0
        isLoading = true
        isBuffering = true
        errorText = nil
        seekError = nil
        cues = []
        subtitleText = ""
        selectedSidecarIndex = nil
        selectedEmbeddedIndex = nil
        selectedSubtitleTrackID = nil
        subtitleOffset = MobilePlayerSupport.loadSubtitleOffset(resumeKey: playback.fingerprint.resumeKey)

        let (newPlayer, loader) = model.makePlayer(for: playback)
        self.player = newPlayer
        self.resourceLoader = loader
        newPlayer.appliesMediaSelectionCriteriaAutomatically = false

        if let item = newPlayer.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { _ in
                self.handlePlaybackEnded(player: newPlayer)
            }
            failedObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { _ in
                self.handleStreamInterrupted(player: newPlayer)
            }
        }

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main
        ) { time in
            let seconds = time.seconds
            guard seconds.isFinite else { return }
            self.lastPosition = max(0, seconds)
            self.currentTime = max(0, seconds)
            if let itemDuration = newPlayer.currentItem?.duration.seconds,
               itemDuration.isFinite, itemDuration > 0 {
                self.duration = itemDuration
            }
        }

        let generation = setupGeneration
        loadTask = Task { @MainActor in
            let asset = newPlayer.currentItem?.asset ?? AVURLAsset(url: playback.url)
            let loadedTime = try? await asset.load(.duration)
            let loadedAudioGroup = try? await asset.loadMediaSelectionGroup(for: .audible)
            let loadedSubtitleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)
            let loadedAudioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard !Task.isCancelled, self.setupGeneration == generation, self.player === newPlayer else { return }
            if let loadedDuration = loadedTime?.seconds, loadedDuration.isFinite, loadedDuration > 0 {
                self.duration = loadedDuration
            }
            self.configureTracks(
                newPlayer, audioGroup: loadedAudioGroup, subtitleGroup: loadedSubtitleGroup,
                audioTracks: loadedAudioTracks, restorePreferences: true
            )
            await self.waitUntilReady(newPlayer)
            guard !Task.isCancelled, self.setupGeneration == generation, self.player === newPlayer else { return }
            self.isLoading = newPlayer.currentItem?.status != .readyToPlay
            self.configureTracks(
                newPlayer, audioGroup: loadedAudioGroup, subtitleGroup: loadedSubtitleGroup,
                audioTracks: loadedAudioTracks, restorePreferences: false
            )

            if let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_SEEK"],
               let seconds = Double(raw) {
                newPlayer.pause()
                let finished = await self.preciseSeek(newPlayer, to: seconds)
                self.seekError = finished ? nil : "精确 seek 未完成"
                try? await Task.sleep(nanoseconds: 300_000_000)
                if ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_PAUSE"] == "1" {
                    newPlayer.pause()
                } else {
                    self.playPlayback()
                }
            } else {
                if let resume = resumeOverride ?? playback.resumePosition, resume > 0 {
                    _ = await self.preciseSeek(newPlayer, to: resume)
                }
                guard self.setupGeneration == generation, self.player === newPlayer else { return }
                self.playPlayback()
            }
            self.scheduleAutoHide()

            if let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_STOP_AFTER"],
               let seconds = Double(raw), seconds > 0 {
                self.stopAfterTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    guard !Task.isCancelled, self.setupGeneration == generation else { return }
                    self.saveProgress(finished: false)
                    self.dismiss()
                }
            }
        }
    }

    private func teardownPlayer() {
        setupGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        stopAfterTask?.cancel()
        stopAfterTask = nil
        if let token = endObserver { NotificationCenter.default.removeObserver(token) }
        endObserver = nil
        if let token = failedObserver { NotificationCenter.default.removeObserver(token) }
        failedObserver = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        pipController?.stopPictureInPicture()
        pipController = nil
        player?.pause()
        player = nil
        resourceLoader = nil
    }

    private func handlePlaybackEnded(player endedPlayer: AVPlayer) {
        guard player === endedPlayer, !didFinishNaturally else { return }
        didFinishNaturally = true
        isBuffering = false
        isLoading = false
        let playback = activeItem
        let currentDuration = duration > 0 ? duration : (endedPlayer.currentItem?.duration.seconds ?? 0)
        if currentDuration.isFinite, currentDuration > 0 {
            model.recordProgress(
                item: playback, duration: currentDuration, position: 0, finished: true,
                audioTrackID: selectedAudioTrackID, subtitleTrackID: selectedSubtitleTrackID
            )
        }
        model.reportPlaybackStopped(playback, position: 0)
        Task { @MainActor in
            guard let next = await model.nextEpisodeItem(after: playback) else { return }
            switchToItem(next, saveCurrent: false)
        }
    }

    private func handleStreamInterrupted(player failedPlayer: AVPlayer) {
        guard player === failedPlayer, !isInterrupted, !didFinishNaturally else { return }
        saveProgress(finished: false)
        let position = failedPlayer.currentTime().seconds
        interruptedPosition = position.isFinite ? max(0, position) : lastPosition
        isInterrupted = true
        isLoading = false
        isBuffering = false
        if let error = failedPlayer.currentItem?.error?.localizedDescription {
            errorText = error
        }
        failedPlayer.pause()
        chromeVisible = true
        autoHideTask?.cancel()
        model.reportPlaybackProgress(activeItem, position: interruptedPosition, isPaused: true)
    }

    private func retryPlayback() {
        let target = interruptedPosition
        saveProgress(finished: false)
        setupPlayer(resumeOverride: target)
        chromeVisible = true
        scheduleAutoHide()
    }

    private func preciseSeek(_ player: AVPlayer, to seconds: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            player.seek(
                to: CMTime(seconds: seconds, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { finished in
                continuation.resume(returning: finished)
            }
        }
    }

    private func waitUntilReady(_ player: AVPlayer) async {
        for _ in 0..<40 {
            if Task.isCancelled { return }
            if player.currentItem?.status == .readyToPlay { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func switchAdjacent(offset: Int) {
        guard let index = adjacentIndex else { return }
        let target = index + offset
        guard adjacentEpisodes.indices.contains(target) else { return }
        Task { @MainActor in
            for version in adjacentEpisodes[target].versions {
                if let next = await model.playbackItem(for: version) {
                    switchToItem(next)
                    return
                }
            }
        }
    }

    private func switchToItem(_ next: MobilePlaybackItem, saveCurrent: Bool = true) {
        let old = activeItem
        if saveCurrent {
            saveProgress(finished: false)
            model.reportPlaybackStopped(old, position: lastPosition)
        }
        currentItem = next
        if next.requiresMPV {
            // Root branch flips to MobileMPVPlayerView; release AVPlayer now so
            // its onDisappear cannot write progress over the old/new item.
            teardownPlayer()
            return
        }
        setupPlayer()
        chromeVisible = true
        scheduleAutoHide()
    }

    private func toggleJellyfinMode() {
        let current = activeItem
        guard let workID = current.workID, let episodeID = current.episodeID else { return }
        Task { @MainActor in
            guard let episode = model.episodes(for: workID).first(where: { $0.id == episodeID }),
                  let source = model.jellyfinSources.first(where: { $0.id == current.sourceID }) else { return }
            let itemID = episode.serverID ?? episode.remotePath ?? ""
            guard !itemID.isEmpty,
                  let next = await model.jellyfinPlaybackItem(
                      source: source, itemID: itemID, title: current.title,
                      subtitle: current.subtitle, workID: workID, episodeID: episode.id,
                      seasonNumber: current.seasonNumber, episodeNumber: current.episodeNumber,
                      forceHLS: !current.isTranscoded
                  ) else { return }
            switchToItem(next)
        }
    }

    private func setSubtitleOffset(_ value: Double) {
        subtitleOffset = SubtitleOffsetText.normalized(value)
        MobilePlayerSupport.saveSubtitleOffset(subtitleOffset, resumeKey: activeItem.fingerprint.resumeKey)
        tick()
    }

    private func tick() {
        guard let player else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let position = max(0, time)
        currentTime = position
        if let itemDuration = player.currentItem?.duration.seconds,
           itemDuration.isFinite, itemDuration > 0 {
            duration = itemDuration
        }
        let status = player.currentItem?.status ?? .unknown
        if status == .readyToPlay { isLoading = false }
        isBuffering = !isInterrupted && !didFinishNaturally
            && (player.timeControlStatus == .waitingToPlayAtSpecifiedRate || status != .readyToPlay)

        if let event = player.currentItem?.accessLog()?.events.last {
            observedBitrate = event.observedBitrate
            indicatedBitrate = event.indicatedBitrate
        }
        if let ranges = player.currentItem?.loadedTimeRanges {
            loadedSeconds = ranges.reduce(0) { total, value in
                let seconds = value.timeRangeValue.duration.seconds
                return total + (seconds.isFinite ? max(0, seconds) : 0)
            }
        }

        if status == .failed, !isInterrupted {
            handleStreamInterrupted(player: player)
        }
        if !didFinishNaturally, abs(position - lastReportedAt) >= 10 {
            lastReportedAt = position
            model.reportPlaybackProgress(activeItem, position: position, isPaused: player.rate == 0)
        }
        // sub-delay convention: positive means subtitles appear later.
        let cueTime = position - subtitleOffset
        if let cue = cues.first(where: { cueTime >= $0.start && cueTime < $0.end }) {
            subtitleText = cue.text
        } else if !cues.isEmpty {
            subtitleText = ""
        }
        if !didPauseAtTarget,
           let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_PAUSE_AT"],
           let target = Double(raw), position >= target {
            didPauseAtTarget = true
            player.pause()
            saveProgress(finished: false)
        }
    }

    private func formatBitrate(_ bps: Double) -> String {
        guard bps.isFinite, bps > 0 else { return "--" }
        if bps >= 1_000_000 { return String(format: "%.2f Mbps", bps / 1_000_000) }
        return String(format: "%.0f Kbps", bps / 1_000)
    }

    private func saveProgress(finished: Bool? = nil) {
        guard let player else { return }
        if didFinishNaturally && finished != true { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let currentDuration = duration > 0 ? duration : (player.currentItem?.duration.seconds ?? 0)
        guard currentDuration.isFinite, currentDuration > 0 else { return }
        let resolvedFinished = finished ?? ResumePolicy.isFinished(position: position, duration: currentDuration)
        model.recordProgress(
            item: activeItem,
            duration: currentDuration,
            position: resolvedFinished ? 0 : position,
            finished: resolvedFinished,
            audioTrackID: selectedAudioTrackID,
            subtitleTrackID: selectedSubtitleTrackID
        )
    }
}

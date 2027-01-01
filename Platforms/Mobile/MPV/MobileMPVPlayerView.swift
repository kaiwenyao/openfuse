import Combine
import OpenFuseData
import SwiftUI

/// Player for sources AVPlayer cannot open (WebDAV MKV). Video and ASS
/// subtitles are rendered by libmpv, so styling, fonts and 简/繁 tracks behave
/// like the Mac player.
struct MobileMPVPlayerView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let item: MobilePlaybackItem
    /// Lets the parent router move HLS/direct switches into an AVPlayer when
    /// the new item no longer requires MPV.
    var onItemChange: ((MobilePlaybackItem) -> Void)? = nil

    @StateObject private var engine = MobileMPVEngine()
    @State private var activeItem: MobilePlaybackItem?
    @State private var didStart = false
    @State private var chromeVisible = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var trackRestoreTask: Task<Void, Never>?
    @State private var showingEpisodes = false
    @State private var showingTiming = false
    @State private var scrubPosition: Double?
    @State private var subtitleOffset: Double = 0
    @State private var subtitleDrift: SubtitleDriftCorrection = .none
    @State private var playbackRate: Double = 1
    @State private var explicitSubtitleSelection = false
    @State private var isInterrupted = false
    @State private var didFinishNaturally = false
    @State private var interruptedPosition: TimeInterval = 0
    @State private var didReportStart = false
    @State private var lastReportedAt: TimeInterval = -100

    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var currentItem: MobilePlaybackItem { activeItem ?? item }

    private var isAutoplayAcceptance: Bool {
        ProcessInfo.processInfo.arguments.contains("--autoplay-sample")
            || ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] == "1"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MobileMPVSurface(engine: engine)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { toggleChrome() }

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

            if (!engine.isReady || engine.isBuffering) && !didFinishNaturally && !isInterrupted {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text(engine.isReady ? "正在缓冲" : "正在打开…")
                        .font(.caption)
                        .foregroundStyle(.white)
                    if engine.cacheSpeed > 0 {
                        Text(MobilePlayerSupport.byteRateText(engine.cacheSpeed))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(14)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
            }

            if isInterrupted {
                VStack(spacing: 10) {
                    Text("连接中断")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Button("重试") { retryInterrupted() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(20)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
            }

            if let errorText = engine.errorText, !isInterrupted {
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
        }
        .onAppear(perform: startIfNeeded)
        .task {
            guard let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_STOP_AFTER"],
                  let seconds = Double(raw), seconds > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            save()
            dismiss()
        }
        .onDisappear {
            autoHideTask?.cancel()
            trackRestoreTask?.cancel()
            save()
            model.reportPlaybackStopped(currentItem, position: engine.position)
            model.isPlayerPresented = false
            engine.onEndFile = nil
            engine.pause()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { save() }
        }
        .onChange(of: engine.isReady) { _, ready in
            if ready { reportStartIfNeeded() }
        }
        .onReceive(ticker) { _ in
            if engine.duration > 0, engine.position - lastReportedAt >= 10 {
                lastReportedAt = engine.position
                model.reportPlaybackProgress(currentItem, position: engine.position, isPaused: engine.isPaused)
            }
            if let raw = ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY_PAUSE_AT"],
               let target = Double(raw), engine.position >= target, !engine.isPaused {
                engine.pause()
                save()
            }
        }
        .sheet(isPresented: $showingEpisodes) {
            MobileEpisodeListSheet(currentItem: currentItem) { version in
                Task { @MainActor in
                    if let next = await model.playbackItem(for: version) {
                        switchToItem(next)
                    }
                }
            }
            .environmentObject(model)
        }
        .sheet(isPresented: $showingTiming) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        MobileSubtitleOffsetSection(offset: $subtitleOffset) { value in
                            setSubtitleOffset(value)
                        }
                        Divider().padding(.horizontal)
                        Picker("帧率漂移校正", selection: Binding(
                            get: { subtitleDrift },
                            set: { value in
                                subtitleDrift = value
                                engine.setSubtitleSpeed(value.factor)
                            }
                        )) {
                            ForEach(SubtitleDriftCorrection.allCases, id: \.self) { option in
                                Text(option.shortTitle).tag(option)
                            }
                        }
                        .pickerStyle(.inline)
                        .padding(.horizontal)
                    }
                }
                .navigationTitle("字幕同步")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showingTiming = false }
                    }
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                save()
                model.reportPlaybackStopped(currentItem, position: engine.position)
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .padding(10)
                    .background(.black.opacity(0.55), in: Circle())
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(currentItem.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                let info = [currentItem.subtitle, currentItem.versionLabel].compactMap { $0 }.joined(separator: " · ")
                if !info.isEmpty {
                    Text(info)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.45))
    }

    private var subtitleLine: String {
        let name = engine.subtitleTracks.first(where: { $0.id == engine.selectedSubtitleID })?.displayName ?? "关闭字幕"
        let audio = engine.audioTracks.first(where: { $0.id == engine.selectedAudioID })?.displayName ?? "音轨"
        return "\(audio) · \(name)"
    }

    private var adjacentEpisodes: [MergedLibraryEpisode] {
        model.adjacentEpisodeItems(for: currentItem)
    }

    private var adjacentIndex: Int? {
        let current = currentItem
        return adjacentEpisodes.firstIndex {
            $0.seasonNumber == current.seasonNumber && $0.episodeNumber == current.episodeNumber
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
        currentItem.sourceKind == "jellyfin"
            && currentItem.workID != nil && currentItem.episodeID != nil
    }

    @ViewBuilder private var bottomPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(MobilePlayerSupport.timecode(scrubPosition ?? engine.position))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Slider(
                    value: Binding(
                        get: { scrubPosition ?? (engine.duration > 0 ? min(engine.position, engine.duration) : 0) },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0...max(engine.duration, 0.1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubPosition {
                            engine.seek(to: target)
                            scrubPosition = nil
                        }
                        scheduleAutoHide()
                    }
                )
                .tint(.white)
                Text(MobilePlayerSupport.timecode(engine.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }

            HStack(spacing: 24) {
                Button { switchAdjacent(offset: -1) } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 20))
                }
                .disabled(!hasPreviousEpisode)
                Button { engine.seek(to: max(0, engine.position - 10)) } label: {
                    Image(systemName: "gobackward.10").font(.system(size: 24))
                }
                Button { togglePlayback() } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 28, weight: .bold))
                        .frame(width: 58, height: 58)
                        .background(.white, in: Circle())
                        .foregroundStyle(.black)
                }
                Button { engine.seek(to: engine.position + 10) } label: {
                    Image(systemName: "goforward.10").font(.system(size: 24))
                }
                Button { switchAdjacent(offset: 1) } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 20))
                }
                .disabled(!hasNextEpisode)
            }
            .foregroundStyle(.white)

            HStack(spacing: 10) {
                Text(subtitleLine)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    Button { showingEpisodes = true } label: {
                        Label("剧集", systemImage: "list.bullet")
                    }
                    if !engine.audioTracks.isEmpty {
                        Menu {
                            ForEach(engine.audioTracks) { track in
                                Button(track.displayName) {
                                    engine.selectAudio(track.id)
                                    save()
                                }
                            }
                        } label: {
                            Label("音轨", systemImage: "speaker.wave.2")
                        }
                    }
                    Menu {
                        Button("关闭字幕") {
                            explicitSubtitleSelection = true
                            engine.selectSubtitle(nil)
                        }
                        ForEach(engine.subtitleTracks) { track in
                            Button(track.displayName) {
                                explicitSubtitleSelection = true
                                engine.selectSubtitle(track.id)
                            }
                        }
                    } label: {
                        Label("字幕", systemImage: "captions.bubble")
                    }
                    Menu {
                        ForEach(MobilePlayerSupport.playbackRates, id: \.self) { rate in
                            Button(MobilePlayerSupport.speedText(rate)) {
                                playbackRate = rate
                                engine.setPlaybackSpeed(rate)
                            }
                        }
                    } label: {
                        Label(MobilePlayerSupport.speedText(playbackRate), systemImage: "speedometer")
                    }
                    Button { showingTiming = true } label: {
                        Label("字幕同步", systemImage: "captions.bubble.fill")
                    }
                    if canToggleJellyfinMode {
                        Button { toggleJellyfinMode() } label: {
                            Label(currentItem.isTranscoded ? "转码" : "直连", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 22)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .environment(\.colorScheme, .dark)
    }

    private func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        model.isPlayerPresented = true
        activeItem = item
        subtitleOffset = MobilePlayerSupport.loadSubtitleOffset(resumeKey: item.fingerprint.resumeKey)
        engine.onEndFile = { finished in
            handleEndFile(finished)
        }
        play(item)
        scheduleAutoHide()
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
            if !engine.isPaused && scrubPosition == nil && !isInterrupted {
                chromeVisible = false
            }
        }
    }

    private func togglePlayback() {
        let willPlay = engine.isPaused
        engine.togglePause()
        if willPlay {
            scheduleAutoHide()
        } else {
            autoHideTask?.cancel()
        }
    }

    private func reportStartIfNeeded() {
        guard !didReportStart else { return }
        didReportStart = true
        let current = currentItem
        let position = max(engine.position, current.resumePosition ?? 0)
        model.reportPlaybackStart(current, position: position)
    }

    private func handleEndFile(_ finished: Bool) {
        if finished {
            didFinishNaturally = true
            save(finished: true, positionOverride: 0)
            model.reportPlaybackStopped(currentItem, position: 0)
            guard ProcessInfo.processInfo.environment["OPENFUSE_AUTOPLAY"] != "0" else { return }
            Task { @MainActor in
                guard let next = await model.nextEpisodeItem(after: currentItem) else { return }
                switchToItem(next, saveCurrent: false)
            }
        } else {
            // Save before offering retry; an interrupted stream is never watched.
            save(finished: false)
            interruptedPosition = engine.position
            isInterrupted = true
            chromeVisible = true
            autoHideTask?.cancel()
            model.reportPlaybackProgress(currentItem, position: engine.position, isPaused: true)
        }
    }

    private func retryInterrupted() {
        let target = interruptedPosition
        isInterrupted = false
        play(currentItem, resumeOverride: target)
        scheduleAutoHide()
    }

    private func play(_ playback: MobilePlaybackItem, resumeOverride: TimeInterval? = nil) {
        activeItem = playback
        didFinishNaturally = false
        didReportStart = false
        lastReportedAt = -100
        explicitSubtitleSelection = false
        var sidecars = playback.sidecarSubtitles.compactMap { track -> (String, URL, String?)? in
            guard let url = track.url else { return nil }
            return (track.displayName, url, track.language)
        }
        if let raw = ProcessInfo.processInfo.environment["OPENFUSE_TEST_MPV_SUB_INDEX"], let index = Int(raw),
           index > 0, index <= sidecars.count {
            sidecars = [sidecars[index - 1]]
        }
        let isRemote = !playback.url.isFileURL
        engine.reopen(url: playback.url, headers: playback.httpHeaders,
                      startAt: max(0, resumeOverride ?? playback.resumePosition ?? 0),
                      externalSubtitles: sidecars, isRemote: isRemote)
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
            for _ in 0..<16 {
                if Task.isCancelled { return }
                if !restoredAudio, !engine.audioTracks.isEmpty {
                    if let raw = saved?.preferredAudioTrackID {
                        if raw.hasPrefix("mpv-audio:"), let id = Int64(raw.dropFirst("mpv-audio:".count)),
                           engine.audioTracks.contains(where: { $0.id == id }) {
                            engine.selectAudio(id)
                        } else if raw.hasPrefix("audio:"), let index = Int(raw.dropFirst("audio:".count)),
                                  engine.audioTracks.indices.contains(index) {
                            engine.selectAudio(engine.audioTracks[index].id)
                        }
                    }
                    restoredAudio = true
                }
                if !restoredSubtitle, !engine.subtitleTracks.isEmpty {
                    if let raw = saved?.preferredSubtitleTrackID {
                        if raw == "mpv-sub:none" {
                            explicitSubtitleSelection = true
                            engine.selectSubtitle(nil)
                            restoredSubtitle = true
                        } else if raw.hasPrefix("mpv-sub:"), let id = Int64(raw.dropFirst("mpv-sub:".count)),
                                  let track = engine.subtitleTracks.first(where: { $0.id == id }) {
                            engine.selectSubtitle(track.id)
                            restoredSubtitle = true
                        }
                    } else if let simplified = simplifiedSidecar(in: engine.subtitleTracks) {
                        // Default to 简体 sidecar when there is no saved preference.
                        engine.selectSubtitle(simplified.id)
                        restoredSubtitle = true
                    } else if playback.sidecarSubtitles.isEmpty {
                        restoredSubtitle = true
                    }
                }
                if !appliedTiming, engine.isReady, engine.position > 0 || playback.resumePosition == nil {
                    if subtitleOffset != 0 { engine.setSubtitleDelay(subtitleOffset) }
                    if subtitleDrift != .none { engine.setSubtitleSpeed(subtitleDrift.factor) }
                    appliedTiming = true
                }
                if restoredAudio && restoredSubtitle && appliedTiming { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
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
        if saveCurrent {
            save()
            model.reportPlaybackStopped(currentItem, position: engine.position)
        }
        guard next.requiresMPV else {
            onItemChange?(next)
            return
        }
        subtitleOffset = MobilePlayerSupport.loadSubtitleOffset(resumeKey: next.fingerprint.resumeKey)
        subtitleDrift = .none
        activeItem = next
        play(next)
        chromeVisible = true
        scheduleAutoHide()
    }

    private func toggleJellyfinMode() {
        let current = currentItem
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
        MobilePlayerSupport.saveSubtitleOffset(subtitleOffset, resumeKey: currentItem.fingerprint.resumeKey)
        engine.setSubtitleDelay(subtitleOffset)
    }

    private func save(finished: Bool? = nil, positionOverride: TimeInterval? = nil) {
        if didFinishNaturally && positionOverride == nil { return }
        guard engine.duration > 0 else { return }
        let playback = currentItem
        let position = positionOverride ?? engine.position
        guard position.isFinite else { return }
        let resolvedFinished = finished ?? ResumePolicy.isFinished(position: position, duration: engine.duration)
        let subtitleID = engine.selectedSubtitleID.map { "mpv-sub:\($0)" }
            ?? (explicitSubtitleSelection ? "mpv-sub:none" : nil)
        model.recordProgress(
            item: playback,
            duration: engine.duration,
            position: resolvedFinished ? 0 : max(0, position),
            finished: resolvedFinished,
            audioTrackID: engine.selectedAudioID.map { "mpv-audio:\($0)" },
            subtitleTrackID: subtitleID
        )
    }
}

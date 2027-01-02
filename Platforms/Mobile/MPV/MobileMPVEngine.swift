import Foundation
import Libmpv
import OpenFuseData
import UIKit

struct MobileMPVTrack: Identifiable, Hashable {
    var id: Int64
    var type: String
    var language: String?
    var title: String?
    var external: Bool

    var displayName: String {
        if let title, !title.isEmpty { return title }
        if let language, !language.isEmpty {
            switch language.lowercased() {
            case "zh": return "中文"
            case "zh-hans", "zh-cn", "chi": return "中文（简体）"
            case "zh-hant", "zh-tw": return "中文（繁體）"
            case "eng", "en": return "English"
            case "jpn", "ja": return "日本語"
            default: return language
            }
        }
        if let language, language.lowercased() == "zh" { return "中文" }
        return "轨道 \(id)"
    }
}

/// libmpv engine used for MKV and other containers AVPlayer cannot handle.
///
/// Threading/teardown rules:
/// - `handleLock` guards only the `mpv` pointer reference; it is never held while
///   calling into libmpv.
/// - Teardown removes the handle atomically and destroys it asynchronously on
///   `queue`. MainActor teardown NEVER uses `queue.sync`, so closing the player
///   while mpv is opening or reading a slow network file cannot watchdog-kill iOS.
/// - Commands go through `mpv_command_async`, so the serial queue is not held by
///   blocking network `loadfile` calls either.
@MainActor
final class MobileMPVEngine: ObservableObject {
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isPaused = false
    @Published var isReady = false
    @Published var isBuffering = false
    @Published var cacheSpeed: Double = 0
    @Published var cacheEnd: TimeInterval = 0
    var forwardCacheSeconds: Double { max(0, cacheEnd - position) }
    @Published var bytePosition: Int64?
    @Published var byteSize: Int64?
    @Published var errorText: String?
    @Published var subtitleTracks: [MobileMPVTrack] = []
    @Published var audioTracks: [MobileMPVTrack] = []
    @Published var selectedSubtitleID: Int64?
    @Published var selectedAudioID: Int64?
    @Published var videoAspect: Double = 0
    var onEndFile: ((Bool) -> Void)?

    private(set) var metalLayer = MPVMetalLayer()
    private let handleLock = NSLock()
    private var handleStorage: OpaquePointer?
    private let queue = DispatchQueue(label: "openfuse.mpv.client", qos: .userInitiated)
    private var startAt: TimeInterval = 0
    private var pendingSubtitles: [(title: String, url: URL, language: String?)] = []
    @Published private(set) var playbackSpeed: Double = 1

    // Queue-only state.
    private var didApplyStart = false
    private var didAddSubtitles = false
    private var didApplyTestSeek = false
    private var didSignalEnd = false
    private var isRemoteOnQueue = true
    private var lastPositionOnQueue: TimeInterval = 0
    private var lastDurationOnQueue: TimeInterval = 0

    init() {
        metalLayer.contentsScale = UIScreen.main.nativeScale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
    }

    deinit {
        handleLock.lock()
        let handle = handleStorage
        handleStorage = nil
        handleLock.unlock()
        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            queue.async { mpv_terminate_destroy(handle) }
        }
    }

    private func getHandle() -> OpaquePointer? {
        handleLock.lock(); defer { handleLock.unlock() }
        return handleStorage
    }

    private func takeHandle() -> OpaquePointer? {
        handleLock.lock(); defer { handleLock.unlock() }
        let h = handleStorage
        handleStorage = nil
        return h
    }

    func start(url: URL, headers: [String: String], startAt: TimeInterval,
               externalSubtitles: [(title: String, url: URL, language: String?)] = [],
               isRemote: Bool = true) {
        guard getHandle() == nil else { return }
        self.startAt = startAt
        pendingSubtitles = externalSubtitles
        errorText = nil
        guard let handle = mpv_create() else {
            errorText = "无法创建 mpv 实例"
            return
        }
        setOption("vo", "gpu-next", on: handle)
        setOption("gpu-api", "vulkan", on: handle)
        setOption("gpu-context", "moltenvk", on: handle)
        setOption("hwdec", "videotoolbox", on: handle)
        setOption("keep-open", "yes", on: handle)
        if isRemote {
            let cache = PlaybackCacheConfiguration.current(isMobile: true)
            setOption("cache", "yes", on: handle)
            setOption("cache-secs", "\(cache.seconds)", on: handle)
            setOption("demuxer-max-bytes", cache.demuxerMaxBytesOption, on: handle)
            setOption("demuxer-max-back-bytes", cache.demuxerMaxBackBytesOption, on: handle)
        }
        // Match macOS MPVEngine subtitle behaviour: respect ASS styles and margins,
        // never override font family/size or sub-pos. `sub-use-margins=no` keeps
        // subtitles on the video picture instead of down in letterbox black bars.
        setOption("sub-auto", "no", on: handle)
        setOption("sub-ass", "yes", on: handle)
        setOption("sub-scale-with-window", "yes", on: handle)
        setOption("sub-use-margins", "no", on: handle)
        setOption("sub-margin-y", "0", on: handle)
        // Bundled Noto Sans CJK SC as fallback family for fonts not installed on
        // iOS (e.g. 微软雅黑 / 方正黑体_GBK); ASS sizes, colours and layout stay native.
        setOption("sub-font", "Noto Sans CJK SC", on: handle)
        setOption("sub-font-provider", "fontconfig", on: handle)
        setOption("subs-match-os-language", "yes", on: handle)
        setOption("subs-fallback", "yes", on: handle)
        if let resources = Bundle.main.resourceURL?.path {
            // Register bundled Noto CJK with fontconfig for glyph fallback; do not force family.
            setOption("sub-fonts-dir", resources, on: handle)
        }
        if !headers.isEmpty {
            let fields = headers.map { "\($0.key): \($0.value)" }.joined(separator: ",")
            setOption("http-header-fields", fields, on: handle)
        }
        var layerBits = UInt64(UInt(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerBits)
        mpv_request_log_messages(handle, "warn")
        writeCacheReceiptIfRequested(handle: handle)
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            errorText = "mpv 初始化失败"
            return
        }
        for name in ["time-pos", "duration", "cache-speed"] {
            mpv_observe_property(handle, 0, name, MPV_FORMAT_DOUBLE)
        }
        for name in ["stream-pos", "file-size"] {
            mpv_observe_property(handle, 0, name, MPV_FORMAT_INT64)
        }
        mpv_observe_property(handle, 0, "demuxer-cache-time", MPV_FORMAT_DOUBLE)
        for name in ["pause", "paused-for-cache"] {
            mpv_observe_property(handle, 0, name, MPV_FORMAT_FLAG)
        }
        mpv_observe_property(handle, 0, "track-list", MPV_FORMAT_NONE)
        mpv_observe_property(handle, 0, "video-params", MPV_FORMAT_NONE)

        handleLock.lock()
        handleStorage = handle
        handleLock.unlock()

        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            let engine = Unmanaged<MobileMPVEngine>.fromOpaque(context).takeUnretainedValue()
            engine.readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())

        queue.async { [weak self] in
            guard let self, self.getHandle() == handle else { return }
            self.didApplyStart = false
            self.didAddSubtitles = false
            self.didApplyTestSeek = false
            self.didSignalEnd = false
            self.isRemoteOnQueue = isRemote
            self.lastPositionOnQueue = 0
            self.lastDurationOnQueue = 0
            self.setDoubleOnQueue("speed", self.playbackSpeed, on: handle)
            self.commandOnQueue("loadfile", [url.absoluteString, "replace"], on: handle)
            self.setFlagOnQueue("pause", false, on: handle)
        }
    }

    func reopen(url: URL, headers: [String: String], startAt: TimeInterval,
                externalSubtitles: [(title: String, url: URL, language: String?)] = [],
                isRemote: Bool = true) {
        isReady = false
        isBuffering = false
        position = 0
        duration = 0
        cacheSpeed = 0
        cacheEnd = 0
        bytePosition = nil
        byteSize = nil
        videoAspect = 0
        isPaused = false
        subtitleTracks = []
        audioTracks = []
        selectedSubtitleID = nil
        selectedAudioID = nil
        teardownAsync { [weak self] in
            self?.start(url: url, headers: headers, startAt: startAt, externalSubtitles: externalSubtitles, isRemote: isRemote)
        }
    }

    private func teardownAsync(completion: (() -> Void)? = nil) {
        guard let handle = takeHandle() else { completion?(); return }
        mpv_set_wakeup_callback(handle, nil, nil)
        // Destroy on queue, then start the next instance on MainActor. Main thread never blocks.
        queue.async {
            mpv_terminate_destroy(handle)
            if let completion { Task { @MainActor in completion() } }
        }
    }

    private func teardownHandle() { teardownAsync() }

    func shutdown() {
        teardownHandle()
        isReady = false
    }

    /// Retargets `wid` to a fresh Metal layer that has already been sized by its
    /// host view, keeping the same mpv instance, demuxer cache, audio output and
    /// playback position. Old layers are kept alive briefly until mpv unbinds.
    func retargetSurface(to newLayer: MPVMetalLayer) {
        let previous = metalLayer
        metalLayer = newLayer
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            var layerBits = UInt64(UInt(bitPattern: Unmanaged.passUnretained(newLayer).toOpaque()))
            _ = mpv_set_property(handle, "wid", MPV_FORMAT_INT64, &layerBits)
            // Retain the previous layer until mpv has finished unbinding it.
            self.queue.asyncAfter(deadline: .now() + 3.0) { _ = previous }
        }
    }

    // MARK: - Controls

    func togglePause() { setFlag("pause", !isPaused) }
    func pause() { setFlag("pause", true) }
    func play() { setFlag("pause", false) }

    func seek(to seconds: TimeInterval) {
        let target = max(0, seconds.isFinite ? seconds : 0)
        position = target
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            self.commandOnQueue("seek", [String(format: "%.3f", target), "absolute"], on: handle)
        }
    }

    func setPlaybackSpeed(_ speed: Double) {
        guard speed.isFinite, speed > 0 else { return }
        playbackSpeed = speed
        setDouble("speed", speed)
    }

    func setSubtitleDelay(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let current = max(0, position)
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            self.setDoubleOnQueue("sub-delay", seconds, on: handle)
            // Re-demux delayed embedded packets at current playhead.
            self.commandOnQueue("seek", [String(format: "%.3f", current), "absolute+exact"], on: handle)
        }
        position = current
    }

    func setSubtitleSpeed(_ factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        setDouble("sub-speed", factor)
    }

    func setSubtitlePositionPercent(_ percent: Double) {
        guard percent.isFinite else { return }
        let clamped = min(max(percent, 5), 96)
        setDouble("sub-pos", clamped)
    }

    func selectSubtitle(_ id: Int64?) {
        selectedSubtitleID = id
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            var value = id ?? -1
            mpv_set_property(handle, "sid", MPV_FORMAT_INT64, &value)
        }
    }

    func selectAudio(_ id: Int64?) {
        selectedAudioID = id
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            var value = id ?? -1
            mpv_set_property(handle, "aid", MPV_FORMAT_INT64, &value)
        }
    }

    // MARK: - mpv queue plumbing

    private func addExternalSubtitlesIfNeeded() {
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle(), !self.didAddSubtitles, !self.pendingSubtitles.isEmpty else { return }
            self.didAddSubtitles = true
            for subtitle in self.pendingSubtitles {
                var args = [subtitle.url.absoluteString, "auto", subtitle.title]
                if let lang = subtitle.language, !lang.isEmpty { args.append(lang) }
                self.commandOnQueue("sub-add", args, on: handle)
            }
        }
    }

    private func writeCacheReceiptIfRequested(handle: OpaquePointer) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_CACHE_RECEIPT"] == "1" else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.getHandle() == handle else { return }
                if self.forwardCacheSeconds > 25 || self.position > 14 {
                    let cacheSecs = self.stringProperty("cache-secs", on: handle) ?? ""
                    let report: [String: Any] = [
                        "cacheSecs": cacheSecs,
                        "position": self.position,
                        "cacheEnd": self.cacheEnd,
                        "forwardCache": self.forwardCacheSeconds,
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: report) {
                        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("mpv-cache-report.json")
                        try? data.write(to: url, options: .atomic)
                    }
                    return
                }
            }
        }
    }

    private func setOption(_ name: String, _ value: String, on handle: OpaquePointer? = nil) {
        let target = handle ?? getHandle()
        guard let target else { return }
        mpv_set_option_string(target, name, value)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            self.setFlagOnQueue(name, value, on: handle)
        }
    }

    private func setFlagOnQueue(_ name: String, _ value: Bool, on handle: OpaquePointer) {
        guard getHandle() == handle else { return }
        var flag: Int32 = value ? 1 : 0
        mpv_set_property(handle, name, MPV_FORMAT_FLAG, &flag)
    }

    private func setDouble(_ name: String, _ value: Double) {
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            self.setDoubleOnQueue(name, value, on: handle)
        }
    }

    @discardableResult
    private func setDoubleOnQueue(_ name: String, _ value: Double, on handle: OpaquePointer) -> Int32 {
        guard getHandle() == handle else { return -999 }
        var d = value
        return mpv_set_property(handle, name, MPV_FORMAT_DOUBLE, &d)
    }

    private func commandOnQueue(_ name: String, _ args: [String], on handle: OpaquePointer) {
        guard getHandle() == handle else { return }
        var strings: [String?] = [name] + args + [nil]
        let allocated = strings.map { $0.flatMap { strdup($0) } }
        defer { for pointer in allocated { free(pointer) } }
        var raw: [UnsafePointer<CChar>?] = allocated.map { $0.map { UnsafePointer($0) } }
        _ = mpv_command_async(handle, 0, &raw)
    }

    private func stringProperty(_ name: String, on handle: OpaquePointer) -> String? {
        guard getHandle() == handle, let cstr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self, let handle = self.getHandle() else { return }
            self.drainEvents(on: handle)
        }
    }

    private func drainEvents(on handle: OpaquePointer) {
        while getHandle() == handle, let event = mpv_wait_event(handle, 0) {
            guard event.pointee.event_id != MPV_EVENT_NONE else { break }
            switch event.pointee.event_id {
            case MPV_EVENT_SHUTDOWN:
                return
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.pointee.data else { continue }
                let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard let namePointer = property.name else { continue }
                handleProperty(String(cString: namePointer), property, on: handle)
            case MPV_EVENT_FILE_LOADED:
                let resume = startAt
                let applyResume = !didApplyStart && resume > 1
                if applyResume { didApplyStart = true }
                let applyTestSeek = !didApplyTestSeek
                if applyTestSeek { didApplyTestSeek = true }
                addExternalSubtitlesIfNeeded()
                Task { @MainActor [weak self] in
                    guard let self, self.getHandle() == handle else { return }
                    self.isReady = true
                    self.isBuffering = false
                    if applyResume { self.seek(to: resume) }
                    if applyTestSeek,
                       let raw = ProcessInfo.processInfo.environment["OPENFUSE_TEST_MPV_SEEK"],
                       let seconds = Double(raw), self.position < seconds {
                        self.seek(to: seconds)
                    }
                }
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { continue }
                let reason = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason
                if reason == MPV_END_FILE_REASON_EOF {
                    let snapshot = endSnapshot(on: handle)
                    let finished = PlaybackEndPolicy.verdict(isRemote: isRemoteOnQueue, end: snapshot) == .finished
                    signalEnd(finished: finished, handle: handle)
                } else if reason == MPV_END_FILE_REASON_ERROR {
                    signalEnd(finished: false, handle: handle)
                }
            default:
                break
            }
        }
    }

    private func signalEnd(finished: Bool, handle: OpaquePointer) {
        guard !didSignalEnd else { return }
        didSignalEnd = true
        Task { @MainActor [weak self] in
            guard let self, self.getHandle() == handle else { return }
            self.isBuffering = false
            self.onEndFile?(finished)
        }
    }

    private func endSnapshot(on handle: OpaquePointer) -> PlaybackEndSnapshot {
        PlaybackEndSnapshot(
            position: stringProperty("time-pos", on: handle).flatMap(Double.init) ?? lastPositionOnQueue,
            duration: stringProperty("duration", on: handle).flatMap(Double.init) ?? lastDurationOnQueue,
            bytePosition: stringProperty("stream-pos", on: handle).flatMap(Int64.init),
            byteSize: stringProperty("file-size", on: handle).flatMap(Int64.init),
            fileFormat: stringProperty("file-format", on: handle)
        )
    }

    private func handleProperty(_ name: String, _ property: mpv_event_property, on handle: OpaquePointer) {
        switch name {
        case "time-pos":
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Double.self).pointee
            lastPositionOnQueue = value
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.position = value
            }
        case "duration":
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Double.self).pointee
            lastDurationOnQueue = value
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.duration = value
            }
        case "demuxer-cache-time":
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Double.self).pointee
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.cacheEnd = value.isFinite ? value : 0
            }
        case "cache-speed":
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Double.self).pointee
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.cacheSpeed = value.isFinite ? value : 0
            }
        case "stream-pos":
            if let value = int64Value(property) {
                Task { @MainActor [weak self] in
                    guard let self, self.getHandle() == handle else { return }
                    self.bytePosition = value
                }
            }
        case "file-size":
            if let value = int64Value(property) {
                Task { @MainActor [weak self] in
                    guard let self, self.getHandle() == handle else { return }
                    self.byteSize = value
                }
            }
        case "pause":
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return }
            let paused = data.assumingMemoryBound(to: Int32.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.isPaused = paused
            }
        case "paused-for-cache":
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return }
            let buffering = data.assumingMemoryBound(to: Int32.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self, self.getHandle() == handle else { return }
                self.isBuffering = buffering
            }
        case "track-list":
            refreshTracks(on: handle)
        case "video-params":
            if let aspect = stringProperty("video-params/aspect", on: handle).flatMap(Double.init), aspect > 0.1, aspect < 10 {
                Task { @MainActor [weak self] in
                    guard let self, self.getHandle() == handle else { return }
                    self.videoAspect = aspect
                }
            }
        default:
            break
        }
    }

    private func int64Value(_ property: mpv_event_property) -> Int64? {
        guard property.format == MPV_FORMAT_INT64, let data = property.data else { return nil }
        return data.assumingMemoryBound(to: Int64.self).pointee
    }

    private func refreshTracks(on handle: OpaquePointer) {
        guard let json = mpv_get_property_string(handle, "track-list") else { return }
        defer { mpv_free(json) }
        struct TrackList: Decodable {
            let id: Int64
            let type: String
            let lang: String?
            let title: String?
            let external: Bool?
            let selected: Bool?
        }
        guard let data = String(cString: json).data(using: .utf8),
              let tracks = try? JSONDecoder().decode([TrackList].self, from: data) else { return }
        let subs = tracks.filter { $0.type == "sub" }.map {
            MobileMPVTrack(id: $0.id, type: $0.type, language: $0.lang, title: $0.title, external: $0.external ?? false)
        }
        let audio = tracks.filter { $0.type == "audio" }.map {
            MobileMPVTrack(id: $0.id, type: $0.type, language: $0.lang, title: $0.title, external: $0.external ?? false)
        }
        let selectedSub = tracks.first { $0.type == "sub" && ($0.selected ?? false) }?.id
        let selectedAudio = tracks.first { $0.type == "audio" && ($0.selected ?? false) }?.id
        Task { @MainActor [weak self] in
            guard let self, self.getHandle() == handle else { return }
            self.subtitleTracks = subs
            self.audioTracks = audio
            self.selectedSubtitleID = selectedSub
            self.selectedAudioID = selectedAudio
        }
    }
}

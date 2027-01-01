import Foundation
import Libmpv
import OpenFuseData
import UIKit

struct MobileMPVTrack: Identifiable, Hashable {
    var id: Int64
    var type: String          // "sub" | "audio"
    var language: String?
    var title: String?
    var external: Bool

    var displayName: String {
        if let title, !title.isEmpty { return title }
        if let language, !language.isEmpty {
            switch language.lowercased() {
            case "zh-hans", "chi", "zho": return "中文（简体）"
            case "zh-hant": return "中文（繁體）"
            case "eng", "en": return "English"
            case "jpn", "ja": return "日本語"
            default: return language
            }
        }
        return "轨道 \(id)"
    }
}

/// libmpv engine used for containers AVPlayer cannot open (MKV on WebDAV).
/// All mpv handle access after creation runs on one serial queue; teardown also
/// runs synchronously on that queue after clearing the wakeup callback, so
/// `readEvents` and `mpv_terminate_destroy` can never race on a handle.
@MainActor
final class MobileMPVEngine: ObservableObject {
    @Published var position: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isPaused = false
    @Published var isReady = false
    @Published var isBuffering = false
    @Published var cacheSpeed: Double = 0
    @Published var bytePosition: Int64?
    @Published var byteSize: Int64?
    @Published var errorText: String?
    @Published var subtitleTracks: [MobileMPVTrack] = []
    @Published var audioTracks: [MobileMPVTrack] = []
    @Published var selectedSubtitleID: Int64?
    @Published var selectedAudioID: Int64?
    /// Called at most once per file: true = really finished, false = stream dropped.
    var onEndFile: ((Bool) -> Void)?

    let metalLayer = MPVMetalLayer()
    /// Accessed only on `queue` (except initial creation before queue use).
    private var mpv: OpaquePointer?
    /// MainActor mirror used to reject UI callbacks from a replaced handle.
    private var activeUIHandle: OpaquePointer?
    private let queue = DispatchQueue(label: "openfuse.mpv", qos: .userInitiated)
    private var startAt: TimeInterval = 0
    private var didApplyStart = false
    private var didApplyTestSeek = false
    private var playbackSpeed: Double = 1
    private var pendingSubtitles: [(title: String, url: URL, language: String?)] = []
    private var didAddSubtitles = false
    // Queue-isolated bookkeeping.
    private var queueGeneration = 0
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
        if let handle = activeUIHandle {
            mpv_set_wakeup_callback(handle, nil, nil)
        }
        queue.sync {
            if let handle = mpv {
                mpv_terminate_destroy(handle)
            }
        }
    }

    func start(url: URL, headers: [String: String], startAt: TimeInterval,
               externalSubtitles: [(title: String, url: URL, language: String?)] = [],
               isRemote: Bool = true) {
        guard activeUIHandle == nil else { return }
        self.startAt = startAt
        self.pendingSubtitles = externalSubtitles
        debugLog("start url=\(url.lastPathComponent) headers=\(headers.keys.joined(separator: ",")) subs=\(externalSubtitles.count)")
        guard let handle = mpv_create() else {
            errorText = "无法创建 mpv 实例"
            return
        }
        setOption("vo", "gpu-next", on: handle)
        setOption("gpu-api", "vulkan", on: handle)
        setOption("gpu-context", "moltenvk", on: handle)
        setOption("hwdec", "videotoolbox", on: handle)
        setOption("keep-open", "yes", on: handle)
        setOption("subs-match-os-language", "yes", on: handle)
        setOption("subs-fallback", "yes", on: handle)
        setOption("sub-scale-by-window", "no", on: handle)
        setOption("sub-font-size", "46", on: handle)
        if let resources = Bundle.main.resourceURL?.path {
            setOption("sub-fonts-dir", resources, on: handle)
            debugLog("fonts dir=\(resources)")
        }
        setOption("sub-font", "Noto Sans CJK SC", on: handle)
        setOption("sub-font-provider", "fontconfig", on: handle)
        if !headers.isEmpty {
            let fields = headers.map { "\($0.key): \($0.value)" }.joined(separator: ",")
            setOption("http-header-fields", fields, on: handle)
        }
        var layerBits = UInt64(UInt(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerBits)
        mpv_request_log_messages(handle, "warn")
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
        for name in ["pause", "eof-reached", "paused-for-cache"] {
            mpv_observe_property(handle, 0, name, MPV_FORMAT_FLAG)
        }
        mpv_observe_property(handle, 0, "track-list", MPV_FORMAT_NONE)
        activeUIHandle = handle
        queue.sync {
            self.mpv = handle
            self.queueGeneration &+= 1
            self.didSignalEnd = false
            self.isRemoteOnQueue = isRemote
            self.lastPositionOnQueue = 0
            self.lastDurationOnQueue = 0
        }
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            let engine = Unmanaged<MobileMPVEngine>.fromOpaque(context).takeUnretainedValue()
            engine.readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())

        queue.async { [weak self] in
            guard let self, self.mpv == handle else { return }
            self.setDoubleOnQueue("speed", self.playbackSpeed, on: handle)
            self.commandOnQueue("loadfile", [url.absoluteString, "replace"], on: handle)
            self.setFlagOnQueue("pause", false, on: handle)
        }
    }

    // MARK: - control

    func reopen(url: URL, headers: [String: String], startAt: TimeInterval,
                externalSubtitles: [(title: String, url: URL, language: String?)] = [],
                isRemote: Bool = true) {
        teardownHandle()
        isReady = false
        isBuffering = false
        position = 0
        duration = 0
        cacheSpeed = 0
        bytePosition = nil
        byteSize = nil
        isPaused = false
        subtitleTracks = []
        audioTracks = []
        selectedSubtitleID = nil
        selectedAudioID = nil
        errorText = nil
        didApplyStart = false
        didApplyTestSeek = false
        didAddSubtitles = false
        pendingSubtitles = []
        start(url: url, headers: headers, startAt: startAt,
              externalSubtitles: externalSubtitles, isRemote: isRemote)
    }

    func togglePause() { setFlag("pause", !isPaused) }
    func pause() { setFlag("pause", true) }
    func play() { setFlag("pause", false) }

    func seek(to seconds: TimeInterval) {
        let target = max(0, seconds.isFinite ? seconds : 0)
        position = target
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.commandOnQueue("seek", [String(format: "%.3f", target), "absolute"], on: handle)
        }
    }

    func setPlaybackSpeed(_ speed: Double) {
        guard speed.isFinite, speed > 0 else { return }
        playbackSpeed = speed
        setDouble("speed", speed)
    }

    /// `sub-delay` then an exact seek to the playhead so embedded text packets
    /// around the new delay window are demuxed again.
    func setSubtitleDelay(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let current = max(0, position)
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.setDoubleOnQueue("sub-delay", seconds, on: handle)
            self.commandOnQueue("seek", [String(format: "%.3f", current), "absolute+exact"], on: handle)
        }
        position = current
    }

    func setSubtitleSpeed(_ factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        setDouble("sub-speed", factor)
    }

    func selectSubtitle(_ id: Int64?) {
        selectedSubtitleID = id
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            var value = id ?? -1
            mpv_set_property(handle, "sid", MPV_FORMAT_INT64, &value)
        }
    }

    func selectAudio(_ id: Int64?) {
        selectedAudioID = id
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            var value = id ?? -1
            mpv_set_property(handle, "aid", MPV_FORMAT_INT64, &value)
        }
    }

    private func teardownHandle() {
        guard let handle = activeUIHandle else { return }
        activeUIHandle = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        queue.sync {
            if self.mpv == handle {
                self.mpv = nil
                self.queueGeneration &+= 1
            }
            mpv_terminate_destroy(handle)
        }
    }

    /// Sidecar ASS files are added as external tracks; the view restores the
    /// saved track (or 简体 sidecar default) once track-list refreshes.
    private func addExternalSubtitlesIfNeeded() {
        guard !didAddSubtitles, !pendingSubtitles.isEmpty else { return }
        didAddSubtitles = true
        debugLog("adding \(pendingSubtitles.count) external subtitles")
        for subtitle in pendingSubtitles {
            var args = [subtitle.url.absoluteString, "auto", subtitle.title]
            if let language = subtitle.language, !language.isEmpty { args.append(language) }
            command("sub-add", args)
        }
    }

    private func logAudioParams(on handle: OpaquePointer) {
        func value(_ name: String) -> String {
            stringProperty(name, on: handle) ?? "-"
        }
        debugLog("audio-codec=\(value("audio-codec-name")) params=\(value("audio-params")) out=\(value("audio-out-params")) ao=\(value("current-ao"))")
    }

    // MARK: - mpv plumbing

    private func debugLog(_ message: String) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_MPV_LOG"] == "1" else { return }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("mpv-debug.log")
        let line = "\(Date().timeIntervalSince1970) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else { try? Data(line.utf8).write(to: url) }
    }

    private func setOption(_ name: String, _ value: String, on handle: OpaquePointer) {
        mpv_set_option_string(handle, name, value)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.setFlagOnQueue(name, value, on: handle)
        }
    }

    private func setFlagOnQueue(_ name: String, _ value: Bool, on handle: OpaquePointer) {
        var data: Int32 = value ? 1 : 0
        mpv_set_property(handle, name, MPV_FORMAT_FLAG, &data)
    }

    private func setDouble(_ name: String, _ value: Double) {
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.setDoubleOnQueue(name, value, on: handle)
        }
    }

    private func setDoubleOnQueue(_ name: String, _ value: Double, on handle: OpaquePointer) {
        var data = value
        mpv_set_property(handle, name, MPV_FORMAT_DOUBLE, &data)
    }

    private func command(_ name: String, _ args: [String]) {
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.commandOnQueue(name, args, on: handle)
        }
    }

    private func commandOnQueue(_ name: String, _ args: [String], on handle: OpaquePointer) {
        let strings: [String?] = [name] + args + [nil]
        let cargs = strings.map { $0.flatMap { strdup($0) } }
        defer { for pointer in cargs { free(pointer) } }
        var mutable: [UnsafePointer<CChar>?] = cargs.map { $0.map { UnsafePointer($0) } }
        let status = mpv_command(handle, &mutable)
        if status < 0 {
            debugLog("command \(name) failed: \(String(cString: mpv_error_string(status)))")
        }
    }

    private func stringProperty(_ name: String, on handle: OpaquePointer) -> String? {
        guard let cstr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self, let handle = self.mpv else { return }
            self.drainEvents(on: handle)
        }
    }

    private func drainEvents(on handle: OpaquePointer) {
        while self.mpv == handle, let event = mpv_wait_event(handle, 0) {
            guard event.pointee.event_id != MPV_EVENT_NONE else { break }
            switch event.pointee.event_id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.pointee.data else { continue }
                let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard let namePointer = property.name else { continue }
                handleProperty(String(cString: namePointer), property, on: handle)
            case MPV_EVENT_FILE_LOADED:
                let startAt = self.startAt
                let shouldApplyStart = !didApplyStart && startAt > 1
                if shouldApplyStart { didApplyStart = true }
                let shouldApplyTestSeek = !didApplyTestSeek
                if shouldApplyTestSeek { didApplyTestSeek = true }
                logAudioParams(on: handle)
                Task { @MainActor [weak self] in
                    guard let self, self.activeUIHandle == handle else { return }
                    self.isReady = true
                    self.isBuffering = false
                    self.addExternalSubtitlesIfNeeded()
                    if shouldApplyStart { self.seek(to: startAt) }
                    if shouldApplyTestSeek,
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
            case MPV_EVENT_LOG_MESSAGE:
                // Log lines mention "error" for non-fatal decoder warnings too;
                // stream failure is signalled by end-file / playback policy instead.
                if ProcessInfo.processInfo.environment["OPENFUSE_MPV_LOG"] == "1",
                   let data = event.pointee.data {
                    let message = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    if let textPointer = message.text {
                        let text = String(cString: textPointer)
                        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("mpv.log")
                        if let handle = try? FileHandle(forWritingTo: url) {
                            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
                        } else { try? Data(text.utf8).write(to: url) }
                    }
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
            guard let self, self.activeUIHandle == handle else { return }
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
                guard let self, self.activeUIHandle == handle else { return }
                self.position = value
            }
        case "duration":
            guard property.format == MPV_FORMAT_DOUBLE, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Double.self).pointee
            lastDurationOnQueue = value
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.duration = value
            }
        case "pause":
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Int32.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.isPaused = value
            }
        case "cache-speed":
            let value: Double
            if property.format == MPV_FORMAT_DOUBLE, let data = property.data {
                value = data.assumingMemoryBound(to: Double.self).pointee
            } else if property.format == MPV_FORMAT_INT64, let data = property.data {
                value = Double(data.assumingMemoryBound(to: Int64.self).pointee)
            } else { return }
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.cacheSpeed = max(0, value)
            }
        case "stream-pos":
            guard let value = int64Value(property) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.bytePosition = value
            }
        case "file-size":
            guard let value = int64Value(property) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.byteSize = value
            }
        case "paused-for-cache":
            guard property.format == MPV_FORMAT_FLAG, let data = property.data else { return }
            let value = data.assumingMemoryBound(to: Int32.self).pointee != 0
            Task { @MainActor [weak self] in
                guard let self, self.activeUIHandle == handle else { return }
                self.isBuffering = value
            }
        case "eof-reached":
            guard property.format == MPV_FORMAT_FLAG, let data = property.data,
                  data.assumingMemoryBound(to: Int32.self).pointee != 0 else { return }
            let snapshot = endSnapshot(on: handle)
            let finished = PlaybackEndPolicy.verdict(isRemote: isRemoteOnQueue, end: snapshot) == .finished
            signalEnd(finished: finished, handle: handle)
        case "track-list":
            refreshTracks(on: handle)
        default:
            break
        }
    }

    private func int64Value(_ property: mpv_event_property) -> Int64? {
        if property.format == MPV_FORMAT_INT64, let data = property.data {
            return data.assumingMemoryBound(to: Int64.self).pointee
        }
        if property.format == MPV_FORMAT_DOUBLE, let data = property.data {
            return Int64(data.assumingMemoryBound(to: Double.self).pointee)
        }
        return nil
    }

    private func refreshTracks(on handle: OpaquePointer) {
        guard let json = stringProperty("track-list", on: handle) else { return }
        struct TrackList: Decodable { let id: Int64; let type: String; let lang: String?; let title: String?; let external: Bool?; let selected: Bool? }
        guard let data = json.data(using: .utf8),
              let tracks = try? JSONDecoder().decode([TrackList].self, from: data) else { return }
        let subtitles = tracks.filter { $0.type == "sub" }.map {
            MobileMPVTrack(id: $0.id, type: $0.type, language: $0.lang, title: $0.title, external: $0.external ?? false)
        }
        let audio = tracks.filter { $0.type == "audio" }.map {
            MobileMPVTrack(id: $0.id, type: $0.type, language: $0.lang, title: $0.title, external: $0.external ?? false)
        }
        let selectedSub = tracks.first { $0.type == "sub" && ($0.selected ?? false) }?.id
        let selectedAudio = tracks.first { $0.type == "audio" && ($0.selected ?? false) }?.id
        debugLog("tracks sub=\(subtitles.count) audio=\(audio.count) selSub=\(String(describing: selectedSub))")
        Task { @MainActor [weak self] in
            guard let self, self.activeUIHandle == handle else { return }
            self.subtitleTracks = subtitles
            self.audioTracks = audio
            self.selectedSubtitleID = selectedSub
            self.selectedAudioID = selectedAudio
        }
    }
}

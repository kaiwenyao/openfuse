import AppKit
import OpenFuseCore
import SwiftUI

@main
struct OpenFuseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @AppStorage(AppTheme.storageKey) private var appearance = AppTheme.system.rawValue

    init() {
        // AppKit reads leftover command-line values as documents to open and
        // then skips the main window. The app parses its own arguments.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }

    /// The player is always dark: it draws on black and its AppKit menus,
    /// symbol buttons and the window titlebar all follow this appearance.
    /// Keeping it at the scene level is what makes the titlebar match the
    /// player in the (default) light theme.
    private var preferredColorScheme: ColorScheme? {
        if case .player = model.route { return .dark }
        return AppTheme(rawValue: appearance)?.colorScheme
    }

    var body: some Scene {
        WindowGroup("OpenFuse") {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(preferredColorScheme)
                .onAppear { AppTheme(rawValue: appearance)?.apply() }
                .onChange(of: appearance) { _, newValue in
                    AppTheme(rawValue: newValue)?.apply()
                }
                .frame(
                    minWidth: model.player == nil ? 980 : 320,
                    minHeight: model.player == nil ? 620 : 180
                )
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件…") {
                    model.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    model.showSettings = true
                    UpdateChecker.shared.check()
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { model.showSettings = true }
                    .keyboardShortcut(",")
            }
            CommandGroup(after: .windowSize) {
                Divider()
                Button("最大化窗口") {
                    model.maximizePlayerWindow()
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model.player == nil)

                Button {
                    model.toggleAlwaysOnTop()
                } label: {
                    if model.isAlwaysOnTop {
                        Label("总在最前", systemImage: "checkmark")
                    } else {
                        Text("总在最前")
                    }
                }
                .keyboardShortcut("t", modifiers: [.control, .command])
                .disabled(model.player == nil)

                Divider()
                Button("正常大小") { model.applyWindowScale(.normal) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(model.player == nil)
                Button("半屏大小") { model.applyWindowScale(.half) }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(model.player == nil)
                Button("双倍大小") { model.applyWindowScale(.doubleSize) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(model.player == nil)
                Button("适合屏幕") { model.applyWindowScale(.fit) }
                    .keyboardShortcut("4", modifiers: .command)
                    .disabled(model.player == nil)
                Button("缩小窗口") { model.applyWindowScale(.smaller) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(model.player == nil)
                Button("放大窗口") { model.applyWindowScale(.bigger) }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(model.player == nil)
            }
            CommandMenu("播放") {
                Button(model.player?.isPaused == true ? "继续播放" : "暂停") {
                    model.player?.togglePlayPause()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.player == nil)
                Button("快退 10 秒") { model.player?.skip(-10) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled(model.player == nil)
                Button("快进 10 秒") { model.player?.skip(10) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled(model.player == nil)
                Button("上一集") { model.player?.playPreviousEpisode() }
                    .keyboardShortcut(.leftArrow, modifiers: .shift)
                    .disabled(model.player == nil || model.player?.canPlayPreviousEpisode != true)
                Button("下一集") { model.player?.playNextEpisode() }
                    .keyboardShortcut(.rightArrow, modifiers: .shift)
                    .disabled(model.player == nil || model.player?.canPlayNextEpisode != true)
                Divider()
                Menu("字幕") {
                    Button {
                        model.player?.selectSubtitle(nil)
                    } label: {
                        if model.player?.selectedSubtitleID == nil {
                            Label("关闭字幕", systemImage: "checkmark")
                        } else {
                            Text("关闭字幕")
                        }
                    }
                    Divider()
                    ForEach(model.player?.subtitleTracks ?? []) { track in
                        Button {
                            model.player?.selectSubtitle(track)
                        } label: {
                            if model.player?.selectedSubtitleID == track.id {
                                Label(track.displayName, systemImage: "checkmark")
                            } else {
                                Text(track.displayName)
                            }
                        }
                    }
                    Divider()
                    Text("字幕偏移：\(model.player?.subtitleDelaySummary ?? "同步（0 秒）")")
                    // Z / X are handled by the player's key monitor: a bare-key
                    // menu shortcut would also fire while typing.
                    Button("提前 0.1 秒（Z）") { model.player?.adjustSubtitleDelay(by: -0.1) }
                        .disabled(model.player?.selectedSubtitleID == nil)
                    Button("延后 0.1 秒（X）") { model.player?.adjustSubtitleDelay(by: 0.1) }
                        .disabled(model.player?.selectedSubtitleID == nil)
                    Button("提前 1 秒（⇧Z）") { model.player?.adjustSubtitleDelay(by: -1) }
                        .disabled(model.player?.selectedSubtitleID == nil)
                    Button("延后 1 秒（⇧X）") { model.player?.adjustSubtitleDelay(by: 1) }
                        .disabled(model.player?.selectedSubtitleID == nil)
                    Button("输入秒数…") { model.player?.beginSubtitleDelayInput() }
                        .disabled(model.player?.selectedSubtitleID == nil)
                    Button("重置为 0") { model.player?.resetSubtitleDelay() }
                        .disabled(model.player?.selectedSubtitleID == nil)
                }
                .disabled(model.player == nil)
                Menu("音轨") {
                    ForEach(model.player?.audioTracks ?? []) { track in
                        Button {
                            model.player?.selectAudio(track)
                        } label: {
                            if model.player?.selectedAudioID == track.id {
                                Label("\(track.displayName) · \(track.technicalLabel)", systemImage: "checkmark")
                            } else {
                                Text("\(track.displayName) · \(track.technicalLabel)")
                            }
                        }
                    }
                    Divider()
                    Menu("音频输出") {
                        ForEach(model.player?.audioDevices ?? []) { device in
                            Button {
                                model.player?.selectAudioDevice(device.id)
                            } label: {
                                if model.player?.selectedAudioDeviceID == device.id {
                                    Label("\(device.name)（\(device.outputChannels)ch）", systemImage: "checkmark")
                                } else {
                                    Text("\(device.name)（\(device.outputChannels)ch）")
                                }
                            }
                        }
                    }
                }
                .disabled(model.player == nil)
                Divider()
                Button("跳转到时间…") {
                    model.showSeekPrompt = true
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.player == nil)
                Button("返回来源") { model.closePlayer() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(model.player == nil)
            }
            CommandMenu("验收") {
                Button("保存当前画面与播放报告") {
                    _ = model.savePlayerEvidence()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.player == nil)
                Button("保存界面截图") {
                    _ = model.saveUIEvidence()
                }
                .keyboardShortcut("u", modifiers: [.command, .option])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        PlaybackTrace.installHeartbeat()
        AppModel.shared.installWindowStateObservers()
        AppTheme.stored.apply()
        purgeLegacyTraktState()
        if let window = NSApp.windows.first {
            window.setContentSize(NSSize(width: 1180, height: 760))
            window.center()
            window.setFrameAutosaveName("OpenFuseMainWindow")
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        handleLaunchArguments()
        scheduleSyntheticKeys()
        // Scripted acceptance runs quit on a timer and should not hit GitHub.
        if !CommandLine.arguments.contains("--quit-after") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                UpdateChecker.shared.checkAutomatically()
            }
        }
        // Run after the window is up: see `performDeferredStartup()`.
        DispatchQueue.main.async {
            AppModel.shared.performDeferredStartup()
        }
    }

    /// Acceptance hook (`OPENFUSE_SYNTH_KEYS=5.2:124:shift,4.8:49`).
    /// Delivers the same virtual key codes the script would send with
    /// `osascript key code`, through `NSApp.sendEvent`, so the player monitor
    /// and SwiftUI cancel shortcuts see them when System Events cannot post keys.
    private func scheduleSyntheticKeys() {
        guard let spec = ProcessInfo.processInfo.environment["OPENFUSE_SYNTH_KEYS"], !spec.isEmpty else { return }
        for item in spec.split(separator: ",") {
            let parts = item.split(separator: ":").map(String.init)
            guard parts.count >= 2, let delay = Double(parts[0]), let code = UInt16(parts[1]) else { continue }
            let names = Array(parts.dropFirst(2))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self.postSyntheticKey(code: code, names: names)
            }
        }
    }

    private func postSyntheticKey(code: UInt16, names: [String]) {
        var flags: NSEvent.ModifierFlags = []
        if names.contains("shift") { flags.insert(.shift) }
        if names.contains("command") { flags.insert(.command) }
        if names.contains("option") { flags.insert(.option) }
        if names.contains("control") { flags.insert(.control) }
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: code == 53 ? "\u{1b}" : " ",
            charactersIgnoringModifiers: code == 53 ? "\u{1b}" : " ",
            isARepeat: false,
            keyCode: code
        ) else { return }
        let host = window
        let sheet = NSApp.windows.compactMap(\.attachedSheet).first
        let target = sheet ?? host
        traceLaunch("synthetic key \(code) \(names.joined(separator: "+")) sheet=\(sheet != nil) title=\(target?.title ?? "nil")")
        target?.makeKeyAndOrderFront(nil)
        if code == 53 {
            if target?.performKeyEquivalent(with: event) == true {
                traceLaunch("key equivalent handled")
                return
            }
            if clickCancelButton(in: target?.contentView) {
                traceLaunch("cancel button clicked")
                return
            }
        }
        NSApp.sendEvent(event)
    }

    /// SwiftUI's `.keyboardShortcut(.cancelAction)` is an Esc key equivalent on
    /// the sheet's button. When the event does not land there, press that
    /// button directly so Esc still closes the form.
    private func clickCancelButton(in view: NSView?) -> Bool {
        guard let view else { return false }
        if let button = view as? NSButton {
            let escape = button.keyEquivalent == "\u{1b}"
            let label = button.title == "取消" || button.title == "关闭"
            if escape || label {
                button.performClick(nil)
                return true
            }
        }
        for subview in view.subviews where clickCancelButton(in: subview) {
            return true
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Clicking the Dock icon (or reopening) should surface the player window
    /// again without stealing focus repeatedly while another app is active.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let window = sender.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let report = value(after: "--report-on-quit", in: CommandLine.arguments) {
            let url = URL(fileURLWithPath: report)
            // The quit timer writes this first, while sheets are still open.
            if !FileManager.default.fileExists(atPath: url.path) {
                AppModel.shared.writeTestReport(to: url)
            }
        }
        // Writes the final per-stage render percentiles to the timing log, so
        // an acceptance run covers the Cmd+Tab windows and not only the report
        // snapshot taken a few seconds after the first frame.
        RenderTiming.shared.logSummary()
        AppModel.shared.stopWindowRecording()
        AppModel.shared.saveForTermination()
    }

    /// Trakt 同步已完全移除；升级后清掉旧版本留下的偏好与 Keychain 凭据。
    private func purgeLegacyTraktState() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "openfuse.trakt.purged") else { return }
        defaults.removeObject(forKey: "openfuse.trakt.clientID")
        defaults.removeObject(forKey: "openfuse.trakt.baseURL")
        CredentialStore.delete(account: "trakt-token", service: "com.openfuse.trakt")
        CredentialStore.delete(account: "trakt-secret", service: "com.openfuse.trakt")
        defaults.set(true, forKey: "openfuse.trakt.purged")
    }

    private func traceLaunch(_ message: String) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_TRACE_LAUNCH"] == "1" else { return }
        let url = AppModel.shared.acceptanceDirectory().appendingPathComponent("launch.txt")
        let line = Data((message + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    private func handleLaunchArguments() {
        let arguments = CommandLine.arguments
        let model = AppModel.shared
        traceLaunch("launch \(arguments.joined(separator: " "))")
        MetadataPrefetchAcceptance.start(model: model, arguments: arguments)
        if let rawTheme = value(after: "--appearance", in: arguments),
           let theme = AppTheme(rawValue: rawTheme) {
            AppTheme.persist(theme)
        }
        AcceptanceUIScript.runIfRequested()
        if let captureUI = value(after: "--capture-ui", in: arguments) {
            let delayed = value(after: "--ui-after", in: arguments).flatMap(Double.init) ?? 2.5
            let preferKey = arguments.contains("--capture-sheet")
            DispatchQueue.main.asyncAfter(deadline: .now() + delayed) {
                model.captureUI(to: URL(fileURLWithPath: captureUI), preferKeyWindow: preferKey)
            }
        }
        // Every route change is appended to this log. Acceptance scripts assert
        // the page the player returned to, which a single screenshot cannot.
        if let routeLog = value(after: "--route-log", in: arguments) {
            model.startRouteLog(at: URL(fileURLWithPath: routeLog))
        }
        if let captureWindow = value(after: "--capture-window", in: arguments) {
            let delayed = value(after: "--ui-after", in: arguments).flatMap(Double.init) ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delayed) {
                model.captureWindow(to: URL(fileURLWithPath: captureWindow))
            }
        }
        if let captureScreen = value(after: "--capture-screen", in: arguments) {
            let delayed = value(after: "--ui-after", in: arguments).flatMap(Double.init) ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delayed) {
                model.captureScreen(to: URL(fileURLWithPath: captureScreen))
            }
        }
        if let recordWindow = value(after: "--record-window", in: arguments) {
            let fps = value(after: "--record-fps", in: arguments).flatMap(Double.init) ?? 10
            let startAfter = value(after: "--record-after", in: arguments).flatMap(Double.init) ?? 1.0
            model.startWindowRecording(
                to: URL(fileURLWithPath: recordWindow),
                fps: fps,
                startAfter: startAfter
            )
        }
        if let recordScreen = value(after: "--record-screen", in: arguments) {
            let fps = value(after: "--record-fps", in: arguments).flatMap(Double.init) ?? 10
            let startAfter = value(after: "--record-after", in: arguments).flatMap(Double.init) ?? 1.0
            model.startWindowRecording(
                to: URL(fileURLWithPath: recordScreen),
                fps: fps,
                startAfter: startAfter,
                includePopovers: true
            )
        }

        if arguments.contains("--home") {
            if let sidebar = value(after: "--sidebar", in: arguments),
               let destination = SidebarDestination(rawValue: sidebar) {
                model.sidebarDestination = destination
            }
            model.route = .home
            scheduleAutomation(model: model, arguments: arguments, reopen: {})
            return
        }
        if arguments.contains("--show-add-source") {
            model.showAddSource = true
        }
        // The same flag the 「添加来源 › Jellyfin / Emby」 menu item sets.
        if arguments.contains("--show-add-jellyfin") {
            model.showAddJellyfin = true
        }
        if arguments.contains("--show-settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                model.showSettings = true
            }
        }
        if let newUser = value(after: "--jellyfin-switch-user", in: arguments) {
            let password = value(after: "--jellyfin-switch-password", in: arguments) ?? ""
            let wantedID = value(after: "--jellyfin-switch-source", in: arguments)
            Task { @MainActor in
                let source = wantedID.flatMap { id in
                    model.jellyfinSources.first { $0.id == id || $0.name == id }
                } ?? model.jellyfinSources.first
                guard let source else {
                    print("no jellyfin source")
                    self.scheduleQuitOnly(arguments: arguments)
                    return
                }
                _ = await model.switchJellyfinUser(source, username: newUser, password: password)
                if let report = self.value(after: "--library-report", in: arguments) {
                    model.writeLibraryReport(to: URL(fileURLWithPath: report))
                }
                print("jellyfin user switched to \(newUser)")
                self.scheduleQuitOnly(arguments: arguments)
            }
            return
        }
        if let removeRoot = value(after: "--remove-local-root", in: arguments) {
            Task { @MainActor in
                let path = URL(fileURLWithPath: removeRoot).standardizedFileURL.path
                if let root = model.localRoots.first(where: { $0.path == path }) {
                    model.removeLocalRoot(root)
                }
                if let report = self.value(after: "--library-report", in: arguments) {
                    model.writeLibraryReport(to: URL(fileURLWithPath: report))
                }
                self.scheduleQuitOnly(arguments: arguments)
            }
            return
        }
        if let scanLocal = value(after: "--scan-local", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let cancelAfter = self.value(after: "--cancel-scan-after", in: arguments).flatMap(Double.init) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + cancelAfter) {
                        model.cancelScan()
                    }
                }
                Task { @MainActor in
                    await model.scanLocalFolder(URL(fileURLWithPath: scanLocal))
                    self.finishLibraryLaunch(model: model, arguments: arguments)
                }
            }
            return
        }
        if let playID = value(after: "--library-play", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let versionIndex = self.value(after: "--library-version", in: arguments).flatMap(Int.init)
                guard model.playLibraryEpisode(id: playID, versionIndex: versionIndex) else {
                    self.scheduleQuitOnly(arguments: arguments)
                    return
                }
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {})
            }
            return
        }
        let hasRemoteOrLocalLaunch = arguments.contains("--jellyfin-url")
            || arguments.contains("--webdav-url") || arguments.contains("--plex-url")
            || arguments.contains("--emby-url") || arguments.contains("--smb-server")
            || arguments.contains("--open")
        if !hasRemoteOrLocalLaunch,
           arguments.contains("--library-work") || arguments.contains("--library-report")
            || arguments.contains("--library-search") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if let search = self.value(after: "--library-search", in: arguments) {
                    model.librarySearch = search
                }
                if let sort = self.value(after: "--library-sort", in: arguments),
                   let parsed = LibrarySort(rawValue: sort) {
                    model.librarySort = parsed
                }
                if let filter = self.value(after: "--library-filter", in: arguments) {
                    model.libraryKindFilter = filter == "movie" ? .movie : (filter == "series" ? .series : nil)
                }
                if let watch = self.value(after: "--library-watch", in: arguments),
                   let parsed = LibraryWatchFilter(rawValue: watch) {
                    model.libraryWatchFilter = parsed
                }
                if let resolution = self.value(after: "--library-resolution", in: arguments),
                   let parsed = LibraryResolutionFilter(rawValue: resolution) {
                    model.libraryResolutionFilter = parsed
                }
                if arguments.contains("--library-spoiler") {
                    UserDefaults.standard.set(true, forKey: "openfuse.spoilerProtection")
                }
                if let query = self.value(after: "--library-work", in: arguments),
                   let work = model.findWork(matching: query) {
                    if arguments.contains("--library-clear-override") {
                        model.clearOverride(workID: work.id)
                    } else if let targetQuery = self.value(after: "--library-merge", in: arguments),
                              let target = model.findWork(matching: targetQuery) {
                        model.mergeWork(work, into: target)
                    } else if arguments.contains("--library-split") {
                        model.splitWork(work)
                    } else if arguments.contains("--library-edit-title")
                                || arguments.contains("--library-edit-year")
                                || arguments.contains("--library-edit-overview")
                                || arguments.contains("--library-edit-poster") {
                        model.setOverride(
                            workID: work.id,
                            title: self.value(after: "--library-edit-title", in: arguments),
                            year: self.value(after: "--library-edit-year", in: arguments).flatMap(Int.init),
                            overview: self.value(after: "--library-edit-overview", in: arguments),
                            poster: self.value(after: "--library-edit-poster", in: arguments)
                        )
                    } else {
                        model.route = .library(work)
                    }
                }
                if let report = self.value(after: "--library-report", in: arguments) {
                    model.writeLibraryReport(to: URL(fileURLWithPath: report))
                }
                self.scheduleQuitOnly(arguments: arguments)
            }
            return
        }
        if arguments.contains("--webdav-browse-saved") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let source = model.sources.first {
                    // Same deep-start hook as the `--webdav-url` branch, so a
                    // saved source's season folder can be opened directly.
                    if let startPath = self.value(after: "--webdav-browse-path", in: arguments) {
                        model.setWebDAVPath(RemotePath.stack(startPath), for: source)
                    }
                    model.browse(source)
                }
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {})
            }
            return
        }
        // Acceptance hook: open the «输入密码» form for the saved source, so the
        // prefilled sheet can be captured without synthetic clicks.
        if arguments.contains("--show-update-password") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let source = model.sources.first {
                    model.requestPasswordUpdate(for: source)
                }
                self.scheduleQuitOnly(arguments: arguments)
            }
            return
        }
        // Acceptance hook: prove the credential loss and that the form's submit
        // path restores the listing, without driving the sheet.
        if let credentialReport = value(after: "--webdav-credential-report", in: arguments) {
            let password = ProcessInfo.processInfo.environment["OPENFUSE_WEBDAV_PASSWORD"]
                ?? self.value(after: "--webdav-pass", in: arguments) ?? ""
            Task { @MainActor in
                await model.runCredentialRecoveryCheck(
                    reportURL: URL(fileURLWithPath: credentialReport),
                    password: password
                )
                self.scheduleQuitOnly(arguments: arguments)
            }
            return
        }
        if arguments.contains("--resume-first") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let record = model.recent.first {
                    model.resume(record)
                }
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {})
            }
            return
        }
        if let smbServer = value(after: "--smb-server", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let port = self.value(after: "--smb-port", in: arguments).flatMap(Int.init) ?? 445
                let share = self.value(after: "--smb-share", in: arguments) ?? ""
                let user = self.value(after: "--smb-user", in: arguments)
                    ?? ProcessInfo.processInfo.environment["OPENFUSE_SMB_USER"] ?? ""
                let password = self.value(after: "--smb-pass", in: arguments)
                    ?? ProcessInfo.processInfo.environment["OPENFUSE_SMB_PASSWORD"] ?? ""
                let name = self.value(after: "--smb-name", in: arguments) ?? "SMB"
                let base = self.value(after: "--smb-path", in: arguments) ?? ""
                Task { @MainActor in
                    let source = await model.addSMBSource(
                        name: name, server: smbServer, port: port, share: share,
                        username: user, password: password, basePath: base
                    )
                    if source != nil {
                        self.finishLibraryLaunch(model: model, arguments: arguments)
                    } else {
                        self.scheduleQuitOnly(arguments: arguments)
                    }
                }
            }
            return
        }
        if let plexURL = value(after: "--plex-url", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let token = self.value(after: "--plex-token", in: arguments)
                    ?? ProcessInfo.processInfo.environment["OPENFUSE_PLEX_TOKEN"]
                    ?? ""
                let name = self.value(after: "--plex-name", in: arguments) ?? "Plex"
                Task { @MainActor in
                    let ok = await model.addPlexSource(name: name, urlText: plexURL, token: token)
                    if ok {
                        let playKey = self.value(after: "--plex-play", in: arguments)
                        if let playKey {
                            await model.playPlexMetadata(source: model.plexSources.last!, ratingKey: playKey)
                            self.scheduleAutomation(model: model, arguments: arguments, reopen: {})
                            return
                        }
                        if arguments.contains("--plex-browse") {
                            if let plexSource = model.plexSources.last {
                                model.browsePlex(plexSource)
                            }
                            self.scheduleQuitOnly(arguments: arguments)
                        } else {
                            self.finishLibraryLaunch(model: model, arguments: arguments)
                        }
                    } else {
                        self.scheduleQuitOnly(arguments: arguments)
                    }
                }
            }
            return
        }
        let embyURL = value(after: "--emby-url", in: arguments)
        if let jellyfinURL = value(after: "--jellyfin-url", in: arguments) ?? embyURL,
           let baseURL = URL(string: jellyfinURL) {
            let isEmby = embyURL != nil && self.value(after: "--jellyfin-url", in: arguments) == nil
            let serverKind = isEmby ? "emby" : "jellyfin"
            let user = self.value(after: "--jellyfin-user", in: arguments)
                ?? self.value(after: "--emby-user", in: arguments)
                ?? ProcessInfo.processInfo.environment[isEmby ? "OPENFUSE_EMBY_USER" : "OPENFUSE_JELLYFIN_USER"] ?? ""
            let password = ProcessInfo.processInfo.environment[isEmby ? "OPENFUSE_EMBY_PASSWORD" : "OPENFUSE_JELLYFIN_PASSWORD"]
                ?? self.value(after: "--jellyfin-pass", in: arguments)
                ?? self.value(after: "--emby-pass", in: arguments) ?? ""
            let name = self.value(after: "--jellyfin-name", in: arguments)
                ?? self.value(after: "--emby-name", in: arguments)
                ?? (isEmby ? "Emby" : "Jellyfin")
            let itemID = self.value(after: "--jellyfin-item", in: arguments)
            let mediaID = self.value(after: "--jellyfin-media", in: arguments)
            let detailID = self.value(after: "--jellyfin-detail", in: arguments)
            let detailEpisodeID = self.value(after: "--jellyfin-episode", in: arguments)
            let detailSeasonID = self.value(after: "--jellyfin-season", in: arguments)
            Task { @MainActor in
                guard let source = await model.addJellyfinSource(
                    name: name,
                    urlText: baseURL.absoluteString,
                    username: user,
                    password: password,
                    serverKind: serverKind
                ) else {
                    self.scheduleQuitOnly(arguments: arguments)
                    return
                }
                if arguments.contains("--jellyfin-scan") || arguments.contains("--emby-scan") {
                    await model.scanJellyfinSource(source)
                    self.finishLibraryLaunch(model: model, arguments: arguments)
                    return
                }
                if let detailID {
                    model.setJellyfinDetailSelection(
                        source: source,
                        detailItemID: detailID,
                        seasonID: detailSeasonID,
                        episodeID: detailEpisodeID,
                        mediaSourceID: mediaID
                    )
                    model.browseJellyfin(source)
                } else if let itemID, !arguments.contains("--jellyfin-browse") {
                    await model.openJellyfinItem(source: source, itemID: itemID, preferredMediaSourceID: mediaID)
                } else {
                    model.browseJellyfin(source)
                }
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {
                    Task { @MainActor in
                        if let itemID {
                            await model.openJellyfinItem(source: source, itemID: itemID, preferredMediaSourceID: mediaID)
                        }
                    }
                })
            }
            return
        }

        let localPath = value(after: "--open", in: arguments)
        let webdavURL = value(after: "--webdav-url", in: arguments)
        guard localPath != nil || webdavURL != nil else {
            traceLaunch("no media launch; scheduling quit")
            scheduleQuitOnly(arguments: arguments)
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if let localPath {
                model.open(url: URL(fileURLWithPath: localPath))
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {
                    model.open(url: URL(fileURLWithPath: localPath))
                })
                return
            }

            guard let webdavURL, let baseURL = URL(string: webdavURL) else {
                self.scheduleQuitOnly(arguments: arguments)
                return
            }
            let user = self.value(after: "--webdav-user", in: arguments)
                ?? ProcessInfo.processInfo.environment["OPENFUSE_WEBDAV_USER"] ?? ""
            let password = ProcessInfo.processInfo.environment["OPENFUSE_WEBDAV_PASSWORD"]
                ?? self.value(after: "--webdav-pass", in: arguments) ?? ""
            let name = self.value(after: "--webdav-name", in: arguments) ?? "WebDAV"
            let remotePath = self.value(after: "--webdav-path", in: arguments)
            let browseOnly = remotePath == nil || arguments.contains("--webdav-browse")
            // Same switch the Add Source sheet offers, so the acceptance run can
            // create a «仅本次会话» source without synthetic clicks.
            let sessionOnly = arguments.contains("--webdav-session-only")

            Task { @MainActor in
                guard let outcome = await model.addSource(
                    name: name,
                    urlText: baseURL.absoluteString,
                    username: user,
                    password: password,
                    rememberInKeychain: !sessionOnly
                ) else {
                    self.scheduleQuitOnly(arguments: arguments)
                    return
                }
                let source = outcome.source
                if arguments.contains("--webdav-scan") {
                    await model.scanWebDAVSource(source)
                    self.finishLibraryLaunch(model: model, arguments: arguments)
                    return
                }
                if browseOnly {
                    // Acceptance hook: start the browser deep in the tree so a
                    // screenshot can prove the breadcrumb only ever shows one
                    // segment per path element.
                    if let startPath = self.value(after: "--webdav-browse-path", in: arguments) {
                        model.setWebDAVPath(RemotePath.stack(startPath), for: source)
                    }
                    model.browse(source)
                } else if let remotePath {
                    await model.openRemote(source: source, path: remotePath)
                }
                self.scheduleAutomation(model: model, arguments: arguments, reopen: {
                    Task { @MainActor in await model.openRemote(source: source, path: remotePath ?? "") }
                })
            }
        }
    }

    private func finishLibraryLaunch(model: AppModel, arguments: [String]) {
        if let search = value(after: "--library-search", in: arguments) {
            model.librarySearch = search
        }
        if let sort = value(after: "--library-sort", in: arguments),
           let parsed = LibrarySort(rawValue: sort) {
            model.librarySort = parsed
        }
        if let filter = value(after: "--library-filter", in: arguments) {
            model.libraryKindFilter = filter == "movie" ? .movie : (filter == "series" ? .series : nil)
        }
        if let watch = value(after: "--library-watch", in: arguments),
           let parsed = LibraryWatchFilter(rawValue: watch) {
            model.libraryWatchFilter = parsed
        }
        if let resolution = value(after: "--library-resolution", in: arguments),
           let parsed = LibraryResolutionFilter(rawValue: resolution) {
            model.libraryResolutionFilter = parsed
        }
        if arguments.contains("--library-spoiler") {
            UserDefaults.standard.set(true, forKey: "openfuse.spoilerProtection")
        }
        if let query = value(after: "--library-work", in: arguments),
           let work = model.findWork(matching: query) {
            model.route = .library(work)
        }
        if let report = value(after: "--library-report", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                model.writeLibraryReport(to: URL(fileURLWithPath: report))
            }
        }
        scheduleQuitOnly(arguments: arguments)
    }

    private func scheduleAutomation(model: AppModel, arguments: [String], reopen: @escaping () -> Void) {
        if let sequence = value(after: "--resume-sequence", in: arguments) {
            let first = model.recent.first { ($0.displayTitle ?? "").contains("S01E08") }
            let second = model.recent.first { ($0.displayTitle ?? "").contains("S01E07") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if let first { model.resume(first) }
            }
            if sequence == "double" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    if let first { model.resume(first) }
                }
            } else if sequence == "cancel-switch" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    model.cancelLoading()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    if let second { model.resume(second) }
                }
            }
        }

        // Acceptance hook: open another file while the first one is still
        // opening, i.e. the "pick a different episode during loading" case.
        if let switchPath = value(after: "--switch-to", in: arguments),
           let delay = value(after: "--switch-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                model.open(url: URL(fileURLWithPath: switchPath))
            }
        }
        if arguments.contains("--folder-list") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                model.player?.showFolderList = true
            }
        }
        if let needle = value(after: "--folder-select", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if let video = model.player?.folderVideos.first(where: { $0.fileName.contains(needle) }) {
                    model.player?.onSelectFolderVideo?(video)
                }
            }
        }
        if let needle = value(after: "--select-subtitle", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                if let track = model.player?.subtitleTracks.first(where: { $0.displayName.contains(needle) }) {
                    model.player?.selectSubtitle(track)
                }
            }
        }
        if let delay = value(after: "--sub-delay", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                model.player?.setSubtitleDelay(delay)
            }
        }
        if let seek = value(after: "--seek", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                model.player?.seek(to: seek)
            }
        }
        // Same call as a click on the "连接中断" panel.
        if let retry = value(after: "--retry-stream-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + retry) {
                model.player?.play(userInitiated: true)
            }
        }
        if let subtitleTag = value(after: "--subtitle", in: arguments) {
            model.player?.selectSubtitle(language: subtitleTag, attempts: 10)
        }
        if let rescan = value(after: "--rescan-local", in: arguments) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                model.startLocalScan(URL(fileURLWithPath: rescan))
            }
        }
        if let freezeAt = value(after: "--freeze-at", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                model.player?.freeze(at: freezeAt)
            }
        }
        if arguments.contains("--fullscreen") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                model.player?.toggleFullScreen()
            }
        }
        if arguments.contains("--reopen-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                model.closePlayer()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) {
                reopen()
            }
        }
        // Acceptance hooks for the close-return-route script. `--close-after`
        // closes exactly like the close button, without reopening anything, so
        // the page the player came back to is what the route log records.
        if let closeAfter = value(after: "--close-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + closeAfter) {
                model.closePlayer()
            }
        }
        if let cancelAfter = value(after: "--cancel-loading-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + cancelAfter) {
                model.cancelLoading()
            }
        }
        if let retryAfter = value(after: "--retry-loading-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + retryAfter) {
                model.retryLoading()
            }
        }
        if let capture = value(after: "--capture", in: arguments) {
            let captureAfter = value(after: "--capture-after", in: arguments).flatMap(Double.init) ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + captureAfter) {
                model.player?.captureScreenshot(to: URL(fileURLWithPath: capture))
                if let report = self.value(after: "--report", in: arguments) {
                    model.writeTestReport(to: URL(fileURLWithPath: report))
                }
            }
        } else if let report = value(after: "--report", in: arguments) {
            let captureAfter = value(after: "--capture-after", in: arguments).flatMap(Double.init) ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + captureAfter) {
                model.writeTestReport(to: URL(fileURLWithPath: report))
            }
        }
        if let quitAfter = value(after: "--quit-after", in: arguments).flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) {
                self.finishAcceptanceQuit()
            }
        }
    }

    private func scheduleQuitOnly(arguments: [String]) {
        if let quitAfter = value(after: "--quit-after", in: arguments).flatMap(Double.init) {
            traceLaunch("quit scheduled in \(quitAfter)s")
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) {
                self.traceLaunch("quitting")
                self.finishAcceptanceQuit()
            }
        }
    }

    /// An open sheet keeps `terminate` from finishing. Snapshot the report
    /// first, then drop the sheets and quit on the next turn.
    private func finishAcceptanceQuit() {
        if let report = value(after: "--report-on-quit", in: CommandLine.arguments) {
            let url = URL(fileURLWithPath: report)
            if !FileManager.default.fileExists(atPath: url.path) {
                AppModel.shared.writeTestReport(to: url)
            }
        }
        let model = AppModel.shared
        model.player?.finishSession()
        model.showAddSource = false
        model.showAddJellyfin = false
        model.showSettings = false
        model.passwordUpdateSource = nil
        model.showSeekPrompt = false
        for window in NSApp.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
        }
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.count > index + 1 else { return nil }
        return arguments[index + 1]
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    /// A stale loading route (nothing in flight, no error to show) must fall
    /// back to the home page instead of an endless spinner.
    private var showsLoading: Bool {
        model.route == .loading && PlaybackLoadingState.showsLoadingPage(
            isLoading: model.isLoadingPlayback,
            error: model.loadingError
        )
    }

    var body: some View {
        Group {
            if model.route == .player, let player = model.player {
                PlayerView(player: player)
                    .bareTitleBar()
            } else if showsLoading {
                PlayerLoadingView()
                    .bareTitleBar()
            } else {
                // One shell for every browsing page, so the sidebar keeps its
                // width, scroll position and collapsed state across routes.
                MainShellView { page }
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $model.showSeekPrompt) {
            SeekPromptSheet()
        }
        // A route swap replaces the whole window; without an announcement the
        // screen-reader user stays on a view that no longer exists.
        .onChange(of: model.routeDescription) { _, description in
            AccessibilityAnnouncer.announce(description)
        }
    }
}

private extension RootView {
    @ViewBuilder
    var page: some View {
        switch model.route {
        case .browser(let source):
            WebDAVBrowserView(source: source).id(source.id)
        case .jellyfinBrowser(let source):
            JellyfinBrowserView(source: source).id(source.id)
        case .plexBrowser(let source):
            PlexBrowserView(source: source).id(source.id)
        case .library(let work):
            LibraryDetailView(work: work).id(work.id)
        case .home, .player, .loading:
            HomeView(destination: model.sidebarDestination)
        }
    }
}

struct SeekPromptSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(
            title: "跳转到时间",
            subtitle: "输入 mm:ss、h:mm:ss 或秒数，例如 05:00。",
            systemImage: "clock.arrow.circlepath",
            width: 380
        ) {
            TextField("时间", text: $model.seekPromptText, prompt: Text("05:00"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .padding(.horizontal, 24)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
            .keyboardShortcut(.cancelAction)
            Button("跳转") { model.performSeekPrompt() }
            .keyboardShortcut(.defaultAction)
        }
    }
}

enum SourceRemoval: Identifiable {
    case webdav(WebDAVSource)
    case jellyfin(JellyfinSource)
    case plex(PlexSource)
    case smb(SMBSource)

    var id: String {
        switch self {
        case .webdav(let source): return "webdav-\(source.id)"
        case .jellyfin(let source): return "jellyfin-\(source.id)"
        case .plex(let source): return "plex-\(source.id)"
        case .smb(let source): return "smb-\(source.id)"
        }
    }

    var name: String {
        switch self {
        case .webdav(let source): return source.name
        case .jellyfin(let source): return source.name
        case .plex(let source): return source.name
        case .smb(let source): return source.name
        }
    }
}

enum Timecode {
    static func long(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d 分钟", max(1, total / 60))
    }

    static func short(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}


struct AddPlexSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = "Plex"
    @State private var url = "http://127.0.0.1:32400"
    @State private var token = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(
            title: "添加 Plex",
            subtitle: "输入服务器地址与 X-Plex-Token；token 只保存在 Keychain。",
            systemImage: "play.rectangle.on.rectangle",
            width: 520
        ) {
            Form {
                TextField("名称", text: $name)
                TextField("服务器地址", text: $url)
                SecureField("X-Plex-Token", text: $token)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button {
                saving = true
                errorMessage = nil
                Task {
                    let ok = await model.addPlexSource(name: name, urlText: url, token: token)
                    saving = false
                    if ok {
                        dismiss()
                    } else {
                        errorMessage = model.statusMessage ?? "添加失败，请检查地址与 token"
                    }
                }
            } label: {
                CredentialForm.SubmitLabel(title: "添加并扫描", busy: saving)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(saving || token.isEmpty || url.isEmpty)
        }
        .protectTypedCredentials(!token.isEmpty)
    }
}


struct AddSMBSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = "SMB"
    @State private var server = "127.0.0.1"
    @State private var port = "445"
    @State private var share = ""
    @State private var username = ""
    @State private var password = ""
    @State private var basePath = ""
    @State private var saving = false
    @State private var errorMessage: String?

    /// `Int(port) ?? 445` used to swallow a typo silently and connect on 445.
    private var validPort: Bool {
        guard let value = Int(port.trimmingCharacters(in: .whitespaces)) else { return false }
        return (1...65535).contains(value)
    }

    var body: some View {
        SheetScaffold(
            title: "添加 SMB",
            subtitle: "SMB2/3 来源；密码只保存在 Keychain。首次播放会把文件缓存到本地。",
            systemImage: "externaldrive.connected.to.line.below",
            width: 540
        ) {
            Form {
                TextField("名称", text: $name)
                TextField("服务器", text: $server)
                TextField("端口", text: $port)
                TextField("共享名", text: $share)
                TextField("用户名", text: $username)
                SecureField("密码", text: $password)
                TextField("子目录（可选）", text: $basePath)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            if !validPort {
                Text("端口必须是 1–65535 之间的数字")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 24)
            }
            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button {
                saving = true
                errorMessage = nil
                Task {
                    let source = await model.addSMBSource(
                        name: name,
                        server: server,
                        port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 445,
                        share: share,
                        username: username,
                        password: password,
                        basePath: basePath
                    )
                    saving = false
                    if source != nil {
                        dismiss()
                    } else {
                        errorMessage = model.statusMessage ?? "连接失败，请检查服务器、共享名与凭据"
                    }
                }
            } label: {
                CredentialForm.SubmitLabel(title: "连接并扫描", busy: saving)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(saving || share.isEmpty || !validPort)
        }
        .protectTypedCredentials(!share.isEmpty || !username.isEmpty || !password.isEmpty)
    }
}

import AppKit
import OpenFuseCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTheme.storageKey) private var appearance = AppTheme.system.rawValue
    @AppStorage(MetadataLanguage.settingsKey) private var metadataLanguage = MetadataLanguage.systemIdentifier
    @AppStorage(MetadataPrefetchController.enabledKey) private var downloadsMetadata = true
    @AppStorage(UpdateChecker.autoCheckEnabledKey) private var autoCheckUpdates = true
    @AppStorage(PlaybackCachePreference.defaultsKey) private var playbackCache = PlaybackCachePreference.automatic.rawValue
    @ObservedObject private var updater = UpdateChecker.shared
    @State private var copiedInstallCommand = false
    @State private var switchTarget: JellyfinSource?
    /// The 来源 section's credential sheets. Plex tokens and SMB passwords used
    /// to be write-once: expiring them meant removing the source (which also
    /// deletes its library index) and adding it again.
    @State private var plexTarget: PlexSource?
    @State private var smbTarget: SMBSource?
    @State private var pendingRemoval: SourceRemoval?

    private var appearanceBinding: Binding<String> {
        Binding(
            get: { appearance },
            set: { value in
                appearance = value
                if let theme = AppTheme(rawValue: value) { theme.apply() }
            }
        )
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// One line under the language picker: which language is in effect right
    /// now, and whether macOS or the user chose it.
    private var metadataLanguageStatus: String {
        if metadataLanguage == MetadataLanguage.systemIdentifier {
            let system = MetadataLanguage.current().identifier
            return "跟随系统：\(MetadataLanguage.displayName(for: system))（macOS 首选语言）"
        }
        return "当前：\(MetadataLanguage.displayName(for: metadataLanguage))"
    }

    private var cacheTargetText: String {
        let config = PlaybackCacheConfiguration.current(isMobile: false)
        return "\(PlaybackCacheConfiguration.durationText(config.seconds)) · 内存上限 \(config.maxBytes / 1_048_576) MB"
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(Theme.secondary)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("设置")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 4)

            Form {
                Section("外观") {
                    Picker("主题", selection: appearanceBinding) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.label).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    caption("播放器始终使用深色背景。")
                }
                Section("影视资料") {
                    Picker("资料语言", selection: $metadataLanguage) {
                        Text("跟随系统").tag(MetadataLanguage.systemIdentifier)
                        ForEach(MetadataLanguage.selectableIdentifiers, id: \.self) { id in
                            Text(MetadataLanguage.displayName(for: id)).tag(id)
                        }
                    }
                    caption(metadataLanguageStatus + "\n决定简介、标题和集名的语种。切换后已打开的目录会按新语言重新获取资料。")
                        .onChange(of: metadataLanguage) { _, _ in model.metadataPrefetch.languageDidChange() }
                    Toggle("自动下载影视资料", isOn: $downloadsMetadata)
                        .onChange(of: downloadsMetadata) { _, isOn in
                            isOn ? model.metadataPrefetch.enqueueAll() : model.metadataPrefetch.cancel()
                        }
                    caption("添加来源后在后台下载简介、海报和每集标题，之后每天更新一次。WebDAV 和 SMB 只向公开影视网站查询片名和年份，不会发送服务器地址或文件路径。")
                }
                Section("播放") {
                    Picker("网络预缓存", selection: $playbackCache) {
                        ForEach(PlaybackCachePreference.allCases) { choice in
                            Text(choice.label).tag(choice.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("当前目标", value: cacheTargetText)
                    caption("自动按设备内存选择 2–5 分钟前向缓存，并限制内存占用（高码率片源会先触及内存上限）。对之后开始播放或切换剧集的 libmpv 网络播放生效。")
                }
                Section("来源") {
                    // The one place users expect to find connections instead of
                    // only seeing them on the home page — and the only place
                    // credentials can be replaced without deleting the source.
                    sourceRows
                }
                Section("关于") {
                    LabeledContent("版本") {
                        HStack(spacing: 8) {
                            Text(appVersion)
                                .foregroundStyle(Theme.secondary)
                                .monospacedDigit()
                            Button(updater.isChecking ? "检查中…" : "检查更新") {
                                updater.check()
                            }
                            .disabled(updater.isChecking)
                        }
                    }
                    Toggle("自动检查更新", isOn: $autoCheckUpdates)
                    caption("每天启动时自动向 GitHub 查询一次最新 Release，只比较版本号，不会自动下载或安装。")
                    updateStatus
                    LabeledContent("播放引擎", value: "libmpv（随安装包附带）")
                    if let releases = URL(string: "https://github.com/kaiwenyao/openfuse/releases") {
                        Link("GitHub Releases", destination: releases)
                    }
                    if let thirdParty = URL(string: "https://github.com/kaiwenyao/openfuse/blob/main/Docs/THIRD-PARTY.md") {
                        Link("第三方组件", destination: thirdParty)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 600, height: 620)
        .sheet(item: $switchTarget) { source in
            JellyfinUserSwitchSheet(source: source)
                .environmentObject(model)
        }
        .sheet(item: $plexTarget) { source in
            PlexTokenSheet(source: source)
                .environmentObject(model)
        }
        .sheet(item: $smbTarget) { source in
            SMBPasswordSheet(source: source)
                .environmentObject(model)
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pendingRemoval {
                Button("移除", role: .destructive) {
                    remove(pendingRemoval)
                    self.pendingRemoval = nil
                }
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("只移除本机记录，不会删除服务器上的任何文件。该来源的媒体库索引会一起删除。")
        }
    }
}

private struct JellyfinUserSwitchSheet: View {
    let source: JellyfinSource
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(
            title: "切换 Jellyfin 用户",
            subtitle: "\(source.name) · \(source.baseURL.absoluteString)",
            systemImage: "person.crop.circle",
            width: 460
        ) {
            Form {
                TextField("用户名", text: $username)
                SecureField("密码", text: $password)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("切换并重新扫描") {
                busy = true
                errorMessage = nil
                Task {
                    let switched = await model.switchJellyfinUser(
                        source,
                        username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                        password: password
                    )
                    busy = false
                    // Stay open on failure so the password can be retyped.
                    // This used to dismiss unconditionally and leave the
                    // reason in a toast that expired after 6 s.
                    if switched != nil {
                        dismiss()
                    } else {
                        errorMessage = model.statusMessage ?? "切换失败，请检查用户名与密码"
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || username.isEmpty)
        }
        .onAppear { username = source.username }
        .onChange(of: errorMessage) { _, value in
            if let value { AccessibilityAnnouncer.announce(value, priority: .critical) }
        }
    }
}

// MARK: - 来源 rows

private extension SettingsView {
    @ViewBuilder
    var updateStatus: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                caption("正在从 GitHub 查询最新版本…")
            }
        case .upToDate(let latest):
            Label("已是最新版本（GitHub 最新 v\(latest)）。", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        case .updateAvailable(let latest, let pageURL):
            VStack(alignment: .leading, spacing: 8) {
                Text("发现新版本 v\(latest)（当前 v\(appVersion)）")
                    .fontWeight(.medium)
                HStack(spacing: 8) {
                    Link("打开发布页", destination: pageURL)
                    Button(copiedInstallCommand ? "已复制" : "复制安装命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(UpdateChecker.installCommand, forType: .string)
                        copiedInstallCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedInstallCommand = false }
                    }
                }
                caption("在终端粘贴运行安装命令即可升级；升级会复用本地签名身份，钥匙串访问权限保持不变。")
            }
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(Theme.danger)
        }
    }

    @ViewBuilder
    var sourceRows: some View {
        if model.sources.isEmpty && model.jellyfinSources.isEmpty
            && model.plexSources.isEmpty && model.smbSources.isEmpty {
            Text("还没有添加任何来源。")
                .font(.callout)
                .foregroundStyle(Theme.secondary)
        }
        ForEach(model.sources) { source in
            row(
                name: source.name,
                detail: source.baseURL.absoluteString,
                browse: { model.browse(source) },
                credential: ("更新密码…", { model.requestPasswordUpdate(for: source) }),
                remove: { pendingRemoval = .webdav(source) }
            )
        }
        ForEach(model.jellyfinSources) { source in
            row(
                name: source.name,
                detail: "\(source.username) · \(source.baseURL.absoluteString)",
                browse: { model.browseJellyfin(source) },
                credential: ("切换用户…", { switchTarget = source }),
                remove: { pendingRemoval = .jellyfin(source) }
            )
        }
        ForEach(model.plexSources) { source in
            row(
                name: source.name,
                detail: source.baseURL.absoluteString,
                browse: { model.browsePlex(source) },
                credential: ("更新 token…", { plexTarget = source }),
                remove: { pendingRemoval = .plex(source) }
            )
        }
        ForEach(model.smbSources) { source in
            row(
                name: source.name,
                detail: "smb://\(source.server):\(source.port)/\(source.share)",
                browse: nil,
                credential: ("更新密码…", { smbTarget = source }),
                remove: { pendingRemoval = .smb(source) }
            )
        }
    }

    func row(
        name: String,
        detail: String,
        browse: (() -> Void)?,
        credential: (title: String, action: () -> Void),
        remove: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let browse {
                Button("浏览", action: browse)
                    .buttonStyle(.borderless)
            }
            Button(credential.title, action: credential.action)
                .buttonStyle(.borderless)
            Button(role: .destructive, action: remove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("移除来源（不删除服务器内容）")
            .accessibilityLabel("移除 \(name)")
        }
    }

    var removalTitle: String {
        switch pendingRemoval {
        case .some(.webdav(let source)): return "移除 \(source.name)？"
        case .some(.jellyfin(let source)): return "移除 \(source.name)？"
        case .some(.plex(let source)): return "移除 \(source.name)？"
        case .some(.smb(let source)): return "移除 \(source.name)？"
        case .none: return "移除来源？"
        }
    }

    func remove(_ target: SourceRemoval) {
        switch target {
        case .webdav(let source): model.removeSource(source)
        case .jellyfin(let source): model.removeJellyfinSource(source)
        case .plex(let source): model.removePlexSource(source)
        case .smb(let source): model.removeSMBSource(source)
        }
    }
}

/// Replaces an expired Plex token in place.
private struct PlexTokenSheet: View {
    let source: PlexSource
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var token = ""
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(
            title: "更新 \(source.name) 的 token",
            subtitle: "\(source.baseURL.absoluteString)",
            systemImage: "key.fill",
            width: 460
        ) {
            Form {
                SecureField("X-Plex-Token", text: $token)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                busy = true
                errorMessage = nil
                Task {
                    let ok = await model.updatePlexToken(source, token: token)
                    busy = false
                    if ok { dismiss() } else { errorMessage = model.statusMessage ?? "token 无效" }
                }
            } label: {
                CredentialForm.SubmitLabel(title: "验证并保存", busy: busy)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || token.isEmpty)
        }
    }
}

/// Replaces a rotated SMB password in place.
private struct SMBPasswordSheet: View {
    let source: SMBSource
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        SheetScaffold(
            title: "更新 \(source.name) 的密码",
            subtitle: "smb://\(source.server):\(source.port)/\(source.share) · \(source.username)",
            systemImage: "key.fill",
            width: 480
        ) {
            Form {
                SecureField("密码", text: $password)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                busy = true
                errorMessage = nil
                Task {
                    let ok = await model.updateSMBPassword(source, password: password)
                    busy = false
                    if ok { dismiss() } else { errorMessage = model.statusMessage ?? "密码无效" }
                }
            } label: {
                CredentialForm.SubmitLabel(title: "验证并保存", busy: busy)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || password.isEmpty)
        }
    }
}

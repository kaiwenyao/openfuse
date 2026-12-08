import OpenFuseCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTheme.storageKey) private var appearance = AppTheme.system.rawValue
    @AppStorage(MetadataLanguage.settingsKey) private var metadataLanguage = MetadataLanguage.systemIdentifier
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("设置")
                        .font(.system(size: 20, weight: .semibold))
                    Text("外观与资料语言即时生效；媒体资料由公共服务或服务器提供，无需配置密钥。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Form {
                Section("外观") {
                    Picker("主题", selection: appearanceBinding) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.label).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("默认跟随系统；也可以固定为明亮或深色。播放器始终使用深色背景。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Section("影视资料") {
                    Picker("资料语言", selection: $metadataLanguage) {
                        Text("跟随系统").tag(MetadataLanguage.systemIdentifier)
                        ForEach(MetadataLanguage.selectableIdentifiers, id: \.self) { id in
                            Text(MetadataLanguage.displayName(for: id)).tag(id)
                        }
                    }
                    Text(metadataLanguageStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                    Text("决定简介、标题和集名的语种。切换后已打开的目录会按新语言重新获取资料。")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Section("来源") {
                    // The one place users expect to find connections instead of
                    // only seeing them on the home page — and the only place
                    // credentials can be replaced without deleting the source.
                    sourceRows
                }
                Section("关于") {
                    Text("OpenFuse \(appVersion)")
                    Text("播放引擎 libmpv 随安装包附带，无需 Homebrew")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                    if let releases = URL(string: "https://github.com/kaiwenyao/openfuse/releases") {
                        Link("GitHub Releases", destination: releases)
                    }
                    if let thirdParty = URL(string: "https://github.com/kaiwenyao/openfuse/blob/main/Docs/THIRD-PARTY.md") {
                        Link("第三方组件", destination: thirdParty)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .padding(22)
        .frame(width: 560)
        .background(Theme.background)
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
        VStack(alignment: .leading, spacing: 14) {
            Text("切换 Jellyfin 用户")
                .font(.system(size: 17, weight: .semibold))
            Text("\(source.name) · \(source.baseURL.absoluteString)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondary)
            TextField("用户名", text: $username)
            SecureField("密码", text: $password)
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if busy { ProgressView().controlSize(.small) }
            HStack {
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
        }
        .padding(22)
        .frame(width: 420)
        .background(Theme.background)
        .onAppear { username = source.username }
        .onChange(of: errorMessage) { _, value in
            if let value { AccessibilityAnnouncer.announce(value, priority: .critical) }
        }
    }
}

// MARK: - 来源 rows

private extension SettingsView {
    @ViewBuilder
    var sourceRows: some View {
        if model.sources.isEmpty && model.jellyfinSources.isEmpty
            && model.plexSources.isEmpty && model.smbSources.isEmpty {
            Text("还没有添加任何来源。")
                .font(Theme.Font.caption)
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
                    .font(Theme.Font.monoCaption)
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
        VStack(alignment: .leading, spacing: 14) {
            Text("更新 \(source.name) 的 token")
                .font(.system(size: 17, weight: .semibold))
            Text(source.baseURL.absoluteString)
                .font(Theme.Font.monoCaption)
                .foregroundStyle(Theme.secondary)
            SecureField("X-Plex-Token", text: $token)
            CredentialForm.ErrorLine(message: errorMessage)
            HStack {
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
        .padding(22)
        .frame(width: 440)
        .background(Theme.background)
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
        VStack(alignment: .leading, spacing: 14) {
            Text("更新 \(source.name) 的密码")
                .font(.system(size: 17, weight: .semibold))
            Text("smb://\(source.server):\(source.port)/\(source.share) · \(source.username)")
                .font(Theme.Font.monoCaption)
                .foregroundStyle(Theme.secondary)
            SecureField("密码", text: $password)
            CredentialForm.ErrorLine(message: errorMessage)
            HStack {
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
        .padding(22)
        .frame(width: 460)
        .background(Theme.background)
    }
}

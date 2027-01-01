import OpenFuseData
import SwiftUI

struct MobileSourcesView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @State private var addKind: SourceKind?
    @State private var errorText: String?
    @State private var browsing: WebDAVSource?
    @State private var jellyfinBrowsing: JellyfinSource?
    @State private var pendingBrowse: WebDAVSource?
    @State private var passwordTarget: WebDAVSource?
    @State private var switchTarget: JellyfinSource?
    @State private var webdavRemoval: WebDAVSource?
    @State private var jellyfinRemoval: JellyfinSource?

    enum SourceKind: String, Identifiable {
        case webdav
        case jellyfin
        case emby

        var id: String { rawValue }
        var title: String {
            switch self {
            case .webdav: return "WebDAV"
            case .jellyfin: return "Jellyfin"
            case .emby: return "Emby"
            }
        }
    }

    var body: some View {
        Form {
            Section("WebDAV / OpenList") {
                if model.webdavSources.isEmpty {
                    Text("尚未添加。支持 Basic Auth 的 WebDAV 目录。")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                }
                ForEach(model.webdavSources) { source in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(source.name).font(.headline)
                        Text(source.baseURL.absoluteString)
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                        Text(source.username)
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                        HStack(spacing: 12) {
                            Button("浏览目录") { browsing = source }
                            Button("扫描到媒体库") {
                                Task {
                                    do { try await model.scanWebDAV(source) }
                                    catch { errorText = model.status ?? error.localizedDescription }
                                }
                            }
                        }
                        .font(.callout)
                        HStack(spacing: 12) {
                            Button("更新密码…") { passwordTarget = source }
                            Button("更新影视资料") { model.startMetadataPrefetchIfNeeded(force: true) }
                        }
                        .font(.callout)
                        Button("移除来源…", role: .destructive) { webdavRemoval = source }
                            .font(.callout)
                    }
                    .padding(.vertical, 2)
                }
                Button {
                    addKind = .webdav
                } label: {
                    Label("添加 WebDAV", systemImage: "plus")
                }
            }

            Section("Jellyfin / Emby") {
                if model.jellyfinSources.isEmpty {
                    Text("尚未添加 Jellyfin 或 Emby 服务器。")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                }
                ForEach(model.jellyfinSources) { source in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(source.name).font(.headline)
                            Spacer(minLength: 8)
                            Text(source.serverKind == "emby" ? "Emby" : "Jellyfin")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MobileTheme.accent)
                        }
                        Text("\(source.username) · \(source.baseURL.absoluteString)")
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                        HStack(spacing: 12) {
                            Button("浏览媒体库") { jellyfinBrowsing = source }
                            Button("扫描到媒体库") {
                                Task {
                                    do { try await model.scanJellyfin(source) }
                                    catch { errorText = model.status ?? error.localizedDescription }
                                }
                            }
                        }
                        .font(.callout)
                        HStack(spacing: 12) {
                            Button("切换用户…") { switchTarget = source }
                            Button("更新影视资料") { model.startMetadataPrefetchIfNeeded(force: true) }
                        }
                        .font(.callout)
                        Button("移除…", role: .destructive) { jellyfinRemoval = source }
                            .font(.callout)
                    }
                    .padding(.vertical, 2)
                }
                Menu {
                    Button("添加 Jellyfin") { addKind = .jellyfin }
                    Button("添加 Emby") { addKind = .emby }
                } label: {
                    Label("添加 Jellyfin / Emby", systemImage: "plus")
                }
            }

            Section("本机文件") {
                Text("在「文件」标签页导入的视频，或通过 Mac Finder / iOS「文件」App → 我的 iPhone → OpenFuse 拷贝的视频（已开启 UIFileSharingEnabled 文件共享），都可以在「文件」标签页扫描。")
                    .font(.footnote)
                    .foregroundStyle(MobileTheme.secondary)
            }

            if model.metadataStatus != nil || model.metadataFraction != nil {
                Section("影视资料下载") {
                    if let status = model.metadataStatus {
                        Text(status).font(.footnote)
                    }
                    if let fraction = model.metadataFraction {
                        ProgressView(value: fraction)
                    }
                    Button("停止下载", role: .cancel) {
                        model.stopMetadataPrefetch()
                    }
                }
            }

            if let status = model.status {
                Section {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(MobileTheme.secondary)
                }
            }
            if let progressText = model.scanProgressText {
                Section("扫描进度") {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(progressText).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("取消") { model.cancelActiveScan() }.font(.footnote)
                    }
                }
            }

            if let errorText {
                Section {
                    Text(errorText)
                        .font(.callout)
                        .foregroundStyle(MobileTheme.danger)
                    Button("清除错误提示") { self.errorText = nil }
                        .font(.footnote)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("媒体来源")
        .navigationDestination(item: $browsing) { source in
            MobileWebDAVBrowserView(source: source)
                .environmentObject(model)
        }
        .navigationDestination(item: $jellyfinBrowsing) { source in
            MobileJellyfinBrowserView(source: source)
                .environmentObject(model)
        }
        .onChange(of: addKind?.id) { _, _ in
            guard addKind == nil, let source = pendingBrowse else { return }
            pendingBrowse = nil
            browsing = source
        }
        .sheet(item: $addKind) { kind in
            MobileAddSourceForm(kind: kind, onWebDAVSaved: { source in
                pendingBrowse = source
            })
            .environmentObject(model)
        }
        .sheet(item: $passwordTarget) { source in
            MobileWebDAVPasswordSheet(source: source)
                .environmentObject(model)
        }
        .sheet(item: $switchTarget) { source in
            MobileJellyfinSwitchSheet(source: source)
                .environmentObject(model)
        }
        .confirmationDialog(
            "移除来源？",
            isPresented: Binding(
                get: { webdavRemoval != nil },
                set: { if !$0 { webdavRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: webdavRemoval
        ) { source in
            Button("移除来源", role: .destructive) {
                model.removeWebDAV(source)
                webdavRemoval = nil
            }
            Button("取消", role: .cancel) { webdavRemoval = nil }
        } message: { _ in
            Text("只会移除本机保存的来源、媒体库索引和 Keychain 凭据，绝不会删除服务器上的任何文件。")
        }
        .confirmationDialog(
            "移除来源？",
            isPresented: Binding(
                get: { jellyfinRemoval != nil },
                set: { if !$0 { jellyfinRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: jellyfinRemoval
        ) { source in
            Button("移除来源", role: .destructive) {
                model.removeJellyfin(source)
                jellyfinRemoval = nil
            }
            Button("取消", role: .cancel) { jellyfinRemoval = nil }
        } message: { _ in
            Text("只会移除本机保存的来源、媒体库索引和 Keychain 凭据，绝不会删除服务器上的任何文件。")
        }
        .task {
            await startBrowseAcceptanceIfRequested()
        }
    }

    /// Simulator-only: prove a bad address stays unsaved, then open the root.
    private func startBrowseAcceptanceIfRequested() async {
        let env = ProcessInfo.processInfo.environment
        guard env["OPENFUSE_BROWSE_ACCEPTANCE"] == "1", browsing == nil else { return }
        let refused = await model.addWebDAV(
            name: "无效地址",
            urlText: "http://127.0.0.1:9/dav/",
            username: "u",
            password: "p"
        )
        model.acceptanceContext["connection"] = refused == nil ? (model.status ?? "failed") : "unexpected-success"
        print("BROWSE_PREFLIGHT connection=\(model.acceptanceContext["connection"] ?? "")")
        if env["OPENFUSE_BROWSE_EXPECT_AUTH"] == "1",
           let url = env["OPENFUSE_TEST_WEBDAV_URL"],
           let user = env["OPENFUSE_TEST_WEBDAV_USER"] {
            let denied = await model.addWebDAV(
                name: "错误密码",
                urlText: url,
                username: user,
                password: "definitely-wrong"
            )
            model.acceptanceContext["auth"] = denied == nil ? (model.status ?? "failed") : "unexpected-success"
            model.acceptanceContext["savedAfterAuthFailure"] = model.webdavSources.contains { $0.name == "错误密码" } ? "yes" : "no"
            print("BROWSE_PREFLIGHT auth=\(model.acceptanceContext["auth"] ?? "") saved=\(model.acceptanceContext["savedAfterAuthFailure"] ?? "")")
        }
        guard let url = env["OPENFUSE_TEST_WEBDAV_URL"],
              let user = env["OPENFUSE_TEST_WEBDAV_USER"],
              let password = env["OPENFUSE_TEST_WEBDAV_PASSWORD"] else { return }
        guard let source = await model.addWebDAV(
            name: "验收 WebDAV",
            urlText: url,
            username: user,
            password: password
        ) else {
            model.acceptanceContext["add"] = model.status ?? "failed"
            print("BROWSE_ADD_FAIL \(model.status ?? "")")
            return
        }
        model.acceptanceContext["add"] = "ok"
        print("BROWSE_ADD_OK \(source.id)")
        browsing = source
    }
}

private struct MobileWebDAVPasswordSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let source: WebDAVSource
    @State private var password = ""
    @State private var isSaving = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("更新 \(source.name) 的密码") {
                    SecureField("新密码", text: $password)
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(MobileTheme.danger)
                    }
                }
            }
            .navigationTitle("更新密码")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "验证中…" : "保存") {
                        isSaving = true
                        errorText = nil
                        Task {
                            if await model.updateWebDAVPassword(source, password: password) {
                                dismiss()
                            } else {
                                errorText = model.status ?? "密码验证失败"
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || password.isEmpty)
                }
            }
        }
    }
}

private struct MobileJellyfinSwitchSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let source: JellyfinSource
    @State private var username: String
    @State private var password = ""
    @State private var showPassword = false
    @State private var isSaving = false
    @State private var errorText: String?

    init(source: JellyfinSource) {
        self.source = source
        _username = State(initialValue: source.username)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("切换 \(source.name) 用户") {
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Group {
                            if showPassword {
                                TextField("密码", text: $password)
                            } else {
                                SecureField("密码", text: $password)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                    }
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(MobileTheme.danger)
                    }
                }
            }
            .navigationTitle("切换用户")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "切换中…" : "切换") {
                        isSaving = true
                        errorText = nil
                        Task {
                            if await model.switchJellyfinUser(source, username: username, password: password) != nil {
                                dismiss()
                            } else {
                                errorText = model.status ?? "切换用户失败"
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || username.isEmpty || password.isEmpty)
                }
            }
        }
    }
}

private struct MobileAddSourceForm: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let kind: MobileSourcesView.SourceKind
    var onWebDAVSaved: (WebDAVSource) -> Void = { _ in }

    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var subpath = ""
    @State private var isSaving = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(kind.title) {
                    TextField("名称（可选）", text: $name)
                    TextField("服务器地址", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                                        HStack {
                        Group {
                            if showPassword {
                                TextField("密码", text: $password)
                            } else {
                                SecureField("密码", text: $password)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                    }
                    if kind == .webdav {
                        TextField("子目录（可选）", text: $subpath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    Text(kind == .webdav
                         ? "地址可填 https://… 或直接填域名（自动补 https://）；保存只验证连接，不自动整库扫描。若根目录挂着 OneDrive 等慢速云盘，建议「子目录」直接填到具体影片/剧集目录（例如 local/kaiwenyao），也可以添加后在目录页按需浏览直接播放。"
                         : "地址示例：https://jellyfin.example.com。验证通过后会自动扫描一次媒体库。凭据只保存在本机 iOS 钥匙串中。")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(MobileTheme.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("添加 \(kind.title)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        isSaving = true
                        errorText = nil
                        Task {
                            if kind == .webdav {
                                if let source = await model.addWebDAV(
                                    name: name,
                                    urlText: Self.join(url, subpath),
                                    username: username,
                                    password: password
                                ) {
                                    onWebDAVSaved(source)
                                    dismiss()
                                } else {
                                    errorText = model.status ?? "连接失败"
                                }
                            } else {
                                // Keep the form and typed password open on failure.
                                if await model.addJellyfin(
                                    name: name,
                                    urlText: url,
                                    username: username,
                                    password: password,
                                    serverKind: kind == .emby ? "emby" : nil
                                ) {
                                    dismiss()
                                } else {
                                    errorText = model.status ?? "登录失败"
                                }
                            }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.isEmpty || (kind == .webdav && password.isEmpty))
                }
            }
        }
    }

    /// Appends the optional sub-directory to the server URL, encoding each
    /// segment so Chinese folder names work.
    static func join(_ base: String, _ subpath: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = subpath.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        guard !extra.isEmpty else { return trimmed }
        var result = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        for segment in extra.split(separator: "/") {
            let encoded = String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
            result += "/" + encoded
        }
        return result
    }
}

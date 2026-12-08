import AppKit
import OpenFuseCore
import SwiftUI

struct JellyfinBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: JellyfinSource

    @State private var path: [JellyfinItem] = []
    @State private var entries: [JellyfinItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var jellyfinGridWidth: CGFloat = 0
    /// Roving focus across the library grid (see `GridFocus.swift`).
    @FocusState private var focusedEntryID: String?
    @State private var detailItemID: String?
    @State private var detailEpisodeID: String?

    private var currentParentID: String? { path.last?.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            if let detailItemID {
                JellyfinDetailPage(
                    source: source,
                    itemID: detailItemID,
                    initialEpisodeID: detailEpisodeID,
                    onBack: {
                        self.detailItemID = nil
                        self.detailEpisodeID = nil
                        model.setJellyfinDetailSelection(source: source, detailItemID: nil)
                    }
                )
            } else {
                content
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .onAppear {
            path = model.jellyfinPath(for: source)
            detailItemID = model.jellyfinDetailItemID(for: source)
            detailEpisodeID = model.jellyfinSelectedEpisodeID(for: source)
        }
        .onChange(of: path) { _, newValue in
            model.setJellyfinPath(newValue, for: source)
        }
        .task(id: currentParentID ?? "root") {
            guard detailItemID == nil else { return }
            await load()
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button {
                if detailItemID != nil {
                    detailItemID = nil
                    detailEpisodeID = nil
                    model.setJellyfinDetailSelection(source: source, detailItemID: nil)
                } else if path.isEmpty {
                    model.route = .home
                } else {
                    path.removeLast()
                }
            } label: {
                Image(systemName: (detailItemID == nil && path.isEmpty) ? "xmark" : "chevron.left")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Theme.elevated, in: Circle())
            }
            .buttonStyle(.plain)
            .help((detailItemID == nil && path.isEmpty) ? "关闭来源" : "返回上一级")
            .accessibilityLabel((detailItemID == nil && path.isEmpty) ? "关闭来源" : "返回上一级")

            VStack(alignment: .leading, spacing: 3) {
                Text(source.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                HStack(spacing: 6) {
                    Text(source.kind == "emby" ? "Emby 直连" : "Jellyfin 直连")
                    Text("·")
                    Text(source.baseURL.absoluteString)
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 4) {
                Button(source.name) {
                    detailItemID = nil
                    path = []
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondary)
                ForEach(Array(path.enumerated()), id: \.element.id) { index, item in
                    Text("/").foregroundStyle(Theme.secondary.opacity(0.6))
                    Button(item.name) {
                        detailItemID = nil
                        path = Array(path.prefix(through: index))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == path.count - 1 ? Theme.text : Theme.secondary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.panel, in: Capsule())
            .lineLimit(1)

            Button {
                Task { await load() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Theme.elevated, in: Circle())
            }
            .buttonStyle(.plain)
            .help("刷新")
            .accessibilityLabel("刷新内容")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            Spacer()
            ProgressView("正在读取 Jellyfin…")
                .foregroundStyle(Theme.secondary)
            Spacer()
        } else if let errorMessage, entries.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.secondary)
                Text(errorMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                Button("重试") { Task { await load() } }
                    .buttonStyle(.bordered)
            }
            Spacer()
        } else if entries.isEmpty {
            Spacer()
            Text("这个媒体库是空的")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
            Spacer()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    let paths = entries.map(\.id)
                    let columns = adaptiveColumnCount(width: jellyfinGridWidth, minimum: 190, spacing: 20)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 20, alignment: .top)],
                        alignment: .leading,
                        spacing: 24
                    ) {
                        ForEach(entries) { entry in
                            card(entry)
                                .id(entry.id)
                                .gridFocus(id: entry.id, paths: paths, columns: columns, focused: $focusedEntryID) { target in
                                    withAnimation(Theme.reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                                        proxy.scrollTo(target, anchor: .center)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: GridWidthKey.self, value: geo.size.width)
                        }
                    }
                    .onPreferenceChange(GridWidthKey.self) { jellyfinGridWidth = $0 }
                }
            }
        }
    }

    /// Library entries and episodes use 16:9 art; movies and show posters use
    /// 2:3. The aspect container belongs to the grid cell so a picture's
    /// intrinsic size can never stretch across neighbouring columns.
    private func cardAspect(_ entry: JellyfinItem) -> CGFloat {
        switch entry.itemType {
        case "Movie", "Series", "Season":
            return 2.0 / 3.0
        default:
            return 16.0 / 9.0
        }
    }

    private func card(_ entry: JellyfinItem) -> some View {
        Button {
            if entry.isFolder {
                guard !isLoading, path.last?.id != entry.id else { return }
                path.append(entry)
            } else if entry.isPlayable {
                detailItemID = entry.id
                detailEpisodeID = entry.itemType == "Episode" ? entry.id : nil
                model.setJellyfinDetailSelection(
                    source: source,
                    detailItemID: entry.id,
                    seasonID: entry.seasonID,
                    episodeID: detailEpisodeID
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.elevated)
                    if let imageURL = model.jellyfinImageURL(
                        source: source,
                        item: entry,
                        maxWidth: entry.itemType == "Movie" || entry.itemType == "Series" ? 400 : 640
                    ) {
                        RemoteImage(url: imageURL, maxPixelSize: 512) {
                            placeholderIcon(entry)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    } else {
                        placeholderIcon(entry)
                    }
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(cardAspect(entry), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if entry.isPlayable {
                        Text(entry.episodeLabel ?? (entry.productionYear.map(String.init) ?? "播放"))
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(9)
                    }
                }
                .clipped()

                Text(entry.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    // Two lines are always reserved so a wrapping title keeps
                    // the card the same height as the rest of its row.
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardHover(name: entry.name)
        .disabled(!entry.isFolder && !entry.isPlayable)
        .accessibilityLabel("\(entry.name) \(entry.subtitle)")
    }

    @ViewBuilder
    private func placeholderIcon(_ entry: JellyfinItem) -> some View {
        Image(systemName: entry.isFolder ? "folder.fill" : "film.fill")
            .font(.system(size: 28))
            .foregroundStyle(Theme.secondary)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            if let parent = currentParentID {
                entries = try await model.loadJellyfinItems(source: source, parentID: parent)
            } else {
                entries = try await model.loadJellyfinViews(source: source)
            }
        } catch {
            errorMessage = error.localizedDescription
            entries = []
        }
        isLoading = false
    }
}

struct AddJellyfinSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var serverKind = "jellyfin"
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var sessionOnly = CredentialStore.defaultMode == .session
    /// See `AddSourceSheet.cancelled`.
    @State private var cancelled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(serverKind == "emby" ? "添加 Emby" : "添加 Jellyfin")
                        .font(.system(size: 18, weight: .semibold))
                    Text("登录令牌默认存入本机 Keychain；密码本身不会写入任何文件。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") {
                    cancelled = true
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Form {
                Picker("类型", selection: $serverKind) {
                    Text("Jellyfin").tag("jellyfin")
                    Text("Emby").tag("emby")
                }
                .pickerStyle(.segmented)
                TextField("名称", text: $name, prompt: Text(serverKind == "emby" ? "例如：家里 Emby" : "例如：家里 Jellyfin"))
                TextField("服务器地址", text: $url, prompt: Text("http://192.168.1.10:8096"))
                    .textContentType(.URL)
                TextField("用户名", text: $username)
                SecureField("密码", text: $password)
                Toggle("仅本次会话（令牌不写入 Keychain）", isOn: $sessionOnly)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            CredentialForm.ErrorLine(message: errorMessage)

            HStack {
                Text("密码只用于本次登录；登录令牌保存在本机 Keychain，勾选「仅本次会话」则不保存。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await submit() }
                } label: {
                    CredentialForm.SubmitLabel(title: "登录并保存", busy: isBusy)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isBusy || url.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(Theme.background)
        .onAppear { scheduleAutofill() }
        .protectTypedCredentials(!url.isEmpty || !username.isEmpty || !password.isEmpty)
    }

    /// Acceptance hook (`OPENFUSE_ADD_JELLYFIN_AUTOFILL=名称|地址|用户|密码`).
    private func scheduleAutofill() {
        guard let raw = ProcessInfo.processInfo.environment["OPENFUSE_ADD_JELLYFIN_AUTOFILL"],
              !raw.isEmpty else { return }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else { return }
        name = parts[0]
        url = parts[1]
        username = parts[2]
        password = parts[3]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            Task { await submit() }
        }
    }

    private func submit() async {
        isBusy = true
        errorMessage = nil
        let source = await model.addJellyfinSource(
            name: name,
            urlText: url,
            username: username,
            password: password,
            serverKind: serverKind,
            rememberInKeychain: !sessionOnly
        )
        isBusy = false
        guard !cancelled else {
            if let source {
                model.showStatus("已添加 \(source.name)，可从侧栏打开")
            }
            return
        }
        if let source {
            dismiss()
            model.browseJellyfin(source)
        } else {
            errorMessage = model.statusMessage ?? "登录失败"
        }
    }
}

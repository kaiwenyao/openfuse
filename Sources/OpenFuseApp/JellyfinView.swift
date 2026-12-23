import AppKit
import OpenFuseCore
import SwiftUI

struct JellyfinBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: JellyfinSource

    @State private var path: [JellyfinItem] = []
    @State private var entries: [JellyfinItem] = []
    /// Busy from the click until the listing is on screen (or failed).
    @State private var folderLoad = FolderLoadState<[JellyfinItem]>()
    @State private var hasLoaded = false
    /// See `WebDAVBrowserView.focusToRestore`.
    @State private var focusToRestore: String?
    @State private var errorMessage: String?
    @State private var jellyfinGridWidth: CGFloat = 0
    /// Roving focus across the library grid (see `GridFocus.swift`).
    @FocusState private var focusedEntryID: String?
    @State private var detailItemID: String?
    @State private var detailEpisodeID: String?

    private var isLoading: Bool { folderLoad.isBusy }

    var body: some View {
        Group {
            if let detailItemID {
                JellyfinDetailPage(
                    source: source,
                    itemID: detailItemID,
                    initialEpisodeID: detailEpisodeID,
                    onBack: closeDetail
                )
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background.ignoresSafeArea())
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if detailItemID == nil, path.count > 1 { pathBar }
        }
        .navigationTitle(detailItemID != nil ? "" : (path.last?.name ?? source.name))
        .navigationSubtitle(detailItemID != nil || path.isEmpty ? "" : source.name)
        .toolbar { toolbar }
        .onAppear {
            path = model.jellyfinPath(for: source)
            detailItemID = model.jellyfinDetailItemID(for: source)
            detailEpisodeID = model.jellyfinSelectedEpisodeID(for: source)
            if detailItemID == nil { reload() }
        }
        .onChange(of: path) { _, newValue in
            model.setJellyfinPath(newValue, for: source)
        }
        .task(id: folderLoad.generation) { [generation = folderLoad.generation] in
            await load(generation)
        }
    }

    private var isAtRoot: Bool { detailItemID == nil && path.isEmpty }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                goBack()
            } label: {
                Label(backLabel, systemImage: "chevron.left")
            }
            .help(backLabel)
        }
        if detailItemID == nil {
            if let kind = folderLoad.request?.kind, kind != .enter {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.horizontal, 8)
                        .accessibilityLabel("正在读取目录")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    reload()
                } label: {
                    Label("刷新内容", systemImage: "arrow.clockwise")
                }
                .help("刷新")
                .disabled(isLoading)
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing: 5) {
            pathSegment(source.name, isCurrent: false) { leave(to: []) }
            ForEach(Array(path.enumerated()), id: \.element.id) { index, item in
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
                pathSegment(item.name, isCurrent: index == path.count - 1) {
                    leave(to: Array(path.prefix(through: index)))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .disabled(isLoading)
    }

    private func pathSegment(_ title: String, isCurrent: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.callout)
            .lineLimit(1)
            .foregroundStyle(isCurrent ? Theme.text : Theme.secondary)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            ProgressView("正在读取 \(source.kind == "emby" ? "Emby" : "Jellyfin")…")
                .foregroundStyle(Theme.secondary)
        } else if let errorMessage, entries.isEmpty {
            ContentUnavailableView {
                Label("无法读取媒体库", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { reload() }
                    .secondaryActionStyle()
                    .controlSize(.large)
            }
        } else if entries.isEmpty {
            ContentUnavailableView("这个媒体库是空的", systemImage: "rectangle.stack")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    let paths = entries.map(\.id)
                    let columns = adaptiveColumnCount(width: jellyfinGridWidth, minimum: gridMinimum, spacing: Metrics.posterSpacing)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: gridMinimum, maximum: gridMinimum + 50), spacing: Metrics.posterSpacing, alignment: .top)],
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
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: GridWidthKey.self, value: geo.size.width)
                        }
                    }
                    .onPreferenceChange(GridWidthKey.self) { jellyfinGridWidth = $0 }
                    .padding(.horizontal, Metrics.pageInset)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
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

    /// Posters are narrower than landscape cards.
    private var gridMinimum: CGFloat {
        entries.allSatisfy { cardAspect($0) < 1 } ? Metrics.posterMinimum : 210
    }

    private func card(_ entry: JellyfinItem) -> some View {
        Button {
            if entry.isFolder {
                let focus = focusedEntryID
                guard path.last?.id != entry.id,
                      folderLoad.enter(path + [entry], itemID: entry.id) else { return }
                focusToRestore = focus
                FolderAnnouncement.opening(entry.name)
            } else if entry.isPlayable, !isLoading {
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
                ArtworkBox(aspect: cardAspect(entry)) {
                    if let imageURL = model.jellyfinImageURL(
                        source: source,
                        item: entry,
                        maxWidth: entry.itemType == "Movie" || entry.itemType == "Series" ? 400 : 640
                    ) {
                        RemoteImage(url: imageURL, maxPixelSize: 512) { placeholder(entry) }
                    } else {
                        placeholder(entry)
                    }
                }
                .folderProgress(folderLoad.isLoading(entry.id))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    Text(entry.subtitle)
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .help(entry.name)
        .buttonStyle(.plain)
        .cardHover(name: entry.name)
        .disabled(!entry.isFolder && !entry.isPlayable)
        .folderBlocked(isLoading, isLoading: folderLoad.isLoading(entry.id))
        .accessibilityLabel("\(entry.name) \(entry.subtitle)")
    }

    private func placeholder(_ entry: JellyfinItem) -> some View {
        ArtworkPlaceholder(systemImage: entry.isFolder ? "folder" : "film")
    }

    /// Loads the folder on screen again.
    private func reload() {
        focusToRestore = focusedEntryID
        folderLoad.supersede(with: path, kind: .reload)
    }

    private func restoreFocus() {
        guard let focus = focusToRestore else { return }
        DispatchQueue.main.async { focusedEntryID = focus }
    }

    private func leave(to target: [JellyfinItem]) {
        guard !isLoading, target != path else { return }
        folderLoad.supersede(with: target, kind: .leave)
    }

    private func closeDetail() {
        detailItemID = nil
        detailEpisodeID = nil
        model.setJellyfinDetailSelection(source: source, detailItemID: nil)
        // The page was restored straight into the detail: the folder behind it
        // has never been listed.
        if !hasLoaded { reload() }
    }

    private var backLabel: String {
        if detailItemID == nil, folderLoad.request?.kind == .enter { return "取消打开" }
        return isAtRoot ? "关闭来源" : "返回上一级"
    }

    /// See `WebDAVBrowserView.goBack`.
    private func goBack() {
        guard detailItemID == nil else { return closeDetail() }
        switch folderLoad.backStep(current: path) {
        case .cancel:
            folderLoad.cancel()
            FolderAnnouncement.cancelled()
            restoreFocus()
        case .up(let target):
            if target.isEmpty {
                model.route = .home
            } else {
                folderLoad.supersede(with: Array(target.dropLast()), kind: .leave)
            }
        }
    }

    /// Path and entries change together once the listing has arrived, so a
    /// cancelled or late request leaves the folder on screen untouched.
    private func load(_ generation: Int) async {
        guard let request = folderLoad.request, request.id == generation else { return }
        let result: Result<[JellyfinItem], Error>
        do {
            if let parent = request.target.last {
                result = .success(try await model.loadJellyfinItems(source: source, parentID: parent.id))
            } else {
                result = .success(try await model.loadJellyfinViews(source: source))
            }
        } catch {
            result = .failure(error)
        }
        guard folderLoad.finish(generation) != nil, !Task.isCancelled else { return }
        hasLoaded = true
        path = request.target
        if request.kind == .reload { restoreFocus() }
        switch result {
        case .success(let items):
            errorMessage = nil
            entries = items
            if request.kind != .reload {
                FolderAnnouncement.opened(path.last?.name ?? source.name, count: items.count)
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
            entries = []
            FolderAnnouncement.failed("无法读取媒体库，\(error.localizedDescription)")
        }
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
        SheetScaffold(
            title: serverKind == "emby" ? "添加 Emby" : "添加 Jellyfin",
            subtitle: "密码只用于本次登录，不会写入任何文件。",
            systemImage: "play.tv.fill",
            width: 540
        ) {
            Form {
                Section {
                    Picker("类型", selection: $serverKind) {
                        Text("Jellyfin").tag("jellyfin")
                        Text("Emby").tag("emby")
                    }
                    .pickerStyle(.segmented)
                    TextField("名称", text: $name, prompt: Text(serverKind == "emby" ? "例如：家里 Emby" : "例如：家里 Jellyfin"))
                    TextField("服务器地址", text: $url, prompt: Text(verbatim: "http://192.168.1.10:8096"))
                        .textContentType(.URL)
                    TextField("用户名", text: $username)
                    SecureField("密码", text: $password)
                }
                Section {
                    Toggle(isOn: $sessionOnly) {
                        Text("仅本次会话")
                        Text("登录令牌不写入 Keychain，退出后需重新登录")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
        } footer: {
            Spacer()
            Button("取消") {
                cancelled = true
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button {
                Task { await submit() }
            } label: {
                CredentialForm.SubmitLabel(title: "登录并保存", busy: isBusy)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy || url.isEmpty)
        }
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

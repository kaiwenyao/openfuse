import AppKit
import OpenFuseCore
import SwiftUI

/// The three sidebar pages: Home, Library and Files.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var destination: SidebarDestination = .home
    @AppStorage("openfuse.spoilerProtection") private var spoilerProtection = false
    @State private var isDropTarget = false
    @State private var showAllHistory = false
    @State private var recentThumbnails: [String: URL] = [:]
    @State private var showAddPlex = false
    @State private var showAddSMB = false
    @State private var libraryGridWidth: CGFloat = 0
    /// Roving focus across the library grid (see `GridFocus.swift`).
    @FocusState private var focusedLibraryID: String?
    @State private var pendingRemoval: SourceRemoval?

    private static let shelfLimit = 14

    var body: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(destination.title)
            .navigationSubtitle(subtitle)
            .toolbar { toolbar }
            .overlay {
                if isDropTarget {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay {
                            Label("松开即可播放", systemImage: "play.fill")
                                .font(.title3.weight(.semibold))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .floatingCapsule()
                        }
                        .padding(18)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
                handleDrop(providers)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isDropTarget)
            .sheet(isPresented: $showAddPlex) {
                AddPlexSheet().environmentObject(model)
            }
            .sheet(isPresented: $showAddSMB) {
                AddSMBSheet().environmentObject(model)
            }
            .sheet(isPresented: $showAllHistory) {
                RecentHistorySheet(records: ContinueWatching.history(model.recent)) { record in
                    showAllHistory = false
                    model.resume(record)
                } onRemove: { record in
                    model.removeRecent(record)
                }
            }
            .confirmationDialog(
                "移除「\(pendingRemoval?.name ?? "")」？",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("移除来源", role: .destructive) {
                    guard let pendingRemoval else { return }
                    switch pendingRemoval {
                    case .webdav(let source): model.removeSource(source)
                    case .jellyfin(let source): model.removeJellyfinSource(source)
                    case .plex(let source): model.removePlexSource(source)
                    case .smb(let source): model.removeSMBSource(source)
                    }
                    self.pendingRemoval = nil
                }
                Button("取消", role: .cancel) { pendingRemoval = nil }
            } message: {
                Text("只移除 OpenFuse 里的来源、媒体库索引和已保存的凭据，不会删除服务器或网盘上的文件。")
            }
    }

    @ViewBuilder
    private var page: some View {
        switch destination {
        case .home: homePage
        case .library: libraryPage
        case .files: filesPage
        }
    }

    private var subtitle: String {
        guard destination == .library, !model.libraryWorks.isEmpty else { return "" }
        // While filtering, the unfiltered totals read as a bug: the header said
        // "3 个作品" above zero cards.
        return isFilteringLibrary
            ? "\(model.visibleLibraryGroups.count) / \(model.libraryWorkCount) 个作品"
            : "\(model.libraryWorkCount) 个作品 · \(model.libraryEpisodeCount) 集"
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if destination == .library, !model.libraryWorks.isEmpty {
            ToolbarItem(placement: .principal) {
                Picker("类型", selection: $model.libraryKindFilter) {
                    Text("全部").tag(LibraryKind?.none)
                    Text("电影").tag(LibraryKind?.some(.movie))
                    Text("剧集").tag(LibraryKind?.some(.series))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("按类型筛选")
            }
        }
        if model.isScanningLibrary {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("已扫描 \(model.scanProgress) 项")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                    Button("停止") { model.cancelScan() }
                        .help("停止扫描")
                }
                .padding(.horizontal, 6)
            }
        }
        if destination == .library, !model.libraryWorks.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) {
                filterMenu
                sortMenu
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if destination != .home { scanMenu }
            if destination == .files {
                AddSourceMenu { Label("添加来源", systemImage: "plus") }
            }
            if destination == .home {
                Button { model.presentOpenPanel() } label: {
                    Label("打开文件", systemImage: "folder")
                }
                .help("打开本地视频（⌘O）")
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("观看状态", selection: $model.libraryWatchFilter) {
                ForEach(LibraryWatchFilter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("画质", selection: $model.libraryResolutionFilter) {
                ForEach(LibraryResolutionFilter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("防剧透", isOn: $spoilerProtection)
            if isFilteringLibrary {
                Divider()
                Button("清除筛选") { clearLibraryFilters() }
            }
        } label: {
            Label("筛选", systemImage: hasMenuFilter
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .help(hasMenuFilter ? "筛选：\(activeFilterSummary)" : "筛选")
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $model.librarySort) {
                ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        .menuIndicator(.hidden)
        .help("排序：\(model.librarySort.label)")
    }

    private var scanMenu: some View {
        Menu {
            Button("添加并扫描文件夹…") { chooseFolderToScan() }
            if !model.localRoots.isEmpty {
                Button("扫描全部本地根目录（\(model.localRoots.count)）") { model.scanAllLocalRoots() }
            }
            if !model.sources.isEmpty {
                Divider()
                ForEach(model.sources) { source in
                    Button("扫描 WebDAV：\(source.name)") { model.startWebDAVScan(source) }
                }
            }
            if !model.jellyfinSources.isEmpty {
                Divider()
                ForEach(model.jellyfinSources) { source in
                    Button("扫描 Jellyfin：\(source.name)") { model.startJellyfinScan(source) }
                }
            }
            if !model.sources.isEmpty || !model.jellyfinSources.isEmpty || !model.smbSources.isEmpty {
                Divider()
                Button("更新全部影视资料") { model.metadataPrefetch.enqueueAll(reason: .manual) }
            }
        } label: {
            Label("扫描", systemImage: "arrow.triangle.2.circlepath")
        }
        .menuIndicator(.hidden)
        .help("扫描来源并更新媒体库")
    }

    // MARK: - Home

    private var visibleRecent: [PlaybackRecord] {
        ContinueWatching.visible(model.recent, limit: ContinueWatching.defaultLimit)
    }

    /// Anything the user can actually browse. Drives the difference between
    /// "nothing is configured yet" and "configured, just nothing watched".
    private var hasAnySource: Bool {
        !model.sources.isEmpty
            || !model.jellyfinSources.isEmpty
            || !model.plexSources.isEmpty
            || !model.smbSources.isEmpty
            || !model.localRoots.isEmpty
            || !model.libraryWorks.isEmpty
    }

    @ViewBuilder
    private var homePage: some View {
        if !hasAnySource && visibleRecent.isEmpty {
            welcome
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    if visibleRecent.isEmpty {
                        noContinueWatching
                    } else {
                        continueWatching
                    }
                    shelf("最近添加的电影", kind: .movie)
                    shelf("最近添加的剧集", kind: .series)
                }
                .padding(.top, 14)
                .padding(.bottom, 36)
            }
        }
    }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "继续观看") {
                Button("查看全部") { showAllHistory = true }
                    .buttonStyle(.link)
                    .help("查看完整播放历史")
            }
            .padding(.horizontal, Metrics.pageInset)
            MediaRail {
                ForEach(visibleRecent) { record in
                    MediaCard(record: record, thumbnailURL: recentThumbnails[record.id]) {
                        model.resume(record)
                    } onRemove: {
                        model.removeRecent(record)
                    }
                    .frame(width: 296)
                }
            }
        }
        .task(id: visibleRecent.map(\.id).joined(separator: "|")) { await loadRecentThumbnails() }
    }

    private func loadRecentThumbnails() async {
        // One task per card, and each card updates on its own: a capture on
        // a slow source must not hold back pictures that are already here.
        // Pass one is whatever needs no video (still, poster, local frame);
        // pass two captures the episode's own frame and swaps it in.
        await withTaskGroup(of: (String, URL?).self) { group in
            for record in visibleRecent {
                group.addTask { @MainActor in
                    var url = await model.recentThumbnailURL(for: record, captureFrame: false)
                    if url == nil, await model.loadRecentMetadata(for: record) != nil {
                        url = await model.recentThumbnailURL(for: record, captureFrame: false)
                    }
                    return (record.id, url)
                }
            }
            for await (id, url) in group {
                if let url { recentThumbnails[id] = url }
            }
        }
        await withTaskGroup(of: (String, URL?).self) { group in
            for record in visibleRecent where record.sourceKind == "webdav" {
                group.addTask { @MainActor in
                    (record.id, await model.recentThumbnailURL(for: record))
                }
            }
            for await (id, url) in group {
                if let url { recentThumbnails[id] = url }
            }
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, kind: LibraryKind) -> some View {
        let groups = model.libraryGroups
            .filter { $0.primary.kind == kind }
            .sorted { $0.primary.addedAt > $1.primary.addedAt }
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title) {
                    Button("查看全部") {
                        clearLibraryFilters()
                        model.libraryKindFilter = kind
                        model.sidebarDestination = .library
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel(kind == .movie ? "查看全部电影" : "查看全部剧集")
                }
                .padding(.horizontal, Metrics.pageInset)
                MediaRail {
                    ForEach(groups.prefix(Self.shelfLimit)) { group in
                        LibraryCard(group: group)
                            .frame(width: Metrics.posterMinimum)
                    }
                }
            }
        }
    }

    /// Shown when sources exist but nothing can be resumed. Splitting the copy
    /// from `welcome` is the point: telling someone who already has four
    /// sources to "从这里开始" reads as if their configuration was lost.
    private var noContinueWatching: some View {
        let watchedSomething = !model.recent.isEmpty
        return ContentUnavailableView {
            Label(watchedSomething ? "暂时没有可续播的内容" : "还没有播放记录", systemImage: "play.square.stack")
        } description: {
            Text(watchedSomething
                 ? "已经看完的条目不会出现在这里。"
                 : "挑一部开始看，进度会自动记住。")
        } actions: {
            HStack(spacing: 10) {
                Button(model.libraryWorks.isEmpty ? "浏览来源" : "浏览媒体库") {
                    model.sidebarDestination = model.libraryWorks.isEmpty ? .files : .library
                }
                .primaryActionStyle()
                if watchedSomething {
                    Button("播放历史") { showAllHistory = true }
                        .secondaryActionStyle()
                }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 30) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .accessibilityHidden(true)
                    Text("从这里开始")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(Theme.text)
                    Text("连接你的网盘或媒体服务器，或者直接打开一个视频。")
                        .font(.title3)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(alignment: .top, spacing: 16) {
                    startCard(
                        title: "添加 WebDAV 来源",
                        detail: "OpenList、Nextcloud、群晖",
                        systemImage: "externaldrive.connected.to.line.below.fill"
                    ) { model.showAddSource = true }
                    startCard(
                        title: "添加 Jellyfin / Emby",
                        detail: "登录后直接浏览服务器",
                        systemImage: "play.tv.fill"
                    ) { model.showAddJellyfin = true }
                    startCard(
                        title: "打开本地文件…",
                        detail: "⌘O，或拖进窗口",
                        systemImage: "folder.fill"
                    ) { model.presentOpenPanel() }
                }
                .frame(maxWidth: 720)
            }
            .padding(Metrics.pageInset)
            .padding(.top, 50)
            .frame(maxWidth: .infinity)
        }
    }

    private func startCard(title: String, detail: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.accent)
                    .frame(height: 40)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Theme.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .artworkEdge(cornerRadius: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardHover(name: title)
    }

    // MARK: - Library

    @ViewBuilder
    private var libraryPage: some View {
        if model.libraryWorks.isEmpty {
            ContentUnavailableView {
                Label("还没建立媒体库", systemImage: "rectangle.stack.badge.plus")
            } description: {
                Text(model.libraryStatus ?? "扫描本地文件夹，或添加并扫描 Jellyfin / WebDAV 来源。")
            } actions: {
                HStack(spacing: 10) {
                    Button("扫描文件夹…") { chooseFolderToScan() }
                        .primaryActionStyle()
                    AddSourceMenu {
                        Text("添加来源")
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.elevated, in: Capsule())
                    }
                    .fixedSize()
                }
                .controlSize(.large)
            }
        } else if model.visibleLibraryGroups.isEmpty {
            // `visibleLibraryGroups` can be empty while `libraryWorks` is not,
            // so a query that matches nothing still needs a way back.
            ContentUnavailableView {
                Label("没有符合条件的作品", systemImage: "magnifyingglass")
            } description: {
                Text(activeFilterSummary)
            } actions: {
                Button("清除筛选") { clearLibraryFilters() }
                    .secondaryActionStyle()
                    .controlSize(.large)
            }
        } else {
            libraryGrid
        }
    }

    private var libraryGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let groups = model.visibleLibraryGroups
                let paths = groups.map(\.id)
                let columns = adaptiveColumnCount(
                    width: libraryGridWidth,
                    minimum: Metrics.posterMinimum,
                    spacing: Metrics.posterSpacing
                )
                LazyVGrid(
                    columns: [GridItem(
                        .adaptive(minimum: Metrics.posterMinimum, maximum: Metrics.posterMaximum),
                        spacing: Metrics.posterSpacing,
                        alignment: .top
                    )],
                    alignment: .leading,
                    spacing: 26
                ) {
                    ForEach(groups) { group in
                        LibraryCard(group: group)
                            .id(group.id)
                            .gridFocus(id: group.id, paths: paths, columns: columns, focused: $focusedLibraryID) { target in
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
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
                .onPreferenceChange(GridWidthKey.self) { libraryGridWidth = $0 }
                .padding(.horizontal, Metrics.pageInset)
                .padding(.top, 14)

                if let status = model.libraryStatus {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 18)
                }
                Spacer(minLength: 32)
            }
        }
    }

    private var hasMenuFilter: Bool {
        model.libraryWatchFilter != .all || model.libraryResolutionFilter != .all
    }

    private var isFilteringLibrary: Bool {
        !model.librarySearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || model.libraryKindFilter != nil
            || hasMenuFilter
    }

    private var activeFilterSummary: String {
        var parts: [String] = []
        let query = model.librarySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { parts.append("搜索「\(query)」") }
        if let kind = model.libraryKindFilter {
            parts.append(kind == .movie ? "电影" : "剧集")
        }
        if model.libraryWatchFilter != .all { parts.append(model.libraryWatchFilter.label) }
        if model.libraryResolutionFilter != .all { parts.append(model.libraryResolutionFilter.label) }
        return parts.isEmpty
            ? "媒体库里没有可显示的作品。"
            : parts.joined(separator: " · ")
    }

    private func clearLibraryFilters() {
        model.librarySearch = ""
        model.libraryKindFilter = nil
        model.libraryWatchFilter = .all
        model.libraryResolutionFilter = .all
    }

    private func chooseFolderToScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "扫描"
        panel.message = "选择包含电影或剧集文件夹的目录"
        if panel.runModal() == .OK, let url = panel.url {
            model.startLocalScan(url)
        }
    }

    // MARK: - Files

    private var hasRemoteSource: Bool {
        !model.sources.isEmpty || !model.jellyfinSources.isEmpty
            || !model.plexSources.isEmpty || !model.smbSources.isEmpty
    }

    @ViewBuilder
    private var filesPage: some View {
        if !hasRemoteSource {
            welcome
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if !model.sources.isEmpty {
                        sourceSection("WebDAV") {
                            ForEach(model.sources) { source in
                                SourceCard(
                                    name: source.name,
                                    address: source.baseURL.absoluteString,
                                    systemImage: "externaldrive.connected.to.line.below.fill",
                                    open: { model.browse(source) }
                                ) {
                                    Button("浏览") { model.browse(source) }
                                    Button("扫描到媒体库") { model.startWebDAVScan(source) }
                                    Button("更新影视资料") { model.metadataPrefetch.enqueue(.webdav(source), reason: .manual) }
                                    Button("更新密码…") { model.requestPasswordUpdate(for: source) }
                                    Divider()
                                    Button("移除来源…", role: .destructive) { pendingRemoval = .webdav(source) }
                                }
                            }
                        }
                    }
                    if !model.jellyfinSources.isEmpty {
                        sourceSection("Jellyfin / Emby") {
                            ForEach(model.jellyfinSources) { source in
                                SourceCard(
                                    name: source.name,
                                    address: source.baseURL.absoluteString,
                                    systemImage: "play.tv.fill",
                                    open: { model.browseJellyfin(source) }
                                ) {
                                    Button("浏览") { model.browseJellyfin(source) }
                                    Button("扫描到媒体库") { model.startJellyfinScan(source) }
                                    Button("更新影视资料") { model.metadataPrefetch.enqueue(.jellyfin(source), reason: .manual) }
                                    Divider()
                                    Button("移除来源…", role: .destructive) { pendingRemoval = .jellyfin(source) }
                                }
                            }
                        }
                    }
                    if !model.plexSources.isEmpty {
                        sourceSection("Plex", add: { showAddPlex = true }) {
                            ForEach(model.plexSources) { source in
                                SourceCard(
                                    name: source.name,
                                    address: source.baseURL.absoluteString,
                                    systemImage: "play.rectangle.on.rectangle.fill",
                                    open: { model.browsePlex(source) }
                                ) {
                                    Button("浏览") { model.browsePlex(source) }
                                    Button("扫描到媒体库") { Task { await model.scanPlexSource(source) } }
                                    Divider()
                                    Button("移除来源…", role: .destructive) { pendingRemoval = .plex(source) }
                                }
                            }
                        }
                    }
                    if !model.smbSources.isEmpty {
                        sourceSection("SMB", add: { showAddSMB = true }) {
                            ForEach(model.smbSources) { source in
                                // SMB has no folder browser: its files are
                                // reached through the library after a scan.
                                SourceCard(
                                    name: source.name,
                                    address: "smb://\(source.server):\(source.port)/\(source.share)",
                                    systemImage: "server.rack",
                                    actionHint: "扫描到媒体库",
                                    open: { Task { await model.scanSMBSource(source) } }
                                ) {
                                    Button("扫描到媒体库") { Task { await model.scanSMBSource(source) } }
                                    Button("更新影视资料") { model.metadataPrefetch.enqueue(.smb(source), reason: .manual) }
                                    Divider()
                                    Button("移除来源…", role: .destructive) { pendingRemoval = .smb(source) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Metrics.pageInset)
                .padding(.top, 14)
                .padding(.bottom, 32)
            }
        }
    }

    private func sourceSection<Cards: View>(
        _ title: String,
        add: (() -> Void)? = nil,
        @ViewBuilder cards: () -> Cards
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: title) {
                if let add {
                    Button("添加", action: add).buttonStyle(.link)
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 16)],
                alignment: .leading,
                spacing: 16
            ) { cards() }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            var url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let value = item as? URL {
                url = value
            }
            if let url {
                Task { @MainActor in model.open(url: url) }
            }
        }
        return true
    }
}

/// One connected source on the Files page. The whole card opens it; everything
/// else lives in the menu, which is also the context menu.
private struct SourceCard<Actions: View>: View {
    let name: String
    let address: String
    let systemImage: String
    var actionHint = "浏览"
    let open: () -> Void
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 46, height: 46)
                    .background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    Text(address)
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                Spacer(minLength: 34)
            }
            .padding(14)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .artworkEdge(cornerRadius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(address)
        .accessibilityHint(actionHint)
        // Beside the card button, not inside it: a menu nested in a button
        // never receives its own clicks.
        .overlay(alignment: .trailing) {
            Menu { actions() } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, 10)
            .help("更多操作")
            .accessibilityLabel("\(name) 的更多操作")
        }
        .cardHover(name: name)
        .contextMenu { actions() }
    }
}

/// Continue-watching card: the picture stays clean, the text sits below it.
struct MediaCard: View {
    let record: PlaybackRecord
    var thumbnailURL: URL? = nil
    let onOpen: () -> Void
    let onRemove: () -> Void

    private var title: String {
        record.displayTitle ?? record.url.deletingPathExtension().lastPathComponent
    }

    private var progress: Double {
        guard record.duration > 0 else { return 0 }
        return record.isFinished ? 1 : min(1, max(0, record.position / record.duration))
    }

    private var detail: String {
        if record.isFinished { return "已看完" }
        let minutes = max(1, Int(((record.duration - record.position) / 60).rounded()))
        let remaining = minutes >= 60
            ? "剩余 \(minutes / 60) 小时 \(minutes % 60) 分钟"
            : "剩余 \(minutes) 分钟"
        return [record.episodeLabel, remaining].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 9) {
                MediaCardArtwork(url: thumbnailURL, progress: progress)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    Text(detail)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title)，\(detail)")
        .accessibilityHint("继续播放")
        .cardHover(name: title)
        .contextMenu {
            Button("继续播放", action: onOpen)
            Divider()
            Button("从播放记录中移除", role: .destructive, action: onRemove)
        }
    }
}

private struct MediaCardArtwork: View {
    let url: URL?
    let progress: Double
    @Environment(\.cardIsHovered) private var hovered

    var body: some View {
        ArtworkBox(aspect: 16 / 9, cornerRadius: 12) {
            // The card is about 300pt wide, i.e. 600px at 2x.
            RemoteImage(url: url, maxPixelSize: ImageLoadPolicy.maxPixelSize(pointSize: 340)) {
                ArtworkPlaceholder(systemImage: "film")
            }
        }
        .overlay {
            if hovered { HoverPlayBadge().transition(.opacity) }
        }
        .overlay(alignment: .bottom) {
            WatchProgressBar(value: progress)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
    }
}

struct RecentHistorySheet: View {
    let records: [PlaybackRecord]
    var onOpen: (PlaybackRecord) -> Void
    var onRemove: (PlaybackRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    private func title(_ record: PlaybackRecord) -> String {
        record.displayTitle ?? record.url.deletingPathExtension().lastPathComponent
    }

    var body: some View {
        SheetScaffold(title: "播放历史", subtitle: "\(records.count) 条记录", systemImage: "clock", width: 620) {
            List(records) { record in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title(record))
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let label = record.episodeLabel { Text(label) }
                            Text(record.isFinished
                                 ? "已看完"
                                 : "\(Timecode.short(record.position)) / \(Timecode.short(record.duration))")
                            Text(record.lastPlayedAt.formatted(.relative(presentation: .named)))
                        }
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    Button { onOpen(record) } label: {
                        Label("播放", systemImage: "play.fill").labelStyle(.iconOnly)
                    }
                    .help("播放")
                    Button { onRemove(record) } label: {
                        Label("从历史移除 \(title(record))", systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .foregroundStyle(Theme.secondary)
                    .help("从历史移除")
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 5)
            }
            .listStyle(.inset)
            .frame(height: 400)
        } footer: {
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
}

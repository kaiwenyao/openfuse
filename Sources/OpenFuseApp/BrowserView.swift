import AppKit
import OpenFuseCore
import SwiftUI
import UniformTypeIdentifiers

enum BrowserLayout: String { case grid, list }

struct WebDAVBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: WebDAVSource

    @State private var nav = RemotePathState()
    @State private var entries: [RemoteEntry] = []
    /// Kept with `entries`, so a row does not have to look at the whole folder.
    @State private var bareEpisodes = BareEpisodeNames.none
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// What the error page can offer besides 重试; a lost password gets the
    /// credential form instead.
    @State private var errorRecovery: RemoteDirectoryRecovery = .retry
    /// Set when a video did not start, so the reason stays on the page instead of
    /// only in the shell toast.
    @State private var playError: String?
    /// True while the «输入密码» sheet is up, so its dismissal reloads this
    /// directory at the same level.
    @State private var waitingForPassword = false
    @State private var opening: String?
    /// Identifies the in-flight listing so a slow response for a directory the
    /// user already left cannot overwrite the newer one.
    @State private var loadToken = UUID()
    @State private var directoryMetadata: DirectoryMetadata?
    @State private var metadataLoading = false
    @State private var showMetadataDetail = false
    @State private var showMatchEditor = false
    @State private var matchTitle = ""
    @State private var matchYear = ""
    @AppStorage("openfuse.browser.layout") private var layout: BrowserLayout = .grid
    @AppStorage("openfuse.browser.showOtherFiles") private var showOtherFiles = false
    @State private var selectedEpisodePath: String?
    @State private var showRawFiles = false
    @State private var seasonPreview: DirectoryMetadata?
    @State private var seasonPreviewEntry: RemoteEntry?
    @State private var gridWidth: CGFloat = 0
    /// Roving focus across the poster grid (see `GridFocus.swift`).
    @FocusState private var focusedPath: String?
    /// Settings › 影视资料. A change re-resolves the directory on screen so an
    /// open season page switches language without being re-entered.
    @AppStorage(MetadataLanguage.settingsKey) private var metadataLanguage = MetadataLanguage.systemIdentifier

    private var pathStack: [String] { nav.stack }
    private var currentPath: String { nav.path }

    var body: some View {
        VStack(spacing: 0) {
            if let playError {
                playErrorBanner(playError)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !nav.isRoot { pathBar }
        }
        .background { AmbientBackdrop(url: ambientPoster) }
        .navigationTitle(nav.isRoot ? source.name : RemotePath.displayName(pathStack.last ?? ""))
        .navigationSubtitle(nav.isRoot ? "" : source.name)
        .toolbar { toolbar }
        .onAppear {
            nav = RemotePathState(stack: model.webdavPath(for: source))
            model.setWebDAVPath(nav.stack, for: source)
            selectedEpisodePath = model.webdavEpisodeSelection(for: source)
        }
        .onChange(of: nav.stack) { _, newValue in
            model.setWebDAVPath(newValue, for: source)
        }
        .onChange(of: metadataLanguage) { _, _ in
            // Same path as a navigation: new token, so an in-flight result in
            // the old language cannot land on top of the new one.
            Task { await load(path: currentPath) }
        }
        .onChange(of: model.passwordUpdateSource?.id) { _, newValue in
            // The credential form closed: the directory was kept, so reload it in
            // place rather than sending the user back to the source list.
            guard waitingForPassword, newValue == nil else { return }
            waitingForPassword = false
            Task { await load(path: currentPath) }
        }
        .task(id: currentPath) {
            await load(path: currentPath)
        }
        .onChange(of: layout) { _, _ in writeDebugBrowser() }
        .onChange(of: showOtherFiles) { _, _ in writeDebugBrowser() }
        .task {
            await playFirstVideoIfRequested()
        }
        .sheet(isPresented: $showMatchEditor) {
            matchEditor
        }
        .sheet(isPresented: $showMetadataDetail) {
            if let directoryMetadata {
                DirectoryDetailPanel(metadata: directoryMetadata)
                    .environmentObject(model)
            }
        }
    }

    /// Work pages take their tint from the poster; plain folders stay neutral.
    private var ambientPoster: URL? {
        let work = isSeasonDetail && !showRawFiles ? directoryMetadata?.work : seasonPreview?.work
        return work?.posterURL.flatMap(URL.init(string:))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                // Going back only shrinks the canonical stack, so it is always
                // safe even while a listing loads; `.task(id:)` cancels the old
                // request and the load token discards a late response.
                if showRawFiles {
                    showRawFiles = false
                } else if !nav.up() {
                    model.route = .home
                }
            } label: {
                Label(nav.isRoot ? "关闭来源" : "返回上一级", systemImage: "chevron.left")
            }
            .help(nav.isRoot ? "关闭来源" : "返回上一级")
        }
        if isLoading || metadataLoading {
            ToolbarItem(placement: .primaryAction) {
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 8)
                    .accessibilityLabel(isLoading ? "正在读取目录" : "正在匹配影视资料")
            }
        }
        if showsFileList {
            ToolbarItem(placement: .primaryAction) {
                Picker("布局", selection: $layout) {
                    Label("网格", systemImage: "square.grid.2x2").tag(BrowserLayout.grid)
                    Label("列表", systemImage: "list.bullet").tag(BrowserLayout.list)
                }
                .pickerStyle(.segmented)
                .help("切换网格或列表")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                guard !isLoading else { return }
                Task { await load(path: currentPath) }
            } label: {
                Label("刷新目录", systemImage: "arrow.clockwise")
            }
            .help("刷新")
            Menu {
                Toggle("显示其他文件", isOn: $showOtherFiles)
                if isSeasonDetail {
                    Toggle("按文件显示", isOn: $showRawFiles)
                }
                if hasVideos {
                    Divider()
                    Button("重新匹配影视资料…") { openMatchEditor() }
                }
            } label: {
                Label("更多", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("显示选项与资料匹配")
        }
    }

    private var showsFileList: Bool {
        if entries.isEmpty { return false }
        if isSeasonDetail && !showRawFiles && (directoryMetadata != nil || metadataLoading) { return false }
        return seasonPreview == nil || showRawFiles
    }

    /// Finder-style path bar: every level of the current path, clickable.
    private var pathBar: some View {
        // Leading while it fits; a deeper path keeps its last level in view.
        GeometryReader { bar in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    pathSegment(source.name, systemImage: "externaldrive", isCurrent: false) { nav.reset() }
                    ForEach(Array(pathStack.indices.dropFirst()), id: \.self) { index in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                            .accessibilityHidden(true)
                        pathSegment(
                            RemotePath.displayName(pathStack[index]),
                            systemImage: "folder",
                            isCurrent: index == pathStack.count - 1
                        ) { nav.jump(to: index) }
                    }
                }
                .padding(.horizontal, 14)
                .frame(minWidth: bar.size.width, minHeight: bar.size.height, alignment: .leading)
            }
            .defaultScrollAnchor(.trailing)
        }
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("路径")
    }

    private func pathSegment(
        _ title: String,
        systemImage: String,
        isCurrent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(isCurrent ? Theme.text : Theme.secondary)
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            ProgressView("正在读取目录…")
                .foregroundStyle(Theme.secondary)
        } else if let errorMessage, entries.isEmpty {
            ContentUnavailableView {
                Label("无法读取目录", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                HStack(spacing: 10) {
                    if errorRecovery == .enterPassword {
                        // The password is gone (session-only source after a
                        // restart). Asking for it again is the only way forward.
                        Button("输入密码") {
                            waitingForPassword = true
                            model.requestPasswordUpdate(for: source)
                        }
                        .primaryActionStyle()
                    }
                    Button("重试") {
                        Task { await load(path: currentPath) }
                    }
                    .secondaryActionStyle()
                }
                .controlSize(.large)
            }
        } else if visibleEntries.isEmpty {
            ContentUnavailableView {
                Label(
                    BrowserEntryVisibility.emptyMessage(visibleCount: 0, totalCount: entries.count),
                    systemImage: "folder"
                )
            } actions: {
                if !entries.isEmpty {
                    Button("显示其他文件") { showOtherFiles = true }
                        .secondaryActionStyle()
                }
            }
        } else if isSeasonDetail && !showRawFiles && (directoryMetadata != nil || metadataLoading) {
            // The skeleton is only shown while the metadata is genuinely in
            // flight; if the request fails we fall back to the file grid rather
            // than leaving the user on a placeholder forever.
            seasonDetailPage
        } else if let preview = seasonPreview, let seasonEntry = seasonPreviewEntry, !showRawFiles {
            singleSeasonPoster(preview: preview, seasonEntry: seasonEntry)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        directoryHeader
                        fileList(proxy)
                    }
                    .padding(.horizontal, Metrics.pageInset)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                }
                .onPreferenceChange(GridWidthKey.self) { gridWidth = $0 }
            }
        }
    }

    @ViewBuilder
    private var directoryHeader: some View {
        if let metadata = directoryMetadata {
            DirectoryMetadataHeader(
                metadata: metadata,
                loading: metadataLoading,
                onDetail: { showMetadataDetail = true },
                onRefresh: { openMatchEditor() }
            )
        } else if metadataLoading, hasVideos {
            // Same geometry as `DirectoryMetadataHeader`, so nothing below it
            // jumps when the metadata lands mid-scroll.
            HStack(alignment: .top, spacing: 16) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.elevated)
                    .frame(width: 72, height: 108)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach([180, 90, 320, 260], id: \.self) { width in
                        RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                            .frame(width: CGFloat(width), height: 12)
                    }
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel("正在匹配影视资料")
        } else if hasVideos {
            HStack(spacing: 8) {
                Text("未匹配到影视资料，点按即可播放")
                    .foregroundStyle(Theme.secondary)
                Button("重新匹配") { openMatchEditor() }
                    .buttonStyle(.link)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private func fileList(_ proxy: ScrollViewProxy) -> some View {
        let paths = visibleEntries.map(\.path)
        let columns = layout == .grid
            ? adaptiveColumnCount(width: gridWidth, minimum: 170, spacing: 20)
            : 1
        let reveal: (String) -> Void = { target in
            withAnimation(Theme.reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
        if layout == .grid {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 20, alignment: .top)],
                alignment: .leading,
                spacing: 24
            ) {
                ForEach(visibleEntries) { entry in
                    card(entry)
                        .id(entry.path)
                        .gridFocus(id: entry.path, paths: paths, columns: columns, focused: $focusedPath, reveal: reveal)
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: GridWidthKey.self, value: geo.size.width)
                }
            }
        } else {
            LazyVStack(spacing: 2) {
                ForEach(visibleEntries) { entry in
                    row(entry)
                        .id(entry.path)
                        .gridFocus(id: entry.path, paths: paths, columns: columns, focused: $focusedPath, reveal: reveal)
                }
            }
            .padding(.horizontal, -12)
        }
    }

    private var visibleEntries: [RemoteEntry] {
        BrowserEntryVisibility.visible(entries, showOtherFiles: showOtherFiles)
    }

    /// Decided from the listing, not from the metadata.
    ///
    /// Waiting for `directoryMetadata` rendered the plain file grid first and
    /// then swapped the entire page for the season page, which read as a
    /// reload and let a click land on the wrong thing. The folder name plus a
    /// non-empty episode list is enough to know what page this is; the metadata
    /// only fills in title, poster and synopsis.
    private var isSeasonDetail: Bool {
        guard !episodeEntries.isEmpty else { return false }
        guard VideoNaming.seasonNumber(fromFolder: (currentPath as NSString).lastPathComponent) != nil else { return false }
        // A movie folder can hold several videos too; once the metadata is in,
        // it has the final say.
        if let metadata = directoryMetadata {
            return metadata.work.kind == .series
        }
        return true
    }

    private var episodeEntries: [RemoteEntry] {
        entries.filter { $0.isPlayableVideo }.sorted {
            let a = VideoNaming.parse(fileName: $0.name, parentFolder: currentPath, bare: bareEpisodes)
            let b = VideoNaming.parse(fileName: $1.name, parentFolder: currentPath, bare: bareEpisodes)
            return (a.episode ?? 0) < (b.episode ?? 0)
        }
    }

    private var selectedEpisodeEntry: RemoteEntry? {
        episodeEntries.first { $0.path == selectedEpisodePath } ?? episodeEntries.first
    }


    /// Same geometry as the loaded page, so the hero and the episode strip do
    /// not shove the page around when the metadata arrives.
    private var seasonDetailSkeleton: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .bottom, spacing: 30) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.elevated)
                        .frame(width: 210, height: 315)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach([260, 150, 380, 330], id: \.self) { width in
                            RoundedRectangle(cornerRadius: 6).fill(Theme.elevated)
                                .frame(width: CGFloat(width), height: width == 260 ? 30 : 13)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Metrics.pageInset)
                SectionHeader(title: "剧集").padding(.horizontal, Metrics.pageInset)
                MediaRail {
                    ForEach(episodeEntries) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                                .fill(Theme.elevated)
                                .frame(width: 216, height: 121.5)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Theme.elevated)
                                .frame(width: 140, height: 12)
                        }
                    }
                }
            }
            .padding(.top, 20)
        }
        .accessibilityElement()
        .accessibilityLabel("正在匹配影视资料")
    }

    @ViewBuilder
    private var seasonDetailPage: some View {
        if let metadata = directoryMetadata {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    seasonHero(metadata)
                        .padding(.horizontal, Metrics.pageInset)

                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "剧集", detail: "\(episodeEntries.count) 集") {
                            Button("查看文件") { showRawFiles = true }
                                .buttonStyle(.link)
                        }
                        .padding(.horizontal, Metrics.pageInset)
                        MediaRail {
                            ForEach(episodeEntries) { entry in
                                episodeCard(entry, metadata: metadata)
                            }
                        }
                    }

                    if let selected = selectedEpisodeEntry {
                        selectedEpisodeSection(selected, metadata: metadata)
                            .padding(.horizontal, Metrics.pageInset)
                            .onAppear {
                                autoSelectEpisodeIfRequested()
                                writeDebugSeason()
                            }
                            .onChange(of: selectedEpisodePath) { _, _ in writeDebugSeason() }
                    }
                }
                .padding(.top, 20)
                .padding(.bottom, 32)
            }
        } else {
            seasonDetailSkeleton
        }
    }

    private func seasonHero(_ metadata: DirectoryMetadata) -> some View {
        HStack(alignment: .bottom, spacing: 30) {
            poster(url: metadata.work.posterURL, width: 210)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(metadata.work.title)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .textSelection(.enabled)
                    MetaLine(parts: [seasonLabel, metadata.work.year.map(String.init) ?? ""])
                }
                RatingChips(ratings: metadata.work.allRatings)
                if metadata.matchState == "networkFailure" {
                    // Same wording as the grid header, plus a way out: a
                    // momentary offline result is gone after one more attempt.
                    HStack(spacing: 8) {
                        Label(metadata.matchNote ?? "网络不可用，显示本地资料", systemImage: "wifi.exclamationmark")
                            .foregroundStyle(Theme.warning)
                        Button("重试") { Task { await retryMetadata() } }
                            .buttonStyle(.link)
                            .disabled(metadataLoading)
                    }
                    .font(.callout)
                }
                if let entry = selectedEpisodeEntry {
                    HStack(spacing: 12) {
                        Button {
                            Task { await play(entry) }
                        } label: {
                            Label("播放 \(episodeTitle(entry, metadata: metadata))", systemImage: "play.fill")
                                .font(.headline)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 2)
                        }
                        .primaryActionStyle()
                        .controlSize(.large)
                        .disabled(opening != nil)
                        if opening == entry.path {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                if let overview = metadata.work.overview, !overview.isEmpty {
                    ExpandableOverview(
                        text: overview,
                        collapsedLines: 4,
                        fontSize: 13,
                        lineSpacing: 3,
                        resetID: currentPath + MetadataLanguage.current().identifier,
                        onToggle: { writeDebugSeason(workOverviewExpanded: $0) },
                        autoExpandRank: 1
                    )
                    OverviewLanguageHint(overviewLanguage: metadata.work.overviewLanguage)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    private func selectedEpisodeSection(_ selected: RemoteEntry, metadata: DirectoryMetadata) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(episodeTitle(selected, metadata: metadata))
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
            // The synopsis belongs to this file's season and episode number, so
            // switching the strip selection switches the text with it.
            if let overview = metadataEpisode(for: selected)?.overview, !overview.isEmpty {
                ExpandableOverview(
                    text: overview,
                    collapsedLines: 4,
                    fontSize: 13,
                    lineSpacing: 3,
                    resetID: selected.path + MetadataLanguage.current().identifier,
                    onToggle: { writeDebugSeason(episodeOverviewExpanded: $0) },
                    autoExpandRank: 2
                )
                OverviewLanguageHint(overviewLanguage: metadataEpisode(for: selected)?.overviewLanguage)
            } else {
                Text("暂无单集简介")
                    .foregroundStyle(Theme.secondary)
            }
            Label(
                [selected.name, technicalLine(for: selected)].filter { !$0.isEmpty }.joined(separator: "  ·  "),
                systemImage: "doc"
            )
            .font(.callout)
            .foregroundStyle(Theme.secondary)
            .textSelection(.enabled)
            .padding(.top, 4)
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    /// Acceptance hook (`OPENFUSE_DEBUG_SEASON=1`): what the season page is
    /// showing, so a script can assert the selection and the toggles without
    /// reading pixels. `OPENFUSE_SELECT_EPISODE=<n>` selects the n-th card on
    /// first appearance (1-based).
    private func writeDebugSeason(
        workOverviewExpanded: Bool? = nil, episodeOverviewExpanded: Bool? = nil
    ) {
        if workOverviewExpanded != nil { debugWorkExpanded = workOverviewExpanded }
        if episodeOverviewExpanded != nil { debugEpisodeExpanded = episodeOverviewExpanded }
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_SEASON"] == "1" else { return }
        let selected = selectedEpisodeEntry
        let episode = selected.flatMap { metadataEpisode(for: $0) }
        let payload: [String: Any] = [
            "path": currentPath,
            "selectedPath": selected?.path ?? "",
            "selectedFile": selected?.name ?? "",
            "episodeLabel": episode?.label ?? "",
            "episodeTitle": episode?.title ?? "",
            "episodeOverview": episode?.overview ?? "",
            "episodeOverviewLanguage": episode?.overviewLanguage ?? "",
            "episodeTitleLanguage": episode?.titleLanguage ?? "",
            "workOverviewLanguage": directoryMetadata?.work.overviewLanguage ?? "",
            "workOverviewLength": (directoryMetadata?.work.overview ?? "").count,
            "episodeCount": episodeEntries.count,
            "metadataEpisodeCount": directoryMetadata?.episodes.count ?? 0,
            "workOverviewExpanded": debugWorkExpanded as Any,
            "episodeOverviewExpanded": debugEpisodeExpanded as Any,
            "metadataLanguage": MetadataLanguage.current().identifier,
        ]
        let dir = AppModel.shared.acceptanceDirectory()
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("season.json"), options: .atomic)
        }
    }

    @State private var debugWorkExpanded: Bool?
    @State private var debugEpisodeExpanded: Bool?
    @State private var autoSelected = false

    /// Acceptance hook: `OPENFUSE_SELECT_EPISODE=<n>` picks the n-th card once.
    private func autoSelectEpisodeIfRequested() {
        guard !autoSelected,
              let raw = ProcessInfo.processInfo.environment["OPENFUSE_SELECT_EPISODE"],
              let rank = Int(raw), rank >= 1, rank <= episodeEntries.count else { return }
        autoSelected = true
        let entry = episodeEntries[rank - 1]
        selectedEpisodePath = entry.path
        model.setWebDAVEpisodeSelection(entry.path, for: source)
    }

    private func singleSeasonPoster(preview: DirectoryMetadata, seasonEntry: RemoteEntry) -> some View {
        ScrollView {
            HStack(alignment: .bottom, spacing: 30) {
                Button { openFolder(seasonEntry) } label: {
                    poster(url: preview.work.posterURL, width: 230)
                }
                .buttonStyle(.plain)
                .cardHover(name: seasonEntry.name)
                .accessibilityLabel("\(preview.work.title)，\(seasonEntry.folderDisplayName)")
                .accessibilityHint("打开该季目录")
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(preview.work.title)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(3)
                            .minimumScaleFactor(0.7)
                        MetaLine(parts: [seasonEntry.folderDisplayName, preview.work.year.map(String.init) ?? ""])
                    }
                    RatingChips(ratings: preview.work.allRatings)
                    HStack(spacing: 10) {
                        Button { openFolder(seasonEntry) } label: {
                            Text("查看剧集").font(.headline).padding(.horizontal, 10)
                        }
                        .primaryActionStyle()
                        Button("查看文件") {
                            openFolder(seasonEntry)
                            showRawFiles = true
                        }
                        .secondaryActionStyle()
                    }
                    .controlSize(.large)
                    if let overview = preview.work.overview, !overview.isEmpty {
                        ExpandableOverview(
                            text: overview,
                            collapsedLines: 4,
                            fontSize: 13,
                            lineSpacing: 3,
                            resetID: seasonEntry.path + MetadataLanguage.current().identifier
                        )
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.pageInset)
            .padding(.vertical, 20)
        }
    }

    private func poster(url: String?, width: CGFloat) -> some View {
        ArtworkBox(aspect: 2 / 3, cornerRadius: 14) {
            RemoteImage(url: url.flatMap(URL.init(string:)), maxPixelSize: 1024) {
                ArtworkPlaceholder(systemImage: "tv")
            }
        }
        .frame(width: width)
        .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
    }

    /// Shown while an episode picture loads or when it cannot: the episode
    /// number, so a season strip is still readable with no network at all.
    private func stillPlaceholder(for entry: RemoteEntry) -> some View {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes)
        return EpisodeStripCard.placeholder(episodeNumber: parsed.episode)
    }

    /// A picture that sits next to the episode and names it (Jellyfin's
    /// `S01E01-thumb.jpg` or `S01E01.jpg`): the listing already holds it, so
    /// this costs no request and wins over every other source.
    private func localEpisodePicture(for entry: RemoteEntry) -> URL? {
        EpisodeThumbPolicy.sidecar(for: entry, among: entries)?.url
    }

    private var seasonLabel: String {
        let parsed = VideoNaming.seasonNumber(fromFolder: (currentPath as NSString).lastPathComponent)
        return parsed.map { String(format: "第 %02d 季", $0) } ?? "季"
    }

    private func episodeTitle(_ entry: RemoteEntry, metadata: DirectoryMetadata) -> String {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes)
        if let season = parsed.season, let number = parsed.episode,
           let found = metadata.episode(season: season, number: number) {
            return "\(found.label) — \(found.title)"
        }
        return entry.name
    }

    private func technicalLine(for entry: RemoteEntry) -> String {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes)
        return [byteString(entry.size), parsed.resolution].compactMap { $0 }.joined(separator: " · ")
    }

    private func episodeCard(_ entry: RemoteEntry, metadata: DirectoryMetadata) -> some View {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes)
        let found = parsed.season.flatMap { season in parsed.episode.flatMap { metadata.episode(season: season, number: $0) } }
        return EpisodeStripCard(
            source: source,
            entry: entry,
            title: found.map { "\($0.label) — \($0.title)" } ?? entry.name,
            isSelected: entry.path == selectedEpisodePath,
            localPicture: localEpisodePicture(for: entry),
            still: found?.stillURL.flatMap(URL.init(string:)),
            poster: metadata.work.posterURL.flatMap(URL.init(string:)),
            episodeNumber: parsed.episode
        ) {
            selectedEpisodePath = entry.path
            model.setWebDAVEpisodeSelection(entry.path, for: source)
        }
    }

    private func play(_ entry: RemoteEntry) async {
        opening = entry.path
        playError = nil
        await model.openRemote(source: source, entry: entry, siblings: entries)
        opening = nil
        // openRemote() is async and reports nothing back; the player appearing is
        // the only success signal. Anything else has to be visible here, because
        // a shell-level toast can be missed while the list still says nothing.
        if model.player?.item.remotePath != entry.path {
            playError = model.statusMessage ?? "无法播放 \(entry.name)"
        }
    }

    /// Acceptance hook (`OPENFUSE_BROWSER_PLAY_FIRST=1`): click the first video
    /// through the real `play(_:)` path once the listing settles, so a script can
    /// assert what a failed open shows without synthetic mouse input.
    ///
    /// `OPENFUSE_BROWSER_DROP_CREDENTIAL=1` deletes the source credential between
    /// the listing and the click with the same API the app uses, which is the
    /// «凭据被删除了» case the review lists: the folder is already on screen, so
    /// the failure has to be shown on this page.
    private func playFirstVideoIfRequested() async {
        guard ProcessInfo.processInfo.environment["OPENFUSE_BROWSER_PLAY_FIRST"] == "1" else { return }
        let delay = ProcessInfo.processInfo.environment["OPENFUSE_BROWSER_PLAY_AFTER"]
            .flatMap(Double.init) ?? 0.5
        for _ in 0..<120 {
            if !isLoading, opening == nil,
               let video = entries.first(where: { !$0.isDirectory && $0.isPlayableVideo }) {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if ProcessInfo.processInfo.environment["OPENFUSE_BROWSER_DROP_CREDENTIAL"] == "1" {
                    CredentialStore.delete(account: source.id)
                }
                if model.player == nil { await play(video) }
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Same visual language as the directory error state, but it does not replace
    /// the list: one unplayable file must not hide the rest of the folder.
    private func playErrorBanner(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                playError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityLabel("关闭播放错误提示")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .artworkEdge(cornerRadius: 12)
        .padding(.horizontal, Metrics.pageInset)
        .padding(.top, 10)
    }

    private func row(_ entry: RemoteEntry) -> some View {
        Button {
            if entry.isDirectory {
                openFolder(entry)
            } else if entry.isPlayableVideo {
                opening = entry.path
                Task { await play(entry) }
            }
        } label: {
            HStack(spacing: 12) {
                if entry.isPlayableVideo, let episode = metadataEpisode(for: entry) {
                    RemoteImage(candidates: [localEpisodePicture(for: entry),
                                             episode.stillURL.flatMap(URL.init(string:)),
                                             directoryMetadata?.work.posterURL.flatMap(URL.init(string:))]
                                .compactMap { $0 }, maxPixelSize: 128) {
                        Theme.elevated
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    FileIcon(entry: entry, size: 32)
                        .frame(width: 40)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let episode = metadataEpisode(for: entry) {
                        Text("\(episode.label) — \(episode.title)")
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    } else if entry.isPlayableVideo, let work = metadataWork(for: entry) {
                        Text(work.title)
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    } else {
                        Text(entry.isDirectory ? entry.folderDisplayName : entry.name)
                            .font(.headline)
                            .foregroundStyle(entry.isDirectory || entry.isPlayableVideo ? Theme.text : Theme.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if entry.isDirectory {
                            Text("文件夹")
                        } else if let episode = metadataEpisode(for: entry), let overview = episode.overview, !overview.isEmpty {
                            Text(overview).lineLimit(1)
                            if let resolution = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes).resolution {
                                Text(resolution)
                            }
                        } else if let work = metadataWork(for: entry), let overview = work.overview, !overview.isEmpty {
                            Text(overview).lineLimit(1)
                            if let year = work.year { Text(String(year)) }
                        } else {
                            Text(byteString(entry.size))
                            if let modified = entry.modifiedAt {
                                Text(modified.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        if !entry.isDirectory && !entry.isPlayableVideo {
                            Text(entry.fileExtension.uppercased())
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.secondary)
                }
                Spacer()
                if opening == entry.path {
                    ProgressView().controlSize(.small)
                } else if entry.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                } else if entry.isPlayableVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardHover(name: entry.name, row: true)
        .accessibilityLabel(entryAccessibilityLabel(entry))
        .accessibilityHint(entry.isDirectory ? "打开文件夹" : (entry.isPlayableVideo ? "播放视频" : ""))
        .disabled(isLoading || (!entry.isDirectory && !entry.isPlayableVideo))
        .opacity(isLoading && entry.isDirectory ? 0.55 : 1)
    }

    /// One label rule for the grid, the list and VoiceOver. Folders use the
    /// same single-segment name as the card title; the parent stays in the
    /// breadcrumb.
    private func entryAccessibilityLabel(_ entry: RemoteEntry) -> String {
        if entry.isDirectory { return "文件夹，\(entry.folderDisplayName)" }
        if let episode = metadataEpisode(for: entry) { return "\(episode.label)，\(episode.title)" }
        return entry.name
    }

    /// Entering a folder is a single canonical transition. Clicks that land
    /// while the previous PROPFIND is still running are dropped, and repeating
    /// the same path is a no-op, so the breadcrumb can never accumulate
    /// duplicate segments.
    private func openFolder(_ entry: RemoteEntry) {
        guard nav.enter(entry.path, busy: isLoading || opening != nil) else { return }
    }

    private func byteString(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func load(path: String) async {
        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil
        errorRecovery = .retry
        do {
            let listing = try await model.loadDirectory(source: source, path: path)
            guard loadToken == token else { return }
            entries = listing
            bareEpisodes = BareEpisodeNames(fileNames: listing.filter { !$0.isDirectory }.map(\.name), folder: path)
            writeDebugBrowser()
        } catch {
            guard loadToken == token else { return }
            errorMessage = error.localizedDescription
            errorRecovery = RemoteDirectoryRecovery.action(for: error)
            entries = []
        }
        guard loadToken == token else { return }
        isLoading = false
        directoryMetadata = nil
        seasonPreview = nil
        seasonPreviewEntry = nil
        if hasVideos {
            metadataLoading = true
            Task {
                let metadata = await model.loadDirectoryMetadata(source: source, path: path, entries: entries)
                guard loadToken == token else { return }
                directoryMetadata = metadata
                metadataLoading = false
                if metadata?.matchState == "networkFailure" {
                    scheduleFailureRetry(token: token)
                }
                if let metadata,
                   ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_METADATA"] == "1" {
                    writeDebugMetadata(metadata)
                }
                if metadata != nil,
                   ProcessInfo.processInfo.environment["OPENFUSE_SHOW_METADATA_DETAIL"] == "1" {
                    showMetadataDetail = true
                }
            }
        } else {
            metadataLoading = false
            let seasons = entries.filter { $0.isDirectory && VideoNaming.seasonNumber(fromFolder: $0.name) != nil }
            if seasons.count == 1, let season = seasons.first,
               let client = model.webdavClientForUI(source: source),
               let seasonEntries = try? await client.list(path: season.path) {
                let metadata = await model.loadDirectoryMetadata(source: source, path: season.path, entries: seasonEntries)
                guard loadToken == token else { return }
                if metadata?.work.kind == .series, metadata?.work.posterURL != nil {
                    seasonPreview = metadata
                    seasonPreviewEntry = season
                }
            }
        }
    }

    private var hasVideos: Bool {
        entries.contains { !$0.isDirectory && $0.isPlayableVideo }
    }

    /// One automatic retry per directory visit: a momentary offline result is
    /// usually followed by a working request. Only while the user is still on
    /// the same directory and the page still shows the failure.
    private func scheduleFailureRetry(token: UUID) {
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard loadToken == token, directoryMetadata?.matchState == "networkFailure" else { return }
            await retryMetadata()
        }
    }

    /// Resolves this directory again without discarding the rest of the
    /// source's cached metadata.
    private func retryMetadata() async {
        let token = loadToken
        metadataLoading = true
        let metadata = await model.retryDirectoryMetadata(source: source, path: currentPath, entries: entries)
        guard loadToken == token else { return }
        directoryMetadata = metadata
        metadataLoading = false
        writeDebugMetadata(metadata)
    }

    /// Acceptance hook (`OPENFUSE_DEBUG_BROWSER=1`): layout, the sidecar toggle
    /// and how many rows the grid is actually showing.
    private func writeDebugBrowser() {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_BROWSER"] == "1" else { return }
        let payload: [String: Any] = [
            "layout": layout.rawValue,
            "showOtherFiles": showOtherFiles,
            "total": entries.count,
            "visible": visibleEntries.count,
        ]
        let dir = AppModel.shared.acceptanceDirectory()
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("browser.json"), options: .atomic)
        }
    }

    /// Acceptance hook (`OPENFUSE_DEBUG_METADATA=1`): the resolved metadata of
    /// the directory on screen, for scripts to assert on.
    private func writeDebugMetadata(_ metadata: DirectoryMetadata?) {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_METADATA"] == "1", let metadata else { return }
        let dir = AppModel.shared.acceptanceDirectory()
        if let data = try? JSONEncoder.openFuse.encode(metadata) {
            try? data.write(to: dir.appendingPathComponent("metadata.json"), options: .atomic)
        }
    }

    private func card(_ entry: RemoteEntry) -> some View {
        Button {
            if entry.isDirectory { openFolder(entry) }
            else if entry.isPlayableVideo {
                Task { await play(entry) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkBox(aspect: 16 / 9) {
                    if !entry.isDirectory, metadataEpisode(for: entry) != nil {
                        // Geometry-driven bucket: the grid card is adaptive
                        // 170–230pt, so a flat 256px was a ~1.8x upscale on
                        // Retina and the poster read as a bad server image.
                        RemoteImage(candidates: [localEpisodePicture(for: entry),
                                                 metadataEpisode(for: entry)?.stillURL.flatMap(URL.init(string:)),
                                                 directoryMetadata?.work.posterURL.flatMap(URL.init(string:))]
                                        .compactMap { $0 },
                                    maxPixelSize: ImageLoadPolicy.maxPixelSize(pointSize: 230)) {
                            ArtworkPlaceholder(systemImage: "film")
                        }
                    } else {
                        ZStack {
                            Theme.panel
                            FileIcon(entry: entry, size: 72)
                        }
                    }
                }
                .overlay {
                    if opening == entry.path {
                        ProgressView()
                            .controlSize(.small)
                            .padding(12)
                            .floatingCapsule()
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.isDirectory ? entry.folderDisplayName :
                            (metadataEpisode(for: entry).map { "\($0.label) — \($0.title)" } ?? entry.name))
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                        // File names wrap, so a folder with videos reserves two
                        // lines for every card and each row stays level. Plain
                        // folder lists need one.
                        .lineLimit(hasVideos ? 2 : 1, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    Text(entry.isDirectory ? "文件夹" : byteString(entry.size))
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .help(entry.isDirectory ? entry.folderDisplayName : entry.name)
        .buttonStyle(.plain)
        .cardHover(name: entry.name)
        .accessibilityLabel(entryAccessibilityLabel(entry))
        .accessibilityHint(entry.isDirectory ? "打开文件夹" : (entry.isPlayableVideo ? "播放视频" : ""))
    }

    private func metadataWork(for entry: RemoteEntry) -> DirectoryWorkMetadata? {
        guard let directoryMetadata else { return nil }
        if directoryMetadata.movieWorks?.isEmpty == false {
            return directoryMetadata.work(for: entry.path)
        }
        return nil
    }

    private func metadataEpisode(for entry: RemoteEntry) -> DirectoryEpisodeMetadata? {
        guard entry.isPlayableVideo, let directoryMetadata else { return nil }
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath, bare: bareEpisodes)
        guard let season = parsed.season, let episode = parsed.episode else { return nil }
        return directoryMetadata.episode(season: season, number: episode)
    }

    private func openMatchEditor() {
        matchTitle = directoryMetadata?.work.title ?? (currentPath as NSString).lastPathComponent
        matchYear = directoryMetadata?.work.year.map(String.init) ?? ""
        showMatchEditor = true
    }

    private var matchEditor: some View {
        SheetScaffold(
            title: "重新匹配影视资料",
            subtitle: "输入正确的片名与年份。选择会按来源和目录保存。",
            systemImage: "text.magnifyingglass",
            width: 460
        ) {
            Form {
                TextField("片名", text: $matchTitle)
                TextField("年份（可选）", text: $matchYear)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Spacer()
            Button("取消") { showMatchEditor = false }
                .keyboardShortcut(.cancelAction)
            Button("保存并重新匹配") {
                let year = Int(matchYear.trimmingCharacters(in: .whitespaces))
                model.setDirectoryMatch(source: source, path: currentPath, title: matchTitle, year: year)
                showMatchEditor = false
                Task { await refreshMetadata() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(matchTitle.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func refreshMetadata() async {
        metadataLoading = true
        directoryMetadata = await model.refreshDirectoryMetadata(source: source, path: currentPath, entries: entries)
        metadataLoading = false
    }
}

/// One line under an overview that arrived in a language other than the one
/// in effect, so an English synopsis under a Chinese UI is explained instead
/// of looking like a bug. Hidden when the languages match or the source did not
/// report one.
struct OverviewLanguageHint: View {
    let overviewLanguage: String?

    private var text: String? {
        let current = MetadataLanguage.current()
        // zh.wikipedia reports its extract as "zh" while serving it in the
        // requested Hans/Hant variant; the base code decides, so a Chinese
        // synopsis under a Chinese choice never gets this line.
        guard let overviewLanguage, !overviewLanguage.isEmpty,
              !current.matchesRecordedLanguage(overviewLanguage) else { return nil }
        let shown = MetadataLanguage.displayName(for: overviewLanguage)
        // English under another choice is a fallback the user cannot change in
        // Settings; only other languages point there.
        if overviewLanguage == "en" {
            return "暂无\(MetadataLanguage.displayName(for: current.identifier))简介，显示\(shown)资料"
        }
        return "简介为\(shown)资料，可在「设置 › 影视资料」切换语言"
    }

    var body: some View {
        if let text {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
        }
    }
}

/// One episode of the season strip. The picture follows Jellyfin's order: a
/// same-folder picture named after the episode, the metadata still, a frame
/// captured from the video, then the work poster. While the frame is being
/// captured the number placeholder stays with a spinner; the poster only
/// appears once capturing has failed, so a season never shows twelve copies
/// of the poster while the frames are still on their way.
private struct EpisodeStripCard: View {
    @EnvironmentObject private var model: AppModel
    let source: WebDAVSource
    let entry: RemoteEntry
    let title: String
    let isSelected: Bool
    let localPicture: URL?
    let still: URL?
    let poster: URL?
    let episodeNumber: Int?
    let onSelect: () -> Void

    @State private var frameURL: URL?
    @State private var frameFailed = false
    @State private var isCapturing = false

    private var candidates: [URL] {
        if let localPicture { return [localPicture] }
        if let still { return [still] }
        if let frameURL { return [frameURL] }
        if frameFailed, let poster { return [poster] }
        return []
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                EpisodeStillFrame(isSelected: isSelected) {
                    RemoteImage(candidates: candidates, maxPixelSize: ImageLoadPolicy.maxPixelSize(pointSize: 216)) {
                        Self.placeholder(episodeNumber: episodeNumber)
                    }
                    if isCapturing {
                        ProgressView().controlSize(.small)
                    }
                }
                Text(title)
                    .font(.headline)
                    .foregroundStyle(isSelected ? Theme.accent : Theme.text)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            }
            .frame(width: 216, alignment: .leading)
            .contentShape(Rectangle())
        }
        .help(title)
        .cardHover(name: entry.name)
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: entry.path) { await captureFrameIfNeeded() }
    }

    /// Only visible cards reach this (the strip is lazy), and only those
    /// without any picture of their own open the video.
    private func captureFrameIfNeeded() async {
        guard localPicture == nil, still == nil, frameURL == nil, !frameFailed else { return }
        isCapturing = true
        frameURL = await model.episodeThumbnail(for: entry, source: source)
        isCapturing = false
        if frameURL == nil {
            frameFailed = true
        }
    }

    /// The episode number, so a strip is still readable with no network at all.
    static func placeholder(episodeNumber: Int?) -> some View {
        ZStack {
            Theme.elevated
            if let episodeNumber {
                Text("\(episodeNumber)")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.secondary)
            } else {
                Image(systemName: "film.fill").foregroundStyle(Theme.secondary)
            }
        }
    }
}

private struct DirectoryMetadataHeader: View {
    let metadata: DirectoryMetadata
    let loading: Bool
    var onDetail: () -> Void
    var onRefresh: () -> Void

    var body: some View {
        let multiMovie = (metadata.movieWorks?.count ?? 0) > 1
        HStack(alignment: .top, spacing: 16) {
            if !multiMovie, let poster = metadata.work.posterURL, let url = URL(string: poster) {
                ArtworkBox(aspect: 2 / 3, cornerRadius: 8) {
                    RemoteImage(url: url, maxPixelSize: 256) { Theme.elevated }
                }
                .frame(width: 72)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(multiMovie ? "影片文件夹" : metadata.work.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Theme.text)
                    if !multiMovie, let year = metadata.work.year {
                        Text(String(year)).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 8)
                    if !multiMovie {
                        Button(metadata.work.kind == .movie ? "影片详情" : "剧集详情") { onDetail() }
                            .secondaryActionStyle()
                    }
                }
                if !multiMovie {
                    RatingChips(ratings: metadata.work.allRatings)
                    if let overview = metadata.work.overview, !overview.isEmpty {
                        ExpandableOverview(text: overview, collapsedLines: 2, fontSize: 12.5)
                        OverviewLanguageHint(overviewLanguage: metadata.work.overviewLanguage)
                    }
                }
                HStack(spacing: 8) {
                    Text("\(multiMovie ? "\(metadata.movieWorks?.count ?? 0) 部影片" : (metadata.work.kind == .movie ? "影片" : "剧集")) · \(metadata.matchNote ?? metadata.sourceLabel)")
                        .foregroundStyle(metadata.matchState == "networkFailure" || metadata.matchState == "noCandidates"
                                         ? Theme.warning
                                         : Theme.secondary)
                    Button("重新匹配") { onRefresh() }
                        .buttonStyle(.link)
                        .disabled(loading)
                    if loading { ProgressView().controlSize(.mini) }
                }
                .font(.callout)
            }
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .artworkEdge(cornerRadius: 14)
    }
}

/// 16:9 episode picture with the shared selection treatment. A tinted border is
/// invisible to anyone who cannot separate the hue, so the badge repeats it.
struct EpisodeStillFrame<Picture: View>: View {
    let isSelected: Bool
    var progress: Double = 0
    @ViewBuilder var picture: () -> Picture

    var body: some View {
        ArtworkBox(aspect: 16 / 9) {
            ZStack { picture() }
        }
        .overlay(alignment: .bottom) {
            if progress > 0 {
                WatchProgressBar(value: progress)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Metrics.cardRadius + 3, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 3)
                    .padding(-3)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Theme.accentFill)
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The icon Finder shows for this kind of file.
private struct FileIcon: View {
    let entry: RemoteEntry
    let size: CGFloat

    var body: some View {
        Image(nsImage: Self.icon(for: entry))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private static func icon(for entry: RemoteEntry) -> NSImage {
        let type: UTType = entry.isDirectory
            ? .folder
            : UTType(filenameExtension: entry.fileExtension) ?? (entry.isPlayableVideo ? .movie : .data)
        return NSWorkspace.shared.icon(for: type)
    }
}

struct AddSourceSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// Non-nil when the sheet only asks for the password of an existing source
    /// (the directory error page and the source card's «更新密码…» both use it).
    var existing: WebDAVSource? = nil

    @State private var name = ""
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var warningMessage: String?
    @State private var sessionOnly = CredentialStore.defaultMode == .session
    /// Set when the user closes the sheet mid-submit. The in-flight request is
    /// not cancellable (a PROPFIND may already be on the wire), but its result
    /// must not dismiss an already-closed sheet or drag the user into a source
    /// they believed they had cancelled.
    @State private var cancelled = false

    init(existing: WebDAVSource? = nil) {
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _url = State(initialValue: existing?.baseURL.absoluteString ?? "")
        _username = State(initialValue: existing?.username ?? "")
        _sessionOnly = State(initialValue: CredentialStore.defaultMode == .session)
    }

    private var isUpdate: Bool { existing != nil }

    var body: some View {
        SheetScaffold(
            title: isUpdate ? "更新 \(existing?.name ?? "") 的密码" : "添加 WebDAV 来源",
            subtitle: isUpdate
                ? "地址和用户名决定来源的标识，不能在这里修改。保存前会重新读取根目录，用来确认新密码。"
                : "支持 OpenList、Nextcloud、群晖等 WebDAV 服务。",
            systemImage: isUpdate ? "key.fill" : "externaldrive.connected.to.line.below.fill",
            width: 540
        ) {
            Form {
                Section {
                    TextField("名称", text: $name, prompt: Text(isUpdate ? "例如：OpenList" : "留空则使用服务器主机名"))
                        .disabled(isUpdate)
                    TextField("服务器地址", text: $url, prompt: Text(verbatim: "https://example.com:5244/dav/"))
                        .textContentType(.URL)
                        .disabled(isUpdate)
                    TextField("用户名", text: $username)
                        .disabled(isUpdate)
                    SecureField(isUpdate ? "新密码（必填）" : "密码", text: $password)
                } footer: {
                    Text("OpenList 的 WebDAV 根路径通常是 /dav/。")
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
                Section {
                    Toggle(isOn: $sessionOnly) {
                        Text("仅本次会话")
                        Text("不写入 Keychain，退出后需重新输入密码")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            CredentialForm.ErrorLine(message: errorMessage)
                .padding(.horizontal, 24)
            if let warningMessage {
                // A source that only exists in memory must not be dismissed
                // silently: the user has to know the password will be asked for
                // again after a restart.
                Label(warningMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
            }
        } footer: {
            Spacer()
            if warningMessage != nil {
                Button("知道了") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("取消") {
                    cancelled = true
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    Task { await submit() }
                } label: {
                    CredentialForm.SubmitLabel(title: isUpdate ? "验证并保存" : "连接并保存", busy: isBusy)
                }
                .keyboardShortcut(.defaultAction)
                // `url` is prefilled from the existing source and the other
                // fields are disabled, so `url.isEmpty` alone left 验证并保存
                // enabled with an empty password — and `CredentialStore.save`
                // would overwrite the working Keychain password with "".
                .disabled(isBusy || url.isEmpty || (isUpdate && password.isEmpty))
            }
        }
        .onAppear { scheduleAutofill() }
        // A half-typed server URL / username / password must not vanish on Esc.
        .protectTypedCredentials(!name.isEmpty || !url.isEmpty || !username.isEmpty || !password.isEmpty)
    }

    /// Acceptance hook (`OPENFUSE_ADD_SOURCE_AUTOFILL=名称|地址|用户|密码`).
    private func scheduleAutofill() {
        guard !isUpdate,
              let raw = ProcessInfo.processInfo.environment["OPENFUSE_ADD_SOURCE_AUTOFILL"],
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
        warningMessage = nil
        let outcome = await model.addSource(
            name: name,
            urlText: url,
            username: username,
            password: password,
            rememberInKeychain: !sessionOnly
        )
        isBusy = false
        // Cancelled while the request was in flight: the source may exist now,
        // but navigating would contradict the cancel. Say so instead of
        // silently dropping the user somewhere they did not ask to go.
        guard !cancelled else {
            if let source = outcome?.source {
                model.showStatus("已添加 \(source.name)，可从侧栏打开")
            }
            return
        }
        switch SourceFormStep.step(for: outcome, statusMessage: model.statusMessage) {
        case .close:
            dismiss()
            if !isUpdate, let source = outcome?.source {
                model.browse(source)
            }
        case .showError(let message):
            errorMessage = message
        case .showWarning(let warning):
            // Stay open so the warning is actually read; 知道了 closes the form.
            warningMessage = warning
        }
    }
}


private struct DirectoryDetailPanel: View {
    let metadata: DirectoryMetadata
    @Environment(\.dismiss) private var dismiss

    private var multiMovie: Bool { (metadata.movieWorks?.count ?? 0) > 1 }
    private var episodes: [DirectoryEpisodeMetadata] {
        metadata.episodes.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack(alignment: .bottom, spacing: 24) {
                        if let poster = metadata.work.posterURL, let url = URL(string: poster) {
                            ArtworkBox(aspect: 2 / 3, cornerRadius: 12) {
                                RemoteImage(url: url, maxPixelSize: 512) { Theme.elevated }
                            }
                            .frame(width: 160)
                            .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(metadata.work.title)
                                .font(.largeTitle.weight(.bold))
                                .textSelection(.enabled)
                            MetaLine(parts: [
                                metadata.work.year.map(String.init) ?? "",
                                metadata.work.kind == .movie ? "电影" : "电视剧",
                                metadata.work.imdbID.map { "IMDb \($0)" } ?? "",
                            ])
                            if !multiMovie {
                                RatingChips(ratings: metadata.work.allRatings)
                                if let overview = metadata.work.overview, !overview.isEmpty {
                                    ExpandableOverview(text: overview, collapsedLines: 5, fontSize: 13, lineSpacing: 3)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    if !episodes.isEmpty {
                        SectionHeader(title: "剧集", detail: "\(episodes.count) 集")
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(episodes, id: \.key) { episode in
                                episodeRow(episode)
                            }
                        }
                    }
                }
                .padding(28)
            }
            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 720, height: 620)
        .background { AmbientBackdrop(url: metadata.work.posterURL.flatMap(URL.init(string:))) }
    }

    private func episodeRow(_ episode: DirectoryEpisodeMetadata) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if let still = episode.stillURL, let url = URL(string: still) {
                ArtworkBox(aspect: 16 / 9, cornerRadius: 8) {
                    RemoteImage(url: url, maxPixelSize: 256) { Theme.elevated }
                }
                .frame(width: 128)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(episode.label) — \(episode.title)").font(.headline)
                if let rating = episode.rating {
                    Text("TMDB \(String(format: "%.1f", rating))/10")
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
                if let overview = episode.overview, !overview.isEmpty {
                    ExpandableOverview(text: overview, collapsedLines: 2, fontSize: 12)
                    OverviewLanguageHint(overviewLanguage: episode.overviewLanguage)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

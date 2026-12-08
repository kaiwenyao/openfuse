import AppKit
import OpenFuseCore
import SwiftUI

enum BrowserLayout: String { case grid, list }

struct WebDAVBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: WebDAVSource

    @State private var nav = RemotePathState()
    @State private var entries: [RemoteEntry] = []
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
            header
            Divider().overlay(Theme.stroke)
            if let playError {
                playErrorBanner(playError)
            }
            content
        }
        .background(Theme.background.ignoresSafeArea())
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
        .overlay {
            if showMetadataDetail, let directoryMetadata {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture { showMetadataDetail = false }
                    DirectoryDetailPanel(
                        metadata: directoryMetadata,
                        onClose: { showMetadataDetail = false }
                    )
                    .frame(width: 680, height: 600)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button {
                // Going back only shrinks the canonical stack, so it is always
                // safe even while a listing loads; `.task(id:)` cancels the old
                // request and the load token discards a late response.
                if !nav.up() {
                    model.route = .home
                }
            } label: {
                Image(systemName: nav.isRoot ? "xmark" : "chevron.left")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(Theme.elevated, in: Circle())
            }
            .buttonStyle(.plain)
            .help(nav.isRoot ? "关闭来源" : "返回上一级")
            .accessibilityLabel(nav.isRoot ? "关闭来源" : "返回上一级")

            VStack(alignment: .leading, spacing: 3) {
                Text(source.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(source.baseURL.absoluteString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            }

            HStack(spacing: 6) {
                Button {
                    nav.reset()
                } label: {
                    Text(source.name)
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondary)

                ForEach(Array(pathStack.indices.dropFirst()), id: \.self) { index in
                    Text("/").foregroundStyle(Theme.secondary.opacity(0.6))
                    Button {
                        nav.jump(to: index)
                    } label: {
                        Text(RemotePath.displayName(pathStack[index]))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == pathStack.count - 1 ? Theme.text : Theme.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.panel, in: Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)

            Button {
                guard !isLoading else { return }
                Task { await load(path: currentPath) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Theme.elevated, in: Circle())
            }
            .buttonStyle(.plain)
            .help("刷新")
            .accessibilityLabel("刷新目录")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && entries.isEmpty {
            Spacer()
            ProgressView("正在读取目录…")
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
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    if errorRecovery == .enterPassword {
                        // The password is gone (session-only source after a
                        // restart). Asking for it again is the only way forward.
                        Button("输入密码") {
                            waitingForPassword = true
                            model.requestPasswordUpdate(for: source)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button("重试") {
                        Task { await load(path: currentPath) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer()
        } else if visibleEntries.isEmpty {
            VStack(spacing: 0) {
                if !entries.isEmpty { layoutBar }
                Spacer()
                Text(BrowserEntryVisibility.emptyMessage(visibleCount: 0, totalCount: entries.count))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                Spacer()
            }
        } else if isSeasonDetail && !showRawFiles && (directoryMetadata != nil || metadataLoading) {
            // The skeleton is only shown while the metadata is genuinely in
            // flight; if the request fails we fall back to the file grid rather
            // than leaving the user on a placeholder forever.
            seasonDetailPage
        } else if let preview = seasonPreview, let seasonEntry = seasonPreviewEntry, !showRawFiles {
            singleSeasonPoster(preview: preview, seasonEntry: seasonEntry)
        } else {
            VStack(spacing: 0) {
                if let metadata = directoryMetadata {
                    DirectoryMetadataHeader(
                        metadata: metadata,
                        loading: metadataLoading,
                        onDetail: { showMetadataDetail = true },
                        onRefresh: { openMatchEditor() }
                    )
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                } else if metadataLoading, hasVideos {
                    // Same geometry as `DirectoryMetadataHeader` (62x93 poster,
                    // 12/6 vertical padding). The old shrink-wrapped spinner row
                    // was ~77pt shorter, so everything above the fold jumped when
                    // the metadata landed mid-scroll.
                    HStack(alignment: .top, spacing: 14) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.elevated)
                            .frame(width: 62, height: 93)
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                                .frame(width: 180, height: 16)
                            RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                                .frame(width: 90, height: 11)
                            RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                                .frame(width: 260, height: 10)
                            RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                                .frame(width: 210, height: 10)
                            Spacer(minLength: 0)
                        }
                        .frame(height: 93, alignment: .top)
                        Spacer(minLength: 0)
                        ProgressView().controlSize(.small)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                    .accessibilityElement()
                    .accessibilityLabel("正在匹配影视资料")
                } else if hasVideos {
                    HStack {
                        Text("未匹配到影视资料，点按即可播放")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                        Spacer()
                        Button("重新匹配") { openMatchEditor() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                }

                layoutBar

                ScrollViewReader { proxy in
                    ScrollView {
                        let paths = visibleEntries.map(\.path)
                        let columns = layout == .grid
                            ? adaptiveColumnCount(width: gridWidth, minimum: 170, spacing: 18)
                            : 1
                        let reveal: (String) -> Void = { target in
                            withAnimation(Theme.reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                        if layout == .grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 18, alignment: .top)], spacing: 20) {
                                ForEach(visibleEntries) { entry in
                                    card(entry)
                                        .id(entry.path)
                                        .gridFocus(id: entry.path, paths: paths, columns: columns, focused: $focusedPath, reveal: reveal)
                                }
                            }
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(key: GridWidthKey.self, value: geo.size.width)
                                }
                            }
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleEntries) { entry in
                                    row(entry)
                                        .id(entry.path)
                                        .gridFocus(id: entry.path, paths: paths, columns: columns, focused: $focusedPath, reveal: reveal)
                                    Divider().overlay(Theme.stroke.opacity(0.5))
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                        }
                    }
                    .onPreferenceChange(GridWidthKey.self) { gridWidth = $0 }
                }
            }
        }
    }

    private var visibleEntries: [RemoteEntry] {
        BrowserEntryVisibility.visible(entries, showOtherFiles: showOtherFiles)
    }

    private var layoutBar: some View {
        HStack {
            Toggle("显示其他文件", isOn: $showOtherFiles)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondary)
            Spacer()
            Picker("布局", selection: $layout) {
                // 裸 Image 的分段控件会读作 "Square Grid 2x2" / "List Bullet"。
                // 用 Label + .iconOnly 让 VoiceOver 读中文。
                Label("网格", systemImage: "square.grid.2x2")
                    .labelStyle(.iconOnly)
                    .tag(BrowserLayout.grid)
                Label("列表", systemImage: "list.bullet")
                    .labelStyle(.iconOnly)
                    .tag(BrowserLayout.list)
            }
            .pickerStyle(.segmented)
            .frame(width: 92)
            .labelsHidden()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 4)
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
            let a = VideoNaming.parse(fileName: $0.name, parentFolder: currentPath)
            let b = VideoNaming.parse(fileName: $1.name, parentFolder: currentPath)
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
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 20) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.elevated)
                        .frame(width: 150, height: 225)
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 6).fill(Theme.elevated)
                            .frame(width: 240, height: 26)
                        RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                            .frame(width: 150, height: 12)
                        RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                            .frame(width: 320, height: 11)
                        RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                            .frame(width: 280, height: 11)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 225, alignment: .top)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)

                HStack {
                    Text("剧集").font(.system(size: 14, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 24)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(episodeEntries) { _ in
                            VStack(alignment: .leading, spacing: 5) {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Theme.elevated)
                                    .frame(width: 168, height: 94)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Theme.elevated)
                                    .frame(width: 120, height: 11)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var seasonDetailPage: some View {
        if let metadata = directoryMetadata {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 20) {
                        poster(url: metadata.work.posterURL, width: 150, height: 225)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(metadata.work.title).font(.system(size: 26, weight: .bold))
                            Text("\(seasonLabel) · \(metadata.work.year.map(String.init) ?? "")")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            if metadata.matchState == "networkFailure" {
                                // Same wording as the grid header, plus a way
                                // out: a momentary offline result is gone
                                // after one more attempt.
                                HStack(spacing: 8) {
                                    Text(metadata.matchNote ?? "网络不可用，显示本地资料")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.warning)
                                    Button("重试") { Task { await retryMetadata() } }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                        .disabled(metadataLoading)
                                    if metadataLoading { ProgressView().controlSize(.small) }
                                }
                            }
                            if let overview = metadata.work.overview, !overview.isEmpty {
                                ExpandableOverview(
                                    text: overview,
                                    collapsedLines: 4,
                                    fontSize: 12,
                                    resetID: currentPath + MetadataLanguage.current().identifier,
                                    onToggle: { writeDebugSeason(workOverviewExpanded: $0) },
                                    autoExpandRank: 1
                                )
                                OverviewLanguageHint(overviewLanguage: metadata.work.overviewLanguage)
                            }
                            ratingChips(metadata.work.allRatings)
                            if let entry = selectedEpisodeEntry {
                                Button {
                                    Task { await play(entry) }
                                } label: {
                                    Label("播放 \(episodeTitle(entry, metadata: metadata))", systemImage: "play.fill")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(Theme.accent, in: Capsule())
                                        .foregroundStyle(Theme.background)
                                }
                                .buttonStyle(.plain)
                                Text(technicalLine(for: entry))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 24)

                    HStack {
                        Text("剧集").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("查看文件") { showRawFiles = true }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.horizontal, 24)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(episodeEntries) { entry in
                                episodeCard(entry, metadata: metadata)
                            }
                        }
                        .padding(.horizontal, 24)
                    }

                    if let selected = selectedEpisodeEntry {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前选集").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                            Text(episodeTitle(selected, metadata: metadata))
                                .font(.system(size: 13, weight: .medium))
                                .textSelection(.enabled)
                            Text(selected.name).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondary)
                            // The synopsis belongs to this file's season and episode number, so
                            // switching the strip selection switches the text with it.
                            if let overview = metadataEpisode(for: selected)?.overview, !overview.isEmpty {
                                ExpandableOverview(
                                    text: overview,
                                    collapsedLines: 4,
                                    fontSize: 12,
                                    resetID: selected.path + MetadataLanguage.current().identifier,
                                    onToggle: { writeDebugSeason(episodeOverviewExpanded: $0) },
                                    autoExpandRank: 2
                                )
                                OverviewLanguageHint(overviewLanguage: metadataEpisode(for: selected)?.overviewLanguage)
                            } else {
                                Text("暂无单集简介")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        .padding(.horizontal, 24)
                        .onAppear {
                            autoSelectEpisodeIfRequested()
                            writeDebugSeason()
                        }
                        .onChange(of: selectedEpisodePath) { _, _ in writeDebugSeason() }
                    }
                }
                .padding(.vertical, 18)
            }
        } else {
            seasonDetailSkeleton
        }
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
            VStack(alignment: .leading, spacing: 16) {
                Button { openFolder(seasonEntry) } label: {
                    HStack(alignment: .top, spacing: 20) {
                        poster(url: preview.work.posterURL, width: 190, height: 285)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(preview.work.title).font(.system(size: 28, weight: .bold))
                            Text(seasonEntry.folderDisplayName)
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                            Text(preview.work.year.map(String.init) ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            if let overview = preview.work.overview, !overview.isEmpty {
                                ExpandableOverview(
                                    text: overview,
                                    collapsedLines: 4,
                                    fontSize: 12,
                                    resetID: seasonEntry.path + MetadataLanguage.current().identifier
                                )
                            }
                            ratingChips(preview.work.allRatings)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preview.work.title)，\(seasonEntry.folderDisplayName)")
                .accessibilityHint("打开该季目录")
                .padding(.horizontal, 26)
                HStack {
                    Text("该季目录").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("查看文件") {
                        openFolder(seasonEntry)
                        showRawFiles = true
                    }
                        .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 26)
            }
            .padding(.vertical, 20)
        }
    }

    private func poster(url: String?, width: CGFloat, height: CGFloat) -> some View {
        RemoteImage(url: url.flatMap(URL.init(string:)), maxPixelSize: 512) {
            Theme.elevated
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Shown while an episode picture loads or when it cannot: the episode
    /// number, so a season strip is still readable with no network at all.
    private func stillPlaceholder(for entry: RemoteEntry) -> some View {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath)
        return EpisodeStripCard.placeholder(episodeNumber: parsed.episode)
    }

    /// A picture that sits next to the episode and names it (Jellyfin's
    /// `S01E01-thumb.jpg` or `S01E01.jpg`): the listing already holds it, so
    /// this costs no request and wins over every other source.
    private func localEpisodePicture(for entry: RemoteEntry) -> URL? {
        EpisodeThumbPolicy.sidecar(for: entry, among: entries)?.url
    }

    private func ratingChips(_ ratings: [String]) -> some View {
        Group {
            if !ratings.isEmpty {
                HStack(spacing: 6) {
                    ForEach(ratings, id: \.self) { rating in
                        Text(rating).font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Theme.elevated, in: Capsule())
                    }
                }
            }
        }
    }

    private var seasonLabel: String {
        let parsed = VideoNaming.seasonNumber(fromFolder: (currentPath as NSString).lastPathComponent)
        return parsed.map { String(format: "第 %02d 季", $0) } ?? "季"
    }

    private func episodeTitle(_ entry: RemoteEntry, metadata: DirectoryMetadata) -> String {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath)
        if let season = parsed.season, let number = parsed.episode,
           let found = metadata.episode(season: season, number: number) {
            return "\(found.label) — \(found.title)"
        }
        return entry.name
    }

    private func technicalLine(for entry: RemoteEntry) -> String {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath)
        return [byteString(entry.size), parsed.resolution].compactMap { $0 }.joined(separator: " · ")
    }

    private func episodeCard(_ entry: RemoteEntry, metadata: DirectoryMetadata) -> some View {
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath)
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
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                playError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityLabel("关闭播放错误提示")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel)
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
                        RoundedRectangle(cornerRadius: 5).fill(Theme.elevated)
                    }
                    .frame(width: 80, height: 45)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    entryIcon(entry)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let episode = metadataEpisode(for: entry) {
                        Text("\(episode.label) — \(episode.title)")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    } else if entry.isPlayableVideo, let work = metadataWork(for: entry) {
                        Text(work.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    } else {
                        Text(entry.isDirectory ? entry.folderDisplayName : entry.name)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(entry.isDirectory || entry.isPlayableVideo ? Theme.text : Theme.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if entry.isDirectory {
                            Text("文件夹")
                        } else if let episode = metadataEpisode(for: entry), let overview = episode.overview, !overview.isEmpty {
                            Text(overview).lineLimit(1)
                            if let resolution = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath).resolution {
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
                    .font(.system(size: 11))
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
                    Image(systemName: "play.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.vertical, 9)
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
            VStack(alignment: .leading, spacing: 7) {
                Group {
                    if entry.isDirectory {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.elevated)
                            Image(systemName: "folder.fill")
                                .font(.system(size: 30, weight: .regular))
                                .foregroundStyle(Theme.accent)
                        }
                    } else if metadataEpisode(for: entry) != nil {
                        // Geometry-driven bucket: the grid card is adaptive
                        // 170–230pt, so a flat 256px was a ~1.8x upscale on
                        // Retina and the poster read as a bad server image.
                        let posterPixels = ImageLoadPolicy.maxPixelSize(pointSize: 230)
                        RemoteImage(candidates: [localEpisodePicture(for: entry),
                                                 metadataEpisode(for: entry)?.stillURL.flatMap(URL.init(string:)),
                                                 directoryMetadata?.work.posterURL.flatMap(URL.init(string:))]
                                        .compactMap { $0 },
                                    maxPixelSize: posterPixels) {
                            ZStack {
                                Theme.elevated
                                Image(systemName: "film").font(.system(size: 26)).foregroundStyle(Theme.secondary)
                            }
                        }
                    } else {
                        ZStack {
                            Theme.elevated
                            Image(systemName: "film").font(.system(size: 26)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(entry.isDirectory ? 16/9 : (metadataEpisode(for: entry) != nil ? 16/9 : 16/9), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(entry.isDirectory ? entry.folderDisplayName :
                        (metadataEpisode(for: entry).map { "\($0.label) — \($0.title)" } ?? entry.name))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    // Every card reserves two title lines, so a name that
                    // wraps cannot make its card taller than its neighbours
                    // and shift its thumbnail and subtitle within the row.
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.isDirectory ? "文件夹" : byteString(entry.size))
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .contentShape(Rectangle())
        }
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
        let parsed = VideoNaming.parse(fileName: entry.name, parentFolder: currentPath)
        guard let season = parsed.season, let episode = parsed.episode else { return nil }
        return directoryMetadata.episode(season: season, number: episode)
    }

    private func openMatchEditor() {
        matchTitle = directoryMetadata?.work.title ?? (currentPath as NSString).lastPathComponent
        matchYear = directoryMetadata?.work.year.map(String.init) ?? ""
        showMatchEditor = true
    }

    private var matchEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重新匹配影视资料")
                .font(.system(size: 17, weight: .semibold))
            Text("输入正确的片名与年份；保存后会清除本目录缓存并重新匹配，选择会按来源和目录持久化。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("片名", text: $matchTitle)
            TextField("年份（可选）", text: $matchYear)
            HStack {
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
        .padding(20)
        .frame(width: 440)
        .background(Theme.background)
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
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    RemoteImage(candidates: candidates, maxPixelSize: 256) {
                        Self.placeholder(episodeNumber: episodeNumber)
                    }
                    if isCapturing {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 168, height: 94)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(isSelected ? Theme.accent : .clear, lineWidth: 2))
                // A tinted border and tinted title are invisible to anyone who
                // cannot separate the hue; the badge and the trait carry the
                // same information without relying on colour.
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Theme.background, Theme.accent)
                            .padding(5)
                            .accessibilityHidden(true)
                    }
                }
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.text)
                    .lineLimit(1)
            }
            .frame(width: 168)
            .contentShape(Rectangle())
        }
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
            RoundedRectangle(cornerRadius: 8).fill(Theme.elevated)
            if let episodeNumber {
                Text(String(format: "%02d", episodeNumber))
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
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
        HStack(alignment: .top, spacing: 14) {
            if !multiMovie, let poster = metadata.work.posterURL, let url = URL(string: poster) {
                RemoteImage(url: url, maxPixelSize: 256) {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.elevated)
                }
                .frame(width: 62, height: 93)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(multiMovie ? "影片文件夹" : metadata.work.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if !multiMovie, let year = metadata.work.year {
                        Text(String(year))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                if !multiMovie, !metadata.work.allRatings.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(metadata.work.allRatings, id: \.self) { rating in
                            Text(rating)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Theme.elevated, in: Capsule())
                                .foregroundStyle(Theme.text)
                        }
                    }
                }
                if !multiMovie, let overview = metadata.work.overview, !overview.isEmpty {
                    ExpandableOverview(text: overview, collapsedLines: 2, fontSize: 11)
                    OverviewLanguageHint(overviewLanguage: metadata.work.overviewLanguage)
                }
                HStack(spacing: 10) {
                    if !multiMovie {
                        Button(metadata.work.kind == .movie ? "影片详情" : "剧集详情") { onDetail() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    }
                    Button {
                        onRefresh()
                    } label: {
                        if loading { ProgressView().controlSize(.small) } else { Text("刷新资料") }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .disabled(loading)
                    Spacer()
                    Text("\(multiMovie ? "\(metadata.movieWorks?.count ?? 0) 部影片" : (metadata.work.kind == .movie ? "影片" : "剧集")) · \(metadata.matchNote ?? metadata.sourceLabel)")
                        .font(.system(size: 11))
                        .foregroundStyle(metadata.matchState == "networkFailure" || metadata.matchState == "noCandidates"
                                         ? Theme.warning
                                         : Theme.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stroke, lineWidth: 1))
    }
}

@ViewBuilder
private func entryIcon(_ entry: RemoteEntry) -> some View {
    if entry.isDirectory {
        Image(systemName: "folder.fill").foregroundStyle(Theme.accent)
    } else if entry.isPlayableVideo {
        Image(systemName: "film.fill").foregroundStyle(Theme.warm)
    } else if SubtitleCatalog.subtitleExtensions.contains(entry.fileExtension) {
        Image(systemName: "captions.bubble.fill").foregroundStyle(Theme.secondary)
    } else {
        Image(systemName: "doc.fill").foregroundStyle(Theme.secondary)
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
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isUpdate ? "更新 \(existing?.name ?? "") 的密码" : "添加 WebDAV 来源")
                        .font(.system(size: 18, weight: .semibold))
                    Text(isUpdate
                         ? "地址和用户名决定来源的标识，不能在这里修改。保存前会重新读取根目录，用来确认新密码。"
                         : "OpenList、Nextcloud、群晖等提供 WebDAV 的服务均可。密码默认存入本机 Keychain，不会写入明文文件。")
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
                TextField("名称", text: $name, prompt: Text(isUpdate ? "例如：OpenList" : "留空则使用服务器主机名"))
                    .disabled(isUpdate)
                TextField("服务器地址", text: $url, prompt: Text("https://example.com:5244/dav/"))
                    .textContentType(.URL)
                    .disabled(isUpdate)
                TextField("用户名", text: $username)
                    .disabled(isUpdate)
                SecureField(isUpdate ? "新密码（必填）" : "密码", text: $password)
                Toggle("仅本次会话（不写入 Keychain，退出后需重新输入）", isOn: $sessionOnly)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            CredentialForm.ErrorLine(message: errorMessage)
            if let warningMessage {
                // A source that only exists in memory must not be dismissed
                // silently: the user has to know the password will be asked for
                // again after a restart.
                VStack(alignment: .leading, spacing: 8) {
                    Text(warningMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("知道了") { dismiss() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }

            HStack {
                Text(isUpdate
                     ? "示例：OpenList 的 WebDAV 根路径通常是 /dav/。"
                     : "示例：OpenList 的 WebDAV 根路径通常是 /dav/，百度网盘目录会按原结构显示。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                if warningMessage == nil {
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
        }
        .padding(22)
        .frame(width: 560)
        .background(Theme.background)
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
    var onClose: () -> Void

    var body: some View {
        let multiMovie = (metadata.movieWorks?.count ?? 0) > 1
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(metadata.work.kind == .movie ? "影片详情" : "剧集详情")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("关闭") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        if let poster = metadata.work.posterURL, let url = URL(string: poster) {
                            RemoteImage(url: url, maxPixelSize: 512) {
                                RoundedRectangle(cornerRadius: 10).fill(Theme.elevated)
                            }
                            .frame(width: 120, height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(metadata.work.title)
                                .font(.system(size: 20, weight: .semibold))
                            HStack(spacing: 8) {
                                if let year = metadata.work.year {
                                    Text(String(year)).foregroundStyle(Theme.secondary)
                                }
                                Text(metadata.work.kind == .movie ? "电影" : "电视剧")
                                    .foregroundStyle(Theme.secondary)
                            }
                            .font(.system(size: 12))
                            if !multiMovie, !metadata.work.allRatings.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(metadata.work.allRatings, id: \.self) { rating in
                                        Text(rating)
                                            .font(.system(size: 11, weight: .semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Theme.elevated, in: Capsule())
                                    }
                                }
                            }
                            if let imdbID = metadata.work.imdbID {
                                Text("IMDb ID \(imdbID)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.secondary)
                            }
                            if !multiMovie, let overview = metadata.work.overview, !overview.isEmpty {
                                ExpandableOverview(text: overview, collapsedLines: 4, fontSize: 12)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    if !metadata.episodes.isEmpty {
                        Text("剧集")
                            .font(.system(size: 14, weight: .semibold))
                        LazyVStack(spacing: 10) {
                            ForEach(metadata.episodes.sorted { ($0.season, $0.number) < ($1.season, $1.number) }, id: \.key) { episode in
                                HStack(alignment: .top, spacing: 10) {
                                    if let still = episode.stillURL, let url = URL(string: still) {
                                        RemoteImage(url: url, maxPixelSize: 128) {
                                            RoundedRectangle(cornerRadius: 6).fill(Theme.elevated)
                                        }
                                        .frame(width: 96, height: 54)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(episode.label) — \(episode.title)")
                                            .font(.system(size: 12.5, weight: .medium))
                                        if let overview = episode.overview, !overview.isEmpty {
                                            ExpandableOverview(text: overview, collapsedLines: 2, fontSize: 10.5)
                                            OverviewLanguageHint(overviewLanguage: episode.overviewLanguage)
                                        }
                                        if let rating = episode.rating {
                                            Text("TMDB \(String(format: "%.1f", rating))/10")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(Theme.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
        .background(Theme.background)
    }
}

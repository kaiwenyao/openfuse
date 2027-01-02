import OpenFuseData
import SwiftUI

/// On-demand WebDAV / OpenList browser. One PROPFIND (Depth 1) per directory,
/// using the same path rules as the Mac browser.
struct MobileWebDAVBrowserView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let source: WebDAVSource
    var initialPath: String = ""

    @State private var nav = RemotePathState()

    init(source: WebDAVSource, initialPath: String = "") {
        self.source = source
        self.initialPath = initialPath
        _nav = State(initialValue: RemotePathState(stack: RemotePath.stack(initialPath)))
    }
    @State private var entries: [RemoteEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playError: String?
    @State private var opening: String?
    @State private var openGeneration = UUID()
    /// A listing that finishes after the user has moved on must not replace the
    /// directory now on screen.
    @State private var loadToken = UUID()
    @State private var loadGeneration = 0
    @State private var didStartAcceptance = false
    @State private var playPhase: AcceptancePlayPhase = .idle
    @State private var probedMP4: MobilePlaybackItem?
    @State private var probedMKV: MobilePlaybackItem?
    @State private var didScheduleScan = false

    @AppStorage("openfuse.browserLayout") private var layout = "grid"
    @AppStorage("openfuse.webdavShowOtherFiles") private var showOtherFiles = false
    @State private var metadata: DirectoryMetadata?
    @State private var metadataLoading = false
    @State private var showRawFiles = false
    @State private var selectedEpisodePath: String?
    @State private var selectedVersionPath: String?
    @State private var showPasswordSheet = false
    @State private var passwordDraft = ""
    @State private var passwordRemember = true
    @State private var passwordSaving = false
    @State private var passwordError: String?
    @State private var showMatchSheet = false
    @State private var matchTitle = ""
    @State private var matchYear = ""
    @State private var matchSaving = false
    @State private var searchText = ""
    @State private var searchResults: [RemoteEntry] = []
    @State private var searchOutcome: BrowserSearchOutcome?
    @State private var searchError: String?
    @State private var isSearching = false
    @State private var searchRetry = 0

    private var currentPath: String { nav.path }
    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var searchTaskID: String {
        "\(currentPath)\u{0}\(trimmedSearchText)\u{0}\(searchRetry)"
    }
    private var searchScopeName: String {
        nav.isRoot ? source.name : RemotePath.displayName(nav.stack.last ?? "")
    }

    private var videos: [RemoteEntry] {
        entries.filter { !$0.isDirectory && $0.isPlayableVideo }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// `entries` always keeps the raw listing (acceptance and playback use it);
    /// only the UI filters out non-playable files unless `showOtherFiles` is on.
    private var visibleEntries: [RemoteEntry] {
        entries.filter { showOtherFiles || $0.isDirectory || $0.isPlayableVideo }
    }

    private var metadataTaskID: String {
        "\(source.id)|\(currentPath)|" + videos.map(\.path).joined(separator: "|")
    }

    var body: some View {
        VStack(spacing: 0) {
            pathBar
            searchBar
            if isLoading, trimmedSearchText.isEmpty {
                loadingBanner
            }
            if trimmedSearchText.isEmpty {
                browserContent
            } else {
                searchContent
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(nav.isRoot ? source.name : RemotePath.displayName(nav.stack.last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 4) {
                    Menu {
                        Picker("布局", selection: $layout) {
                            Label("网格", systemImage: "square.grid.2x2").tag("grid")
                            Label("列表", systemImage: "list.bullet").tag("list")
                        }
                        Divider()
                        Toggle("显示其他文件", isOn: $showOtherFiles)
                        Toggle("按文件显示", isOn: $showRawFiles)
                            .disabled(videos.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("显示选项")
                    Button {
                        Task {
                            await load(path: currentPath)
                            await loadMetadata(force: true, refresh: .force)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(isLoading)
                    .accessibilityLabel("刷新")
                }
            }
        }
        .onChange(of: nav.path) { _, _ in
            loadToken = UUID()
            entries = []
            metadata = nil
            errorMessage = nil
            playError = nil
            showRawFiles = false
            selectedEpisodePath = nil
            selectedVersionPath = nil
        }
        .task(id: currentPath) {
            await load(path: currentPath)
        }
        .task(id: searchTaskID) {
            await runSearch()
        }
        .task(id: metadataTaskID) {
            await loadMetadata(force: false, refresh: .whenStale)
        }
        .task {
            await runAcceptanceScriptIfRequested()
        }
        .onChange(of: model.browserPlayback?.url) { _, url in
            guard url == nil else { return }
            advanceAcceptancePlayback()
        }
        // Presented from the browser itself, which is inside the 媒体来源 sheet:
        // the root view is already presenting that sheet, so a cover attached
        // there was silently dropped. Closing the player comes back to this
        // directory because the navigation stack is untouched.
        .mobilePlayerCover(Binding(
            get: { model.browserPlayback },
            set: { model.browserPlayback = $0 }
        ))
        .sheet(isPresented: $showPasswordSheet) { passwordSheet }
        .sheet(isPresented: $showMatchSheet) { matchSheet }
        .overlay {
            if let opening {
                MobilePreparingPlaybackOverlay(
                    fileName: (opening as NSString).lastPathComponent,
                    onCancel: {
                        openGeneration = UUID()
                        self.opening = nil
                    }
                )
                .zIndex(50)
            }
        }
    }

    private var pathBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    pathButton(source.name, index: 0)
                    ForEach(Array(nav.stack.indices.dropFirst()), id: \.self) { index in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        pathButton(RemotePath.displayName(nav.stack[index]), index: index)
                    }
                }
                .padding(.horizontal, 12)
            }
            HStack(spacing: 16) {
                Button {
                    _ = nav.up()
                } label: {
                    Label("上一级", systemImage: "chevron.left")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileTheme.accent)
                .disabled(nav.isRoot)
                .opacity(nav.isRoot ? 0.4 : 1)
                .accessibilityLabel("上一级")
                Spacer()
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            if let playError {
                Text(playError)
                    .font(.footnote)
                    .foregroundStyle(MobileTheme.danger)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
        }
        .padding(.top, 4)
        .background(MobileTheme.panel)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(MobileTheme.secondary)
            TextField("搜索当前目录及子目录…", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel("搜索文件浏览")
                .accessibilityIdentifier("mobile-browser-search-field")
            if isSearching && !trimmedSearchText.isEmpty {
                ProgressView().controlSize(.small)
            }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(MobileTheme.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(MobileTheme.panel)
    }

    @ViewBuilder
    private var searchContent: some View {
        if let searchError, searchResults.isEmpty {
            ContentUnavailableView {
                Label("搜索失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(searchError)
            } actions: {
                Button("重试") { searchRetry += 1 }
                    .buttonStyle(.borderedProminent)
            }
        } else if isSearching && searchResults.isEmpty {
            ProgressView("正在搜索子目录…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if searchOutcome != nil && searchResults.isEmpty {
            ContentUnavailableView {
                Label("没有找到“\(trimmedSearchText)”", systemImage: "magnifyingglass")
            } description: {
                Text("已搜索「\(searchScopeName)」及其子目录，可换个关键词试试。")
            }
        } else {
            List {
                Section {
                    ForEach(searchResults) { entry in
                        Button {
                            activateSearchResult(entry)
                        } label: {
                            searchResultLabel(entry)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoading || opening != nil)
                    }
                } header: {
                    Text("「\(searchScopeName)」及子目录 · \(searchResults.count) 项\(isSearching ? "（继续搜索中…）" : "")")
                } footer: {
                    if let outcome = searchOutcome {
                        if outcome.failedDirectories > 0 {
                            Text("\(outcome.failedDirectories) 个文件夹无法读取，结果可能不完整。")
                        } else if outcome.isTruncated {
                            Text("结果较多，仅显示前 \(outcome.entries.count) 项；可缩小关键词或进入子目录再搜。")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("mobile-browser-search-results")
        }
    }

    private func searchResultLabel(_ entry: RemoteEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(entry))
                .font(.body.weight(.semibold))
                .foregroundStyle(MobileTheme.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.isDirectory ? entry.folderDisplayName : entry.baseName)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(searchLocationLabel(for: entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if opening == entry.path {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: entry.isDirectory ? "chevron.right" : "play.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(entry.isDirectory ? Color.secondary : MobileTheme.accent)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func searchLocationLabel(for entry: RemoteEntry) -> String {
        let parent = (entry.path as NSString).deletingLastPathComponent
        let location = parent.isEmpty ? source.name : "\(source.name) / \(parent.replacingOccurrences(of: "/", with: " / "))"
        return entry.isDirectory ? "文件夹 · \(location)" : "\(location) · \(typeLabel(entry))"
    }

    private func activateSearchResult(_ entry: RemoteEntry) {
        guard !isLoading, opening == nil else { return }
        if entry.isDirectory {
            searchText = ""
            openFolder(entry)
        } else if entry.isPlayableVideo {
            Task { await play(entry) }
        }
    }

    private func runSearch() async {
        guard !trimmedSearchText.isEmpty else {
            searchResults = []
            searchOutcome = nil
            searchError = nil
            isSearching = false
            return
        }
        isSearching = true
        searchResults = []
        searchOutcome = nil
        searchError = nil
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        guard let password = model.webdavPassword(for: source) else {
            searchError = WebDAVError.missingCredential(sourceName: source.name).localizedDescription
            isSearching = false
            return
        }
        let client = WebDAVClient(source: source, password: password)
        do {
            let outcome = try await BrowserSearch.search(
                rootPath: currentPath,
                query: trimmedSearchText
            ) { path in
                try await client.list(path: path)
            }
            guard !Task.isCancelled else { return }
            searchResults = outcome.entries
            searchOutcome = outcome
            isSearching = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            searchResults = []
            searchOutcome = nil
            searchError = error.localizedDescription
            isSearching = false
        }
    }

    private func pathButton(_ title: String, index: Int) -> some View {
        let current = index == nav.stack.count - 1
        return Button {
            if index == 0 {
                _ = nav.reset()
            } else {
                _ = nav.jump(to: index)
            }
        } label: {
            Text(title)
                .font(.caption.weight(current ? .semibold : .regular))
                .foregroundStyle(current ? MobileTheme.text : MobileTheme.accent)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current)
        .accessibilityHint(current ? "当前目录" : "跳转到此目录")
    }

    private var loadingBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在读取目录…")
                .font(.subheadline)
                .foregroundStyle(MobileTheme.text)
            Spacer()
            Button("取消") {
                loadToken = UUID()
                isLoading = false
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(MobileTheme.accent)
            .frame(minWidth: 64, minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(minHeight: 48)
        .background(MobileTheme.elevated)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var browserContent: some View {
        if isLoading && entries.isEmpty && errorMessage == nil {
            ProgressView("正在读取目录…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, entries.isEmpty {
            ContentUnavailableView {
                Label("无法读取目录", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") {
                    Task { await load(path: currentPath) }
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                Button("更新密码…") {
                    openPasswordSheet()
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
        } else if visibleEntries.isEmpty {
            ContentUnavailableView {
                Label(showOtherFiles ? "这个目录是空的" : "没有显示的文件", systemImage: "folder")
            } description: {
                Text(showOtherFiles ? "没有文件，也没有文件夹。" : "已隐藏其他文件，可在右上角「显示选项」中开启「显示其他文件」。")
            }
        } else {
            fileBrowser
        }
    }

    @ViewBuilder
    private var fileBrowser: some View {
        if !videos.isEmpty, let metadata, !showRawFiles {
            if (metadata.movieWorks?.count ?? 0) > 1
                || MovieFolderGrouping.distinctMovieCount(metadata, videos: videos) > 1 {
                multiMovieView(metadata)
            } else if metadata.work.kind == .series {
                seriesDetailView(metadata)
            } else {
                movieDetailView(metadata)
            }
        } else {
            rawFilesView
        }
    }

    private var rawFilesView: some View {
        VStack(spacing: 0) {
            if !videos.isEmpty {
                metadataStatusBar
            }
            if visibleEntries.isEmpty {
                ContentUnavailableView("没有可显示的文件", systemImage: "folder", description: Text("可在右上角开启「显示其他文件」。"))
            } else if layout == "grid" {
                gridView
            } else {
                listView
            }
        }
    }

    @ViewBuilder
    private var metadataStatusBar: some View {
        VStack(spacing: 0) {
            if metadataLoading && metadata == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在匹配影视资料…")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            } else if metadata?.matchState == "networkFailure" || metadata == nil {
                HStack(spacing: 8) {
                    Label(metadata?.matchNote ?? "未获取到影视资料，可直接播放文件", systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                    Spacer()
                    Button("重试") {
                        Task { await loadMetadata(force: true, refresh: .force) }
                    }
                    .font(.footnote.weight(.medium))
                    .frame(minWidth: 60, minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(metadataLoading)
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
            }
            if metadata != nil, showRawFiles {
                HStack {
                    Text("按文件显示")
                        .font(.caption)
                        .foregroundStyle(MobileTheme.secondary)
                    Spacer()
                    Button("返回影视视图") { showRawFiles = false }
                        .font(.caption.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(visibleEntries) { entry in
                    gridCell(entry)
                }
            }
            .padding(16)
        }
        .refreshable { await load(path: currentPath) }
    }

    private var listView: some View {
        List(visibleEntries) { entry in
            row(entry)
        }
        .listStyle(.insetGrouped)
        .refreshable { await load(path: currentPath) }
    }

    @ViewBuilder
    private func gridCell(_ entry: RemoteEntry) -> some View {
        if entry.isDirectory {
            Button {
                openFolder(entry)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(MobileTheme.panel)
                            .aspectRatio(1.4, contentMode: .fit)
                        Image(systemName: "folder.fill")
                            .font(.largeTitle)
                            .foregroundStyle(MobileTheme.accent)
                    }
                    Text(entry.folderDisplayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MobileTheme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 40, alignment: .topLeading)
                }
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityHint("打开文件夹")
        } else if entry.isPlayableVideo {
            Button {
                Task { await play(entry) }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(MobileTheme.panel)
                            .aspectRatio(1.4, contentMode: .fit)
                        Image(systemName: "film.fill")
                            .font(.largeTitle)
                            .foregroundStyle(MobileTheme.accent)
                        if opening == entry.path {
                            ProgressView()
                                .padding(6)
                                .background(.ultraThinMaterial, in: Circle())
                        } else {
                            Image(systemName: "play.circle.fill")
                                .font(.title)
                                .foregroundStyle(.white)
                                .shadow(radius: 3)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(entry.baseName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MobileTheme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 40, alignment: .topLeading)
                    Text(typeLabel(entry))
                        .font(.caption2)
                        .foregroundStyle(MobileTheme.secondary)
                }
            }
            .buttonStyle(.plain)
            .disabled(opening != nil)
            .accessibilityHint("播放")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MobileTheme.panel)
                        .aspectRatio(1.4, contentMode: .fit)
                    Image(systemName: iconName(entry))
                        .font(.largeTitle)
                        .foregroundStyle(MobileTheme.secondary)
                }
                Text(entry.name)
                    .font(.subheadline)
                    .foregroundStyle(MobileTheme.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 40, alignment: .topLeading)
                Text(typeLabel(entry))
                    .font(.caption2)
                    .foregroundStyle(MobileTheme.secondary)
            }
            .accessibilityHint("不可播放")
        }
    }

    @ViewBuilder
    private func row(_ entry: RemoteEntry) -> some View {
        if entry.isDirectory {
            Button {
                openFolder(entry)
            } label: {
                rowLabel(entry)
            }
            .disabled(isLoading)
            .accessibilityHint("打开文件夹")
        } else if entry.isPlayableVideo {
            Button {
                Task { await play(entry) }
            } label: {
                rowLabel(entry)
            }
            .disabled(opening != nil)
            .accessibilityHint("播放")
        } else {
            rowLabel(entry)
                .accessibilityHint("不可播放")
        }
    }

    private func rowLabel(_ entry: RemoteEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName(entry))
                .font(.body.weight(.semibold))
                .foregroundStyle(entry.isDirectory || entry.isPlayableVideo ? MobileTheme.accent : MobileTheme.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.isDirectory ? entry.folderDisplayName : entry.baseName)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Text(typeLabel(entry))
                    if !entry.isDirectory, entry.size > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                    }
                    if let modified = entry.modifiedAt {
                        Text(modified.formatted(date: .abbreviated, time: .omitted))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if opening == entry.path {
                ProgressView()
                    .controlSize(.small)
            } else if entry.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            } else if entry.isPlayableVideo {
                Image(systemName: "play.circle")
                    .font(.body)
                    .foregroundStyle(MobileTheme.accent)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func failureNotice(_ metadata: DirectoryMetadata?) -> some View {
        Group {
            if metadata?.matchState == "networkFailure" {
                HStack(spacing: 10) {
                    Label(metadata?.matchNote ?? "网络不可用，显示本地资料", systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                    Spacer()
                    Button("重试") {
                        Task { await loadMetadata(force: true, refresh: .force) }
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 60, minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(metadataLoading)
                }
                .padding(.horizontal, 12)
                .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func posterURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if let url = URL(string: raw), url.scheme != nil { return url }
        return URL(string: raw, relativeTo: source.normalizedBaseURL)?.absoluteURL
    }

    private func imageHeaders(for url: URL?) -> [String: String] {
        guard let url, !url.isFileURL, url.host != nil, url.host == source.baseURL.host,
              let password = model.webdavPassword(for: source) else { return [:] }
        let credential = Data("\(source.username):\(password)".utf8).base64EncodedString()
        return ["Authorization": "Basic \(credential)"]
    }

    private func overviewNote(_ language: String?) -> String? {
        guard let language, !language.isEmpty,
              language != MetadataLanguage.current().identifier else { return nil }
        return "简介语言：\(MetadataLanguage.displayName(for: language))"
    }

    private func workMetaLine(_ work: DirectoryWorkMetadata) -> String {
        var parts: [String] = []
        if let year = work.year { parts.append(String(year)) }
        if let runtime = work.runtimeMinutes, runtime > 0 { parts.append("\(runtime) 分钟") }
        return parts.joined(separator: " · ")
    }

    private func ratingChips(_ ratings: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ratings, id: \.self) { rating in
                    Text(rating)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MobileTheme.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MobileTheme.elevated, in: Capsule())
                }
            }
        }
    }

    private func posterImage(raw: String?, width: CGFloat, height: CGFloat) -> some View {
        let url = posterURL(raw)
        return MobileRemoteImage(url: url, headers: imageHeaders(for: url), contentMode: .fill)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Series detail

    private struct EpisodeCardItem: Identifiable {
        let entry: RemoteEntry
        let episode: DirectoryEpisodeMetadata?
        let fallbackLabel: String
        var id: String { entry.path }
        var label: String { episode?.label ?? fallbackLabel }
        var title: String { episode?.title ?? entry.baseName }
    }

    private func episodeItems(_ metadata: DirectoryMetadata) -> [EpisodeCardItem] {
        var usedKeys = Set<String>()
        var items = videos.enumerated().map { index, entry -> EpisodeCardItem in
            var found: DirectoryEpisodeMetadata?
            if let pair = seasonEpisode(in: entry.name) {
                found = metadata.episodes.first { $0.season == pair.season && $0.number == pair.number }
            }
            if found == nil, metadata.episodes.indices.contains(index) {
                let candidate = metadata.episodes[index]
                if !usedKeys.contains(candidate.key) { found = candidate }
            }
            if let found { usedKeys.insert(found.key) }
            let fallbackLabel = seasonEpisode(in: entry.name).map { String(format: "S%02dE%02d", $0.season, $0.number) }
                ?? String(format: "E%02d", index + 1)
            return EpisodeCardItem(entry: entry, episode: found, fallbackLabel: fallbackLabel)
        }
        items.sort { lhs, rhs in
            let a = lhs.episode.map { ($0.season, $0.number) }
            let b = rhs.episode.map { ($0.season, $0.number) }
            switch (a, b) {
            case let ((sa, ea)?, (sb, eb)?):
                return (sa, ea) == (sb, eb) ? lhs.entry.name < rhs.entry.name : (sa, ea) < (sb, eb)
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
            }
        }
        return items
    }

    private func seasonEpisode(in name: String) -> (season: Int, number: Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"S(\d+)E(\d+)"#, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, range: range),
              let sRange = Range(match.range(at: 1), in: name),
              let eRange = Range(match.range(at: 2), in: name),
              let season = Int(name[sRange]), let number = Int(name[eRange]) else { return nil }
        return (season, number)
    }

    private func seriesDetailView(_ metadata: DirectoryMetadata) -> some View {
        let items = episodeItems(metadata)
        let selected = items.first { $0.id == selectedEpisodePath } ?? items.first
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                failureNotice(metadata)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        posterImage(raw: metadata.work.posterURL, width: 108, height: 162)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(metadata.work.title)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(MobileTheme.text)
                            let meta = workMetaLine(metadata.work)
                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundStyle(MobileTheme.secondary)
                            }
                            if let genres = metadata.work.genres, !genres.isEmpty {
                                Text(genres.joined(separator: " / "))
                                    .font(.caption).foregroundStyle(MobileTheme.secondary).lineLimit(2)
                            }
                            ratingChips(metadata.work.allRatings)
                            HStack(spacing: 10) {
                                Button {
                                    if let target = selected?.entry ?? items.first?.entry {
                                        Task { await playEpisode(target, item: selected, seriesTitle: metadata.work.title) }
                                    }
                                } label: {
                                    Label(opening != nil ? "准备中…" : "播放", systemImage: "play.fill")
                                }
                                .buttonStyle(MobileActionButtonStyle(prominent: true))
                                .disabled(opening != nil)
                                .accessibilityIdentifier("webdav-hero-play")
                                Button("查看文件") { showRawFiles = true }
                                    .buttonStyle(MobileActionButtonStyle(prominent: false))
                                    .accessibilityIdentifier("webdav-hero-files")
                            }
                        }
                    }
                    if let overview = metadata.work.overview, !overview.isEmpty {
                        MobileExpandableOverview(text: overview, lineLimit: 4, note: overviewNote(metadata.work.overviewLanguage))
                    }
                    HStack {
                        Text(metadata.matchNote ?? metadata.sourceLabel)
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                        Spacer()
                        Button("重新匹配影视资料…") { openMatchSheet(metadata) }
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(14)
                .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("选集").font(.headline)
                        Text("\(items.count) 集").font(.caption).foregroundStyle(MobileTheme.secondary)
                        Spacer()
                    }
                    LazyVStack(spacing: 12) {
                        ForEach(items) { item in
                            episodeCard(item, isSelected: item.id == selected?.id, seriesTitle: metadata.work.title, posterFallback: metadata.work.posterURL, overviewLanguage: item.episode?.overviewLanguage ?? metadata.work.overviewLanguage)
                        }
                    }
                }
            }
            .padding(16)
        }
        .refreshable {
            await load(path: currentPath)
            await loadMetadata(force: true, refresh: .force)
        }
    }

    private func episodeCard(_ item: EpisodeCardItem, isSelected: Bool, seriesTitle: String, posterFallback: String?, overviewLanguage: String?) -> some View {
        let stillURL = posterURL(item.episode?.stillURL) ?? posterURL(posterFallback)
        let overviewText = item.episode?.overview.flatMap { $0.isEmpty ? nil : $0 } ?? "暂无本集简介"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                MobileRemoteImage(url: stillURL, headers: imageHeaders(for: stillURL), contentMode: .fill)
                    .frame(width: 116, height: 65)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MobileTheme.accent)
                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MobileTheme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await playEpisode(item.entry, item: item, seriesTitle: seriesTitle) }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(MobileTheme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(item.label)")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                selectedEpisodePath = item.id
            }
            if isSelected {
                Divider()
                MobileExpandableOverview(
                    text: overviewText,
                    lineLimit: 3,
                    note: overviewNote(overviewLanguage)
                )
                HStack {
                    Button {
                        Task { await playEpisode(item.entry, item: item, seriesTitle: seriesTitle) }
                    } label: {
                        Label(opening != nil ? "准备中…" : "播放本集", systemImage: "play.fill")
                    }
                    .buttonStyle(MobileActionButtonStyle(prominent: true))
                    .disabled(opening != nil)
                    if opening == item.entry.path { ProgressView().controlSize(.small) }
                    Spacer()
                }
            }
        }
        .padding(12)
        .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? MobileTheme.accent : Color.clear, lineWidth: 2)
        }
        .accessibilityElement(children: .contain)
    }

    private func playEpisode(_ entry: RemoteEntry, item: EpisodeCardItem?, seriesTitle: String) async {
        let subtitle = item.map { [$0.label, $0.title].joined(separator: " · ") }
        await play(entry, titleOverride: seriesTitle, subtitleOverride: subtitle)
    }

    // MARK: Movie detail

    private var selectedVersionEntry: RemoteEntry? {
        videos.first { $0.path == selectedVersionPath } ?? videos.first
    }

    private func movieDetailView(_ metadata: DirectoryMetadata) -> some View {
        let work = metadata.work
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                failureNotice(metadata)
                // Poster + title/play header stays fixed at the top; expandable
                // text lives below the HStack so the poster never shifts.
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        posterImage(raw: work.posterURL, width: 112, height: 168)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(work.title)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(MobileTheme.text)
                            let meta = workMetaLine(work)
                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundStyle(MobileTheme.secondary)
                            }
                            if let genres = work.genres, !genres.isEmpty {
                                Text(genres.joined(separator: " / "))
                                    .font(.caption).foregroundStyle(MobileTheme.secondary).lineLimit(2)
                            }
                            ratingChips(work.allRatings)
                            HStack(spacing: 10) {
                                Button {
                                    if let target = selectedVersionEntry {
                                        Task { await play(target, titleOverride: work.title) }
                                    }
                                } label: {
                                    Label(opening != nil ? "准备中…" : "播放", systemImage: "play.fill")
                                }
                                .buttonStyle(MobileActionButtonStyle(prominent: true))
                                .disabled(opening != nil || selectedVersionEntry == nil)
                                .accessibilityIdentifier("webdav-hero-play")
                                Button("查看文件") { showRawFiles = true }
                                    .buttonStyle(MobileActionButtonStyle(prominent: false))
                                    .accessibilityIdentifier("webdav-hero-files")
                            }
                        }
                    }
                    if let overview = work.overview, !overview.isEmpty {
                        MobileExpandableOverview(text: overview, lineLimit: 4, note: overviewNote(work.overviewLanguage))
                    }
                    HStack {
                        Text(metadata.matchNote ?? metadata.sourceLabel)
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                        Spacer()
                        Button("重新匹配影视资料…") { openMatchSheet(metadata) }
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(14)
                .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if let people = work.people, !people.isEmpty {
                    peopleSection(people)
                }

                if videos.count > 1 {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("版本（选择播放源）").font(.headline)
                        ForEach(videos) { entry in
                            versionCard(entry)
                        }
                    }
                }
            }
            .padding(16)
        }
        .refreshable {
            await load(path: currentPath)
            await loadMetadata(force: true, refresh: .force)
        }
    }

    private func versionCard(_ entry: RemoteEntry) -> some View {
        let isSelected = (selectedVersionEntry?.path == entry.path)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(MovieFolderGrouping.versionTitle(for: entry))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileTheme.text)
                Text(entry.baseName)
                    .font(.caption)
                    .foregroundStyle(MobileTheme.secondary)
                    .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(MobileTheme.secondary)
            }
            Spacer()
            if isSelected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(MobileTheme.accent)
            }
            Button {
                Task { await play(entry, titleOverride: metadata?.work.title) }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放此版本")
        }
        .padding(12)
        .frame(minHeight: 64)
        .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? MobileTheme.accent : Color.clear, lineWidth: 2)
        }
        .contentShape(Rectangle())
        .onTapGesture { selectedVersionPath = entry.path }
        .accessibilityElement(children: .contain)
    }

    private func peopleSection(_ people: [DirectoryPerson]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演职员").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(people) { person in
                        VStack(spacing: 4) {
                            let url = posterURL(person.profileURL)
                            MobileRemoteImage(url: url, headers: imageHeaders(for: url), contentMode: .fill)
                                .frame(width: 60, height: 60)
                                .clipShape(Circle())
                            Text(person.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text(person.role)
                                .font(.caption2)
                                .foregroundStyle(MobileTheme.secondary)
                                .lineLimit(1)
                        }
                        .frame(width: 88)
                    }
                }
            }
        }
    }

    // MARK: Multi-movie folder

    private func multiMovieView(_ metadata: DirectoryMetadata) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                failureNotice(metadata)
                HStack(spacing: 10) {
                    Text("\(videos.count) 部影片").font(.headline)
                    Spacer(minLength: 8)
                    Button("查看文件") { showRawFiles = true }
                        .buttonStyle(MobileActionButtonStyle(prominent: false, height: 34))
                        .accessibilityIdentifier("multi-view-files")
                    Button("重新匹配") { openMatchSheet(metadata) }
                        .buttonStyle(MobileActionButtonStyle(prominent: false, height: 34))
                        .accessibilityLabel("重新匹配影视资料")
                }
                ForEach(videos) { entry in
                    let work = metadata.work(for: entry.path)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            posterImage(raw: work.posterURL, width: 84, height: 126)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(work.title)
                                    .font(.headline)
                                    .foregroundStyle(MobileTheme.text)
                                let meta = workMetaLine(work)
                                if !meta.isEmpty {
                                    Text(meta).font(.caption).foregroundStyle(MobileTheme.secondary)
                                }
                                ratingChips(work.allRatings)
                                Button {
                                    Task { await play(entry, titleOverride: work.title) }
                                } label: {
                                    Label(opening != nil ? "准备中…" : "播放", systemImage: "play.fill")
                                }
                                .buttonStyle(MobileActionButtonStyle(prominent: true, height: 38))
                                .disabled(opening != nil)
                                .accessibilityIdentifier("multi-movie-play")
                            }
                        }
                        if let overview = work.overview, !overview.isEmpty {
                            MobileExpandableOverview(text: overview, lineLimit: 3, note: overviewNote(work.overviewLanguage))
                        }
                    }
                    .padding(12)
                    .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(16)
        }
        .refreshable {
            await load(path: currentPath)
            await loadMetadata(force: true, refresh: .force)
        }
    }

    // MARK: Sheets

    private var passwordSheet: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("新密码", text: $passwordDraft)
                        .textContentType(.password)
                    Toggle("记住密码", isOn: $passwordRemember)
                } footer: {
                    Text("将验证并更新「\(source.name)」的 WebDAV 密码。")
                }
                if let passwordError {
                    Text(passwordError)
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.danger)
                }
            }
            .navigationTitle("更新密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPasswordSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(passwordSaving ? "验证中…" : "保存") {
                        Task { await savePassword() }
                    }
                    .disabled(passwordDraft.isEmpty || passwordSaving)
                }
            }
        }
    }

    private func openPasswordSheet() {
        passwordDraft = ""
        passwordError = nil
        showPasswordSheet = true
    }

    private func savePassword() async {
        guard !passwordDraft.isEmpty else { return }
        passwordSaving = true
        defer { passwordSaving = false }
        let ok = await model.updateWebDAVPassword(source, password: passwordDraft, remember: passwordRemember)
        if ok {
            showPasswordSheet = false
            await load(path: currentPath)
        } else {
            passwordError = model.status ?? "密码更新失败，请重试"
        }
    }

    private var matchSheet: some View {
        NavigationStack {
            Form {
                TextField("片名", text: $matchTitle)
                TextField("年份（可选）", text: $matchYear)
                    .keyboardType(.numberPad)
            }
            .navigationTitle("重新匹配影视资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showMatchSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(matchSaving ? "匹配中…" : "确定") {
                        Task { await saveMatch() }
                    }
                    .disabled(matchTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || matchSaving)
                }
            }
        }
    }

    private func openMatchSheet(_ metadata: DirectoryMetadata) {
        matchTitle = metadata.work.title
        matchYear = metadata.work.year.map(String.init) ?? ""
        showMatchSheet = true
    }

    private func saveMatch() async {
        matchSaving = true
        defer { matchSaving = false }
        await model.setDirectoryMatch(source: source, path: currentPath, title: matchTitle, year: Int(matchYear))
        showMatchSheet = false
        await loadMetadata(force: true, refresh: .force)
    }

    /// Clicks during a listing are ignored, and `RemotePathState` refuses to
    /// stack the same path twice.
    private func openFolder(_ entry: RemoteEntry) {
        guard nav.enter(entry.path, busy: isLoading || opening != nil) else { return }
    }

    private func play(_ entry: RemoteEntry, titleOverride: String? = nil, subtitleOverride: String? = nil) async {
        guard opening == nil else { return }
        let token = UUID()
        openGeneration = token
        opening = entry.path
        defer { if openGeneration == token { opening = nil } }
        let parent = (entry.path as NSString).deletingLastPathComponent
        let siblings = parent == currentPath
            ? entries
            : ((try? await model.loadWebDAVDirectory(source: source, path: parent)) ?? [entry])
        let item = await model.remotePlaybackItem(source: source, entry: entry, siblings: siblings, titleOverride: titleOverride, subtitleOverride: subtitleOverride)
        guard openGeneration == token, !Task.isCancelled else { return }
        if let item {
            playError = nil
            model.browserPlayback = item
        } else {
            playError = model.status ?? "无法播放 \(entry.baseName)"
        }
    }

    private func load(path: String) async {
        let token = UUID()
        loadToken = token
        loadGeneration += 1
        isLoading = true
        errorMessage = nil
        do {
            let listing = try await model.loadWebDAVDirectory(source: source, path: path)
            guard loadToken == token, !Task.isCancelled else { return }
            entries = listing
        } catch is CancellationError {
            if loadToken == token { isLoading = false }
            return
        } catch {
            guard loadToken == token, !Task.isCancelled else { return }
            entries = []
            errorMessage = error.localizedDescription
            if let davError = error as? WebDAVError, davError.missingCredentialSourceName != nil {
                openPasswordSheet()
            }
        }
        guard loadToken == token else { return }
        isLoading = false
    }

    private func loadMetadata(force: Bool, refresh: MetadataRefresh) async {
        let requestPath = currentPath
        guard !videos.isEmpty, model.webdavPassword(for: source) != nil else {
            metadata = nil
            metadataLoading = false
            return
        }
        metadataLoading = true
        let result = await model.directoryMetadata(source: source, path: requestPath, entries: entries, force: force, refresh: refresh)
        guard !Task.isCancelled, requestPath == currentPath else { return }
        metadata = result
        metadataLoading = false
    }

    private func iconName(_ entry: RemoteEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        if entry.isPlayableVideo { return "film.fill" }
        switch entry.fileExtension {
        case "ass", "ssa", "srt", "vtt", "sup", "pgs": return "captions.bubble.fill"
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "bmp": return "photo"
        case "pdf": return "doc.richtext"
        case "nfo", "txt", "xml": return "doc.text"
        case "zip", "rar", "7z", "tar", "gz", "bz2": return "doc.zipper"
        default: return "doc"
        }
    }

    private func typeLabel(_ entry: RemoteEntry) -> String {
        if entry.isDirectory { return "文件夹" }
        let ext = entry.fileExtension
        if entry.isPlayableVideo { return ext.isEmpty ? "视频" : "视频 · \(ext.uppercased())" }
        switch ext {
        case "ass", "ssa", "srt", "vtt", "sup", "pgs": return "字幕 · \(ext.uppercased())"
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "bmp": return "图片 · \(ext.uppercased())"
        case "pdf": return "PDF"
        case "nfo": return "NFO"
        case "zip", "rar", "7z", "tar", "gz", "bz2": return "压缩包 · \(ext.uppercased())"
        case "": return "未知"
        default: return ext.uppercased()
        }
    }
}

private enum AcceptancePlayPhase {
    case idle, mp4, mkv, done
}

extension MobileWebDAVBrowserView {
    /// Drives the real browser when a simulator acceptance launch asks for it.
    /// Normal use never enters this path.
    private func runAcceptanceScriptIfRequested() async {
        let env = ProcessInfo.processInfo.environment
        guard !didStartAcceptance, env["OPENFUSE_BROWSE_ACCEPTANCE"] == "1" else { return }
        didStartAcceptance = true
        let commands = (env["OPENFUSE_BROWSE_SCRIPT"] ?? "")
            .split(separator: "|")
            .map { String($0) }
            .filter { !$0.isEmpty }
        var steps: [[String: Any]] = []
        await waitForLoad(after: 0)
        steps.append(snapshot(command: "open"))
        var probes: [[String: Any]] = []
        for command in commands {
            let generation = loadGeneration
            let pathBefore = nav.path
            if command == "probe" {
                probes = await probeVideos()
            } else if command == "up" {
                _ = nav.up()
            } else if command == "root" {
                _ = nav.reset()
            } else if command.hasPrefix("jump:"), let index = Int(command.dropFirst("jump:".count)) {
                _ = nav.jump(to: index)
            } else if command.hasPrefix("enter:") {
                let path = String(command.dropFirst("enter:".count))
                _ = nav.enter(path, busy: false)
            } else if command.hasPrefix("search:") {
                searchOutcome = nil
                searchResults = []
                searchError = nil
                searchText = String(command.dropFirst("search:".count))
                await waitForSearch()
            } else if command.hasPrefix("search-open:") {
                let path = String(command.dropFirst("search-open:".count))
                if let target = searchResults.first(where: { $0.path == path }) {
                    let generation = loadGeneration
                    activateSearchResult(target)
                    if target.isDirectory { await waitForLoad(after: generation) }
                }
            }
            if nav.path != pathBefore {
                await waitForLoad(after: generation)
            }
            steps.append(snapshot(command: command))
        }
        let indexed = model.works.filter { $0.sourceKind == "webdav" && $0.sourceID == source.id }.count
        let report: [String: Any] = [
            "sourceID": source.id,
            "indexedBeforeScan": indexed,
            "preflight": model.acceptanceContext,
            "steps": steps,
            "probes": probes,
        ]
        writeJSON(report, name: "browse-report.json")
        print("BROWSE_READY \(currentPath)")
        if env["OPENFUSE_BROWSE_SKIP_PLAY"] == "1" {
            await waitForScan()
            return
        }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        if let mp4 = probedMP4 {
            playPhase = .mp4
            model.browserPlayback = mp4
        } else if let mkv = probedMKV {
            playPhase = .mkv
            model.browserPlayback = mkv
        } else {
            await waitForScan()
        }
    }

    private func advanceAcceptancePlayback() {
        guard playPhase == .mp4 || playPhase == .mkv else { return }
        guard model.browserPlayback == nil else { return }
        if playPhase == .mp4, let mkv = probedMKV {
            playPhase = .mkv
            Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                model.browserPlayback = mkv
            }
        } else {
            playPhase = .done
            guard !didScheduleScan else { return }
            didScheduleScan = true
            Task { await waitForScan() }
        }
    }

    private func waitForScan() async {
        let marker = documentsDirectory().appendingPathComponent("scan-now")
        var found = false
        for _ in 0..<120 {
            if FileManager.default.fileExists(atPath: marker.path) {
                found = true
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard found else {
            writeJSON(["ok": false, "error": "timed out waiting for scan-now"], name: "browse-scan.json")
            print("BROWSE_SCAN_TIMEOUT")
            return
        }
        var scan: [String: Any] = ["ok": false]
        do {
            try await model.scanWebDAV(source)
            let works = model.works.filter { $0.sourceID == source.id }
            scan = [
                "ok": true,
                "count": works.count,
                "titles": works.map(\.title),
                "status": model.status ?? "",
            ]
        } catch {
            scan = ["ok": false, "error": error.localizedDescription, "status": model.status ?? ""]
        }
        writeJSON(scan, name: "browse-scan.json")
        print("BROWSE_SCANNED \(scan["count"] ?? 0)")
    }

    private func probeVideos() async -> [[String: Any]] {
        var result: [[String: Any]] = []
        for entry in entries where entry.isPlayableVideo {
            guard let item = await model.remotePlaybackItem(source: source, entry: entry, siblings: entries) else {
                result.append(["path": entry.path, "error": model.status ?? "无法播放"])
                continue
            }
            var resume = -1.0
            if item.requiresMPV {
                probedMKV = item
            } else {
                model.recordProgress(item: item, duration: 100, position: 40)
                if let again = await model.remotePlaybackItem(source: source, entry: entry, siblings: entries) {
                    resume = again.resumePosition ?? -1
                    probedMP4 = again
                } else {
                    probedMP4 = item
                }
            }
            result.append([
                "path": entry.path,
                "title": item.title,
                "requiresMPV": item.requiresMPV,
                "remotePath": item.remotePath ?? "",
                "resumeKey": item.fingerprint.resumeKey,
                "sourceID": item.sourceID,
                "hasAuth": item.httpHeaders["Authorization"]?.hasPrefix("Basic ") == true,
                "sidecarCount": item.sidecarSubtitles.count,
                "sidecars": item.sidecarSubtitles.map {
                    ["language": $0.language ?? "", "name": $0.displayName, "local": $0.url?.isFileURL == true]
                },
                "resumePosition": resume,
            ])
        }
        return result
    }

    private func snapshot(command: String) -> [String: Any] {
        [
            "command": command,
            "path": nav.path,
            "stack": nav.stack,
            "error": errorMessage ?? "",
            "searchResults": searchResults.map(\.path),
            "searchError": searchError ?? "",
            "entries": entries.map { entry in
                [
                    "name": entry.isDirectory ? entry.folderDisplayName : entry.baseName,
                    "path": entry.path,
                    "directory": entry.isDirectory,
                    "ext": entry.fileExtension,
                    "video": entry.isPlayableVideo,
                ] as [String: Any]
            },
        ]
    }

    private func waitForSearch() async {
        for _ in 0..<200 {
            if searchOutcome != nil || searchError != nil || trimmedSearchText.isEmpty { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func waitForLoad(after generation: Int) async {
        for _ in 0..<200 {
            if loadGeneration > generation && !isLoading { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func documentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func writeJSON(_ object: [String: Any], name: String) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            print("BROWSE_REPORT_FAILED \(name)")
            return
        }
        try? data.write(to: documentsDirectory().appendingPathComponent(name), options: .atomic)
    }
}

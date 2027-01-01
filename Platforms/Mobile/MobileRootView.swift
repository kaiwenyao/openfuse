import AVKit
import OpenFuseData
import SwiftUI
import UniformTypeIdentifiers

private enum MobileTab: String, CaseIterable, Hashable {
    case home, library, files, settings
    var title: String {
        switch self {
        case .home: return "首页"
        case .library: return "媒体库"
        case .files: return "文件"
        case .settings: return "设置"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .library: return "rectangle.stack"
        case .files: return "folder"
        case .settings: return "gearshape"
        }
    }
}

private enum MobileSidebarItem: Hashable {
    case page(MobileTab)
    case webdav(String)
    case jellyfin(String)
}

struct MobileRootView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: MobileTab = .home
    @State private var sidebarItem: MobileSidebarItem? = .page(.home)
    @State private var showImporter = false
    @State private var showSources = false
    @State private var autoplayItem: MobilePlaybackItem?
    @State private var demoDetailGroup: LibraryGroup?
    @State private var verifyBrowserSource: WebDAVSource?
    @State private var verifyBrowserPathOverride: String = ""

    private var videoTypes: [UTType] {
        [.movie, .video, UTType(filenameExtension: "mkv"), UTType(filenameExtension: "ts")].compactMap { $0 }
    }

    var body: some View {
        Group {
            // Never swap iPhone's shell on rotation/fullscreen cover: on iPhone Max
            // landscape horizontalSizeClass becomes regular, which used to throw away
            // the entire TabView/NavigationStack and dump users back at the root page.
            if UIDevice.current.userInterfaceIdiom == .pad, horizontalSizeClass == .regular {
                splitView
            } else {
                compactView
            }
        }
        .tint(MobileTheme.accent)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: videoTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                model.importVideos(from: urls)
            }
        }
        .sheet(isPresented: $showSources) {
            NavigationStack {
                MobileSourcesView()
                    .environmentObject(model)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showSources = false }
                        }
                    }
            }
        }
        .onOpenURL { url in
            model.importVideo(from: url)
            selectedTab = .files
        }
        .task { await startup() }
        .mobilePlayerCover($autoplayItem)
        .fullScreenCover(item: $verifyBrowserSource) { source in
            NavigationStack {
                MobileWebDAVBrowserView(source: source, initialPath: verifyBrowserPathOverride)
                    .environmentObject(model)
            }
        }
        .fullScreenCover(item: $demoDetailGroup) { group in
            NavigationStack {
                MobileGroupDetailView(group: group)
                    .environmentObject(model)
            }
        }
    }

    private func startup() async {
        MPVProbe.runIfRequested()
        let env = ProcessInfo.processInfo.environment
        if env["OPENFUSE_DEVICE_VERIFY"] == "1",
           let urlText = env["OPENFUSE_TEST_WEBDAV_URL"],
           let user = env["OPENFUSE_TEST_WEBDAV_USER"],
           let pw = env["OPENFUSE_TEST_WEBDAV_PASSWORD"],
           let source = await model.addWebDAV(name: "OpenList", urlText: urlText, username: user, password: pw) {
            selectedTab = .files
            let step = env["OPENFUSE_DEVICE_VERIFY_STEP"] ?? "browser"
            let fullFilePath = env["OPENFUSE_DEVICE_VERIFY_FILE"] ?? ""
            let parent = env["OPENFUSE_DEVICE_VERIFY_PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? (fullFilePath as NSString).deletingLastPathComponent
            verifyBrowserPathOverride = step == "player" ? parent : (env["OPENFUSE_DEVICE_VERIFY_PATH"] ?? "")
            verifyBrowserSource = source
            guard step == "player" else { return }
            let targetName = (fullFilePath as NSString).lastPathComponent
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let listing = (try? await model.loadWebDAVDirectory(source: source, path: parent)) ?? []
                let entry = listing.first { $0.path == fullFilePath } ?? listing.first { ($0.path as NSString).lastPathComponent == targetName } ?? listing.first(where: \.isPlayableVideo)
                guard let entry else {
                    writeVerifyReceipt(["foundEntry": false, "dir": parent, "count": listing.count])
                    return
                }
                guard let item = await model.remotePlaybackItem(source: source, entry: entry, siblings: listing) else {
                    writeVerifyReceipt(["foundEntry": true, "itemBuilt": false])
                    return
                }
                writeVerifyReceipt(["foundEntry": true, "itemBuilt": true, "file": entry.baseName, "sidecars": item.sidecarSubtitles.map(\.displayName)])
                model.browserPlayback = item
                if env["OPENFUSE_DEVICE_VERIFY_AUTO_FULLSCREEN"] == "1" {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    MobilePlayerOrientation.shared.setLandscapeFullscreen(true)
                }
            }
            return
        }
        if let rawURL = env["OPENFUSE_UI_TEST_WEBDAV_URL"], let user = env["OPENFUSE_UI_TEST_WEBDAV_USER"], let pw = env["OPENFUSE_UI_TEST_WEBDAV_PASSWORD"] {
            _ = await model.addWebDAV(name: env["OPENFUSE_UI_TEST_WEBDAV_NAME"] ?? "UI测试 WebDAV", urlText: rawURL, username: user, password: pw)
            selectedTab = .files
            return
        }
        await model.importWebDAVCredentialIfRequested()
        if env["OPENFUSE_SCREENSHOT_DEMO"] == "1" {
            model.seedScreenshotDemoIfNeeded()
            switch env["OPENFUSE_SCREENSHOT_SCREEN"] {
            case "library": selectedTab = .library
            case "detail": demoDetailGroup = model.groups.first { $0.primary.title.contains("深渊回响") } ?? model.groups.first
            case "player":
                let work = model.groups.first { $0.primary.title.contains("星尘漫游") }?.primary ?? model.groups.first?.primary
                if let work, var item = await model.playbackItemAsync(for: work) {
                    item.resumePosition = nil
                    autoplayItem = item
                }
            default: break
            }
            return
        }
        if let raw = env["OPENFUSE_TEST_MPV_URL"], let url = URL(string: raw) {
            var headers: [String: String] = [:]
            if let header = env["OPENFUSE_TEST_MPV_HEADER"] {
                let parts = header.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 { headers[parts[0]] = parts[1].trimmingCharacters(in: .whitespaces) }
            }
            var sidecars: [SubtitleTrack] = []
            for key in ["OPENFUSE_TEST_MPV_SUB1", "OPENFUSE_TEST_MPV_SUB2"] {
                if let rawSub = env[key], let subURL = URL(string: rawSub) {
                    sidecars.append(SubtitleTrack(
                        id: "test-sub-\(key)", displayName: key.hasSuffix("1") ? "中文（简体） (ASS)" : "中文（繁體） (ASS)",
                        language: key.hasSuffix("1") ? "zh-Hans" : "zh-Hant",
                        format: SubtitleFormat(fileExtension: subURL.pathExtension), source: .external, url: subURL
                    ))
                }
            }
            autoplayItem = MobilePlaybackItem(
                url: url, title: env["OPENFUSE_TEST_MPV_TITLE"] ?? "WebDAV MKV", subtitle: nil,
                fingerprint: MediaFingerprint(path: url.absoluteString, fileSize: 0, modifiedAt: nil),
                resumePosition: nil, sourceKind: "webdav", sourceID: "test", remotePath: nil,
                remoteURL: url.absoluteString, httpHeaders: headers, sidecarSubtitles: sidecars
            )
            return
        }
        if env["OPENFUSE_BROWSE_ACCEPTANCE"] == "1" {
            showSources = true
            return
        }
        await model.bootstrapTestSourcesIfRequested()
        model.startMetadataPrefetchIfNeeded()
        guard model.autoplaySample, autoplayItem == nil else { return }
        let preferred = env["OPENFUSE_AUTOPLAY_SOURCE"] ?? ""
        var candidates = model.groups.filter {
            preferred.isEmpty ? $0.primary.sourceKind != "local" : $0.primary.sourceKind == preferred
        }
        if let title = env["OPENFUSE_AUTOPLAY_TITLE"], !title.isEmpty {
            candidates = candidates.filter { group in group.works.contains { $0.title.localizedCaseInsensitiveContains(title) } }
        }
        guard let work = (candidates.first ?? model.groups.first)?.primary else { return }
        var chosenEpisode: LibraryEpisode?
        if let query = env["OPENFUSE_AUTOPLAY_EPISODE"], !query.isEmpty {
            let list = model.episodes(for: work.id)
            if let index = Int(query), index > 0, index <= list.count {
                chosenEpisode = list[index - 1]
            } else {
                chosenEpisode = list.first { $0.title.localizedCaseInsensitiveContains(query) || ($0.episodeLabel ?? "").localizedCaseInsensitiveContains(query) }
            }
        }
        autoplayItem = await model.playbackItemAsync(for: work, episode: chosenEpisode)
    }

    private func writeVerifyReceipt(_ obj: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(obj), let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? data.write(to: model.supportDirectory.appendingPathComponent("device-verify-receipt.json"))
    }

    private var compactView: some View {
        TabView(selection: $selectedTab) {
            ForEach(MobileTab.allCases, id: \.self) { tab in
                NavigationStack {
                    pageView(tab)
                        .navigationDestination(for: LibraryWork.self) { work in
                            MobileGroupDetailView(group: groupFor(work))
                                .environmentObject(model)
                        }
                }
                .tabItem { Label(tab.title, systemImage: tab.icon) }
                .tag(tab)
            }
        }
    }

    @ViewBuilder
    private func pageView(_ tab: MobileTab) -> some View {
        switch tab {
        case .home:
            MobileHomePage(
                onImport: { showImporter = true },
                onAddSource: { showSources = true },
                onBrowseLibrary: { selectLibraryPage() }
            )
        case .library:
            MobileLibraryPage(onImport: { showImporter = true }, onAddSource: { showSources = true })
        case .files:
            MobileFilesPage(onImport: { showImporter = true }, onAddSource: { showSources = true })
        case .settings:
            MobileAboutView()
        }
    }

    private func groupFor(_ work: LibraryWork) -> LibraryGroup {
        model.group(for: work) ?? LibraryGroup(id: work.id, key: work.mergeKey, primary: work, works: [work])
    }

    private func selectLibraryPage() {
        selectedTab = .library
        sidebarItem = .page(.library)
    }

    private var splitView: some View {
        NavigationSplitView {
            List(selection: $sidebarItem) {
                Section {
                    ForEach(MobileTab.allCases, id: \.self) { tab in
                        Label(tab.title, systemImage: tab.icon).tag(MobileSidebarItem.page(tab))
                    }
                }
                if !model.webdavSources.isEmpty || !model.jellyfinSources.isEmpty {
                    Section("来源") {
                        ForEach(model.webdavSources) { source in
                            Label(source.name, systemImage: "externaldrive.connected.to.line.below")
                                .tag(MobileSidebarItem.webdav(source.id))
                        }
                        ForEach(model.jellyfinSources) { source in
                            Label(source.name, systemImage: "play.tv")
                                .tag(MobileSidebarItem.jellyfin(source.id))
                        }
                    }
                }
            }
            .navigationTitle("OpenFuse")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if let text = model.metadataStatus {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(text).font(.caption).lineLimit(2)
                            Spacer()
                            Button("停止") { model.stopMetadataPrefetch() }.font(.caption)
                        }
                    }
                    HStack {
                        Button { showSources = true } label: {
                            Label("添加来源", systemImage: "plus").font(.callout.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Button { sidebarItem = .page(.settings) } label: {
                            Image(systemName: "gearshape").frame(width: 32, height: 32)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("设置")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.bar)
            }
        } detail: {
            NavigationStack {
                switch sidebarItem ?? .page(.home) {
                case .page(let tab):
                    pageView(tab)
                        .navigationDestination(for: LibraryWork.self) { work in
                            MobileGroupDetailView(group: groupFor(work)).environmentObject(model)
                        }
                case .webdav(let id):
                    if let source = model.webdavSources.first(where: { $0.id == id }) {
                        MobileWebDAVBrowserView(source: source).environmentObject(model)
                    } else { ContentUnavailableView("来源已移除", systemImage: "externaldrive.badge.xmark") }
                case .jellyfin(let id):
                    if let source = model.jellyfinSources.first(where: { $0.id == id }) {
                        MobileJellyfinBrowserView(source: source).environmentObject(model)
                    } else { ContentUnavailableView("来源已移除", systemImage: "tv.badge.exclamationmark") }
                }
            }
        }
    }
}

// MARK: - Home

struct MobileHomePage: View {
    @EnvironmentObject private var model: MobileLibraryModel
    var onImport: () -> Void
    var onAddSource: () -> Void
    var onBrowseLibrary: () -> Void

    @State private var playItem: MobilePlaybackItem?
    @State private var loadingPlay = false
    @State private var historyWork: LibraryWork?

    private var recentGroups: [(group: LibraryGroup, record: PlaybackRecord)] {
        var result: [(LibraryGroup, PlaybackRecord)] = []
        for group in model.groups {
            let records = model.mergedEpisodes(for: group).compactMap { model.record(for: $0) }
            if let latest = records.max(by: { $0.lastPlayedAt < $1.lastPlayedAt }),
               !latest.isFinished, ResumePolicy.resumePosition(for: latest) != nil {
                result.append((group, latest))
            }
        }
        return result.sorted { $0.1.lastPlayedAt > $1.1.lastPlayedAt }
    }

    private var movies: [LibraryGroup] {
        model.groups.filter { $0.primary.kind == .movie }.sorted { $0.primary.addedAt > $1.primary.addedAt }
    }

    private var series: [LibraryGroup] {
        model.groups.filter { $0.primary.kind == .series }.sorted { $0.primary.addedAt > $1.primary.addedAt }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if let metadataStatus = model.metadataStatus {
                    HStack(spacing: 10) {
                        ProgressView(value: model.metadataFraction)
                            .frame(maxWidth: 70)
                        Text(metadataStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("停止") { model.stopMetadataPrefetch() }.font(.caption)
                    }
                    .padding(12)
                    .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 12))
                }

                if model.groups.isEmpty {
                    emptyState
                } else {
                    if !recentGroups.isEmpty {
                        shelfHeader("继续观看", detail: nil, action: nil)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(recentGroups, id: \.group.id) { item in
                                    continueCard(group: item.group, record: item.record)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                        .padding(.horizontal, -20)
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "play.circle").font(.title2).foregroundStyle(MobileTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("还没有播放记录").font(.subheadline.weight(.semibold))
                                Text("去媒体库挑一部开始看吧").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("浏览媒体库", action: onBrowseLibrary).buttonStyle(.bordered)
                        }
                        .padding(14)
                        .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 14))
                    }

                    if !movies.isEmpty {
                        posterShelf("最近添加的电影", groups: movies)
                    }
                    if !series.isEmpty {
                        posterShelf("最近添加的剧集", groups: series)
                    }
                    sourceStrip
                }

                if let status = model.status {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .background(MobileTheme.background)
        .navigationTitle("首页")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $historyWork) { work in
            let resolved = model.group(for: work) ?? LibraryGroup(id: work.id, key: work.mergeKey, primary: work, works: [work])
            MobileGroupDetailView(group: resolved).environmentObject(model)
        }
        .mobilePlayerCover($playItem)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(MobileTheme.panel)
                VStack(spacing: 12) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 54)).foregroundStyle(MobileTheme.accent)
                    Text("把片源放进 OpenFuse").font(.title3.weight(.bold))
                    Text("直连 WebDAV、Jellyfin 或 Emby，原画播放 MKV、HEVC 与 ASS 字幕。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(28)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 10) {
                Button(action: onAddSource) {
                    Label("添加 WebDAV / Jellyfin / Emby 来源", systemImage: "plus")
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).tint(MobileTheme.accentFill)
                Button(action: onImport) {
                    Label("从本机导入视频", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func shelfHeader(_ title: String, detail: String?, action: (() -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold))
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if let action { Button("查看全部", action: action).font(.subheadline) }
        }
    }

    private func continueCard(group: LibraryGroup, record: PlaybackRecord) -> some View {
        let progress = record.duration > 0 ? min(max(record.position / record.duration, 0), 1) : 0
        let resume = ResumePolicy.resumePosition(for: record) ?? record.position
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { @MainActor in
                    loadingPlay = true
                    playItem = await model.continuePlaybackItem(for: group)
                    loadingPlay = false
                }
            } label: {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        ZStack(alignment: .bottomLeading) {
                            MobileFallbackRemoteImage(url: continueStill(group: group, record: record), fallbackURL: model.posterURL(for: group.primary))
                            LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.primary.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                                Text(record.episodeLabel.map { "\($0) · 续播 \(mobileTimecode(resume))" } ?? "续播 \(mobileTimecode(resume))")
                                    .font(.caption).foregroundStyle(.white.opacity(0.9))
                            }
                            .padding(12)
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 36)).foregroundStyle(.white.opacity(0.95))
                                .padding(14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            GeometryReader { geo in
                                HStack(spacing: 0) {
                                    Rectangle().fill(MobileTheme.accent).frame(width: geo.size.width * progress)
                                    Color.clear
                                }
                            }
                            .frame(height: 4)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            HStack {
                Text(record.episodeLabel ?? (group.primary.year.map(String.init) ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { historyWork = group.primary } label: {
                    Text("详情").font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 270)
    }

    private func continueStill(group: LibraryGroup, record: PlaybackRecord) -> URL? {
        let merged = model.mergedEpisodes(for: group)
        let episode = merged.first { model.record(for: $0)?.mediaPath == record.mediaPath } ?? merged.first
        if let first = episode?.versions.first {
            return model.episodeStillURL(episode: first.episode, work: first.work)
        }
        return model.posterURL(for: group.primary)
    }

    private func posterShelf(_ title: String, groups: [LibraryGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            shelfHeader(title, detail: "\(groups.count) 部", action: onBrowseLibrary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(groups) { group in
                        NavigationLink {
                            MobileGroupDetailView(group: group).environmentObject(model)
                        } label: {
                            MobileLibraryCard(group: group, compact: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var sourceStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("来源").font(.title3.weight(.bold))
                Spacer()
                Button("管理") { onAddSource() }.font(.subheadline)
            }
            HStack(spacing: 10) {
                Label("WebDAV \(model.webdavSources.count)", systemImage: "externaldrive")
                    .font(.footnote).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(MobileTheme.panel, in: Capsule())
                Label("Jellyfin / Emby \(model.jellyfinSources.count)", systemImage: "play.tv")
                    .font(.footnote).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(MobileTheme.panel, in: Capsule())
            }
        }
    }
}

// MARK: - Library

enum MobileLibrarySort: String, CaseIterable, Identifiable {
    case title, year, added, recent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "标题"
        case .year: return "年份"
        case .added: return "最近添加"
        case .recent: return "最近播放"
        }
    }
}

struct MobileLibraryPage: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.isSearching) private var isSearching
    var onImport: () -> Void
    var onAddSource: () -> Void

    @AppStorage("openfuse.spoilerProtection") private var spoiler = false
    @AppStorage("openfuse.libraryLayout") private var layout = "grid"
    @State private var query = ""
    @State private var kind: LibraryKind?
    @State private var watch: MobileWatchState?
    @State private var resolution: Int?
    @State private var sort: MobileLibrarySort = .title
    @State private var editingGroup: LibraryGroup?
    @State private var mergingGroup: LibraryGroup?
    @State private var playItem: MobilePlaybackItem?
    @State private var preparingContinueTitle: String?
    @State private var preparingContinueToken = UUID()

    private var visible: [LibraryGroup] {
        var items = model.groups
        if let kind { items = items.filter { $0.primary.kind == kind } }
        if let watch { items = items.filter { model.watchState(for: $0) == watch } }
        if let resolution {
            items = items.filter { group in
                guard let h = model.resolutionHeight(for: group) else { return false }
                switch resolution {
                case 2160: return h >= 2000
                case 1080: return h >= 1000 && h < 2000
                default: return h >= 700 && h < 1000
                }
            }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            items = items.filter { group in
                group.works.contains {
                    $0.title.localizedCaseInsensitiveContains(q)
                        || ($0.groupingTitle ?? "").localizedCaseInsensitiveContains(q)
                        || ($0.overview ?? "").localizedCaseInsensitiveContains(q)
                }
            }
        }
        switch sort {
        case .title: items.sort { $0.primary.sortTitle.localizedStandardCompare($1.primary.sortTitle) == .orderedAscending }
        case .year: items.sort { ($0.primary.year ?? 0) > ($1.primary.year ?? 0) }
        case .added: items.sort { ($0.primary.addedAt) > ($1.primary.addedAt) }
        case .recent:
            items.sort { lhs, rhs in
                let l = model.mergedEpisodes(for: lhs).compactMap { model.record(for: $0)?.lastPlayedAt }.max() ?? .distantPast
                let r = model.mergedEpisodes(for: rhs).compactMap { model.record(for: $0)?.lastPlayedAt }.max() ?? .distantPast
                return l > r
            }
        }
        return items
    }

    private var hasFilter: Bool { kind != nil || watch != nil || resolution != nil }

    var body: some View {
        VStack(spacing: 0) {
            Picker("类型", selection: $kind) {
                Text("全部").tag(LibraryKind?.none)
                Text("电影").tag(LibraryKind?.some(.movie))
                Text("剧集").tag(LibraryKind?.some(.series))
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)

            if visible.isEmpty {
                Spacer()
                emptyView
                Spacer()
            } else {
                ScrollView {
                    Group {
                        if layout == "grid" {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 170), spacing: 14)], spacing: 18) {
                                ForEach(visible) { group in card(for: group) }
                            }
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(visible) { group in listRow(for: group) }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(MobileTheme.background)
        .navigationTitle("媒体库")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索片名或简介")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    Menu {
                        Picker("观看状态", selection: $watch) {
                            Text("全部").tag(MobileWatchState?.none)
                            Text("未看").tag(MobileWatchState?.some(.unwatched))
                            Text("观看中").tag(MobileWatchState?.some(.inProgress))
                            Text("已看").tag(MobileWatchState?.some(.watched))
                        }
                        Picker("画质", selection: $resolution) {
                            Text("全部").tag(Int?.none)
                            Text("4K").tag(Int?.some(2160))
                            Text("1080p").tag(Int?.some(1080))
                            Text("720p").tag(Int?.some(720))
                        }
                        Toggle("防剧透", isOn: $spoiler)
                        if hasFilter { Button("清除筛选") { clearFilters() } }
                    } label: {
                        Image(systemName: hasFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("筛选")
                    Menu {
                        Picker("排序", selection: $sort) {
                            ForEach(MobileLibrarySort.allCases) { Text($0.label).tag($0) }
                        }
                        Button(layout == "grid" ? "切换为列表" : "切换为网格") {
                            layout = layout == "grid" ? "list" : "grid"
                        }
                        Divider()
                        Button("扫描全部来源到媒体库") {
                            Task {
                                for source in model.webdavSources { try? await model.scanWebDAV(source) }
                                for source in model.jellyfinSources { try? await model.scanJellyfin(source) }
                            }
                        }
                        .disabled(model.isWorking)
                        Button("更新影视资料") { model.startMetadataPrefetchIfNeeded(force: true) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .mobilePlayerCover($playItem)
        .sheet(item: $editingGroup) { group in
            MobileEditWorkSheet(group: group).environmentObject(model)
        }
        .sheet(item: $mergingGroup) { group in
            MobileMergeGroupSheet(group: group).environmentObject(model)
        }
        .overlay {
            if let title = preparingContinueTitle {
                MobilePreparingPlaybackOverlay(fileName: title, onCancel: { preparingContinueTitle = nil }).zIndex(50)
            }
        }
        .overlay(alignment: .bottom) {
            if let status = model.status, model.isWorking {
                Text(status).font(.caption).padding(10).background(.bar, in: Capsule())
            }
        }
    }

    private var emptyView: some View {
        ContentUnavailableView {
            Label(model.groups.isEmpty ? "还没有媒体" : "没有符合条件的影片", systemImage: model.groups.isEmpty ? "rectangle.stack.badge.plus" : "line.3.horizontal.decrease.circle")
        } description: {
            Text(model.groups.isEmpty ? "添加 WebDAV、Jellyfin 或 Emby 来源并扫描，或导入本机视频。" : "当前筛选条件过窄，可以清除筛选后重试。")
        } actions: {
            if model.groups.isEmpty {
                Button("添加或扫描来源", action: onAddSource).buttonStyle(.borderedProminent)
                Button("导入视频", action: onImport).buttonStyle(.bordered)
            } else {
                Button("清除筛选", action: clearFilters).buttonStyle(.borderedProminent)
            }
        }
    }

    private func clearFilters() {
        kind = nil; watch = nil; resolution = nil; query = ""
    }

    private func card(for group: LibraryGroup) -> some View {
        NavigationLink {
            MobileGroupDetailView(group: group).environmentObject(model)
        } label: {
            MobileLibraryCard(group: group, compact: false)
        }
        .buttonStyle(.plain)
        .contextMenu { groupActions(group) }
    }

    private func listRow(for group: LibraryGroup) -> some View {
        NavigationLink {
            MobileGroupDetailView(group: group).environmentObject(model)
        } label: {
            HStack(spacing: 12) {
                MobilePosterView(work: group.primary).frame(width: 56, height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.primary.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                    Text(subtitle(group)).font(.caption).foregroundStyle(.secondary)
                    if let overview = group.primary.overview, !spoiler {
                        Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(8)
            .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu { groupActions(group) }
    }

    @ViewBuilder
    private func groupActions(_ group: LibraryGroup) -> some View {
        Button("继续播放") {
            let token = UUID()
            preparingContinueToken = token
            preparingContinueTitle = group.primary.title
            Task { @MainActor in
                let item = await model.continuePlaybackItem(for: group)
                guard preparingContinueToken == token else { return }
                preparingContinueTitle = nil
                playItem = item
            }
        }
        Button("编辑资料…") { editingGroup = group }
        Button("合并到其他作品…") { mergingGroup = group }
        if group.works.count > 1 {
            Button("从分组拆分") { model.splitWork(group.primary) }
        }
        if model.overrides[group.primary.id]?.mergeGroupID != nil {
            Button("恢复自动分组") { model.resetGrouping(group.primary) }
        }
    }

    private func subtitle(_ group: LibraryGroup) -> String {
        let work = group.primary
        let kindText = work.kind == .movie ? "电影" : "\(group.mergedEpisodeCountText) 集"
        return [work.year.map(String.init), kindText, group.sourceLabel].compactMap { $0 }.joined(separator: " · ")
    }
}

private extension LibraryGroup {
    var mergedEpisodeCountText: String { String(episodeCountText) }
    private var episodeCountText: Int { works.map(\.episodeCount).max() ?? primary.episodeCount }
}

struct MobileLibraryCard: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let group: LibraryGroup
    var compact: Bool = false

    var body: some View {
        let progress = groupProgress
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                MobilePosterView(work: group.primary)
                if let progress, progress > 0, progress < 1 {
                    GeometryReader { geo in
                        Rectangle().fill(MobileTheme.accent).frame(width: geo.size.width * progress, height: 4)
                    }
                    .frame(height: 4)
                }
            }
            Text(group.primary.title)
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2).multilineTextAlignment(.leading)
                .frame(height: 38, alignment: .top)
            Text(meta)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: compact ? 132 : nil)
    }

    private var groupProgress: Double? {
        let merged = model.mergedEpisodes(for: group)
        if merged.isEmpty { return model.progress(for: group.primary) }
        let finished = merged.filter { model.record(for: $0)?.isFinished == true }.count
        let records = merged.compactMap { model.record(for: $0) }
        if let current = records.filter({ !$0.isFinished && $0.duration > 0 }).max(by: { $0.lastPlayedAt < $1.lastPlayedAt }) {
            return min(max(current.position / current.duration, 0), 1)
        }
        return merged.isEmpty ? nil : Double(finished) / Double(merged.count)
    }

    private var meta: String {
        let work = group.primary
        let kind = work.kind == .movie ? "电影" : "\(mergedCount) 集"
        return [work.year.map(String.init), kind].compactMap { $0 }.joined(separator: " · ")
    }

    private var mergedCount: Int {
        let merged = model.mergedEpisodes(for: group)
        return merged.isEmpty ? (group.works.map(\.episodeCount).max() ?? 0) : merged.count
    }
}

// MARK: - Detail

struct MobileGroupDetailView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let group: LibraryGroup

    @AppStorage("openfuse.spoilerProtection") private var spoiler = false
    @State private var revealSpoiler = false
    @State private var selectedSeason: Int?
    @State private var selectedEpisodeID: String?
    @State private var selectedVersionID: String?
    @State private var playItem: MobilePlaybackItem?
    @State private var isPreparingPlay = false
    @State private var playError: String?
    @State private var showEdit = false
    @State private var showMerge = false

    private var currentGroup: LibraryGroup { model.group(containing: group.primary.id) ?? group }
    private var work: LibraryWork { currentGroup.primary }
    private var merged: [MergedLibraryEpisode] { model.mergedEpisodes(for: currentGroup) }
    private var seasons: [Int] { Array(Set(merged.map(\.seasonNumber))).sorted() }
    private var activeSeason: Int? {
        if let selectedSeason, seasons.contains(selectedSeason) { return selectedSeason }
        return seasons.first
    }
    private var visibleEpisodes: [MergedLibraryEpisode] {
        guard let activeSeason, work.kind != .movie else { return merged }
        return merged.filter { $0.seasonNumber == activeSeason }
    }
    private var selectedEpisode: MergedLibraryEpisode? {
        visibleEpisodes.first { $0.id == selectedEpisodeID } ?? visibleEpisodes.first
    }
    private var selectedVersion: MergedLibraryVersion? {
        guard let episode = selectedEpisode else { return nil }
        return episode.versions.first { $0.id == selectedVersionID } ?? episode.versions.first
    }
    private var hidesOverview: Bool {
        spoiler && !revealSpoiler && model.watchState(for: currentGroup) != .watched
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                if !seasons.isEmpty && work.kind == .series && seasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(seasons, id: \.self) { number in
                                Button {
                                    selectedSeason = number
                                    selectedEpisodeID = nil
                                    selectedVersionID = nil
                                } label: {
                                    Text(number == 0 ? "特别篇" : "第 \(number) 季")
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(activeSeason == number ? MobileTheme.accentFill.opacity(0.2) : MobileTheme.panel,
                                                    in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                episodeList
                if let selectedEpisode { selectedEpisodeCard(selectedEpisode) }
            }
            .padding(20)
        }
        .overlay {
            if isPreparingPlay {
                MobilePreparingPlaybackOverlay(fileName: work.title, onCancel: nil).zIndex(50)
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(work.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("编辑资料…") { showEdit = true }
                    Button("合并到其他作品…") { showMerge = true }
                    if currentGroup.works.count > 1 {
                        Button("从分组拆分") { model.splitWork(work) }
                    }
                    if model.overrides[work.id]?.mergeGroupID != nil {
                        Button("恢复自动分组") { model.resetGrouping(work) }
                    }
                    if model.overrides[work.id] != nil {
                        Button("清除手动纠错") { model.clearOverride(workID: work.id) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showEdit) { MobileEditWorkSheet(group: currentGroup).environmentObject(model) }
        .sheet(isPresented: $showMerge) { MobileMergeGroupSheet(group: currentGroup).environmentObject(model) }
        .mobilePlayerCover($playItem)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                MobilePosterView(work: work)
                    .frame(width: 116, height: 174)
                VStack(alignment: .leading, spacing: 7) {
                    Text(work.title).font(.title2.weight(.bold))
                    Text(metaText).font(.caption).foregroundStyle(.secondary)
                    Text(currentGroup.sourceLabel)
                        .font(.caption2.weight(.medium)).foregroundStyle(MobileTheme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(MobileTheme.accent.opacity(0.12), in: Capsule())
                    Button {
                        startContinue()
                    } label: {
                        HStack {
                            if isPreparingPlay { ProgressView().tint(.white) }
                            Label(isPreparingPlay ? "正在准备…" : "继续观看", systemImage: "play.fill")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .frame(maxWidth: .infinity)
                        .background(MobileTheme.accentFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isPreparingPlay)
                }
            }
            if hidesOverview {
                HStack {
                    Text("简介已隐藏（防剧透）").font(.subheadline).foregroundStyle(.secondary)
                    Button("显示") { revealSpoiler = true }.font(.footnote)
                }
            } else if let overview = work.overview, !overview.isEmpty {
                MobileExpandableOverview(text: overview, lineLimit: 4)
            }
            if let playError { Text(playError).font(.footnote).foregroundStyle(MobileTheme.danger) }
        }
    }

    private var metaText: String {
        [work.year.map(String.init), work.kind == .movie ? "电影" : "剧集"].compactMap { $0 }.joined(separator: " · ")
    }

    private func startContinue() {
        Task { @MainActor in
            isPreparingPlay = true; playError = nil
            playItem = await model.continuePlaybackItem(for: currentGroup)
            if playItem == nil { playError = model.status ?? "没有找到可播放的片源" }
            isPreparingPlay = false
        }
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if work.kind == .series || visibleEpisodes.count > 1 {
                Text("剧集（\(visibleEpisodes.count)）").font(.headline)
            }
            ForEach(visibleEpisodes) { episode in
                let first = episode.versions.first
                let rec = model.record(for: episode)
                HStack(spacing: 12) {
                    Button {
                        selectedEpisodeID = episode.id
                        selectedVersionID = nil
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                if let first {
                                    MobileFallbackRemoteImage(
                                        url: model.episodeStillURL(episode: first.episode, work: first.work),
                                        fallbackURL: model.posterURL(for: first.work)
                                    )
                                }
                            }
                            .frame(width: 116, height: 66)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(episode.episodeLabel ?? "电影").font(.caption2).foregroundStyle(.secondary)
                                Text(episode.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                                if let rec, rec.isFinished {
                                    Label("已看", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(MobileTheme.accent)
                                } else if let progress = model.progress(for: episode), progress > 0 {
                                    ProgressView(value: progress).tint(MobileTheme.accent)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Menu {
                        ForEach(episode.versions) { version in
                            Button(version.label) {
                                Task { playItem = await model.playbackItem(for: version) }
                            }
                        }
                    } label: {
                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(MobileTheme.accent)
                            .frame(width: 40, height: 44)
                    }
                    .accessibilityLabel("选择版本播放 \(episode.title)")
                }
                .padding(10)
                .background(selectedEpisode?.id == episode.id ? MobileTheme.accent.opacity(0.08) : MobileTheme.panel,
                            in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func selectedEpisodeCard(_ episode: MergedLibraryEpisode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(episode.episodeLabel.map { "\($0) · " } ?? "" + episode.title).font(.headline)
            if let overview = episode.overview, !overview.isEmpty, !hidesOverview {
                MobileExpandableOverview(text: overview, lineLimit: 4)
            } else if !hidesOverview {
                Text("暂无单集简介").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if episode.versions.count > 1, let selectedVersion {
                    Menu {
                        ForEach(episode.versions) { version in
                            Button(version.label) { selectedVersionID = version.id }
                        }
                    } label: {
                        Label(selectedVersion.label, systemImage: "film.stack")
                            .font(.caption).lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    playVersion(selectedVersion ?? episode.versions.first)
                } label: {
                    Label("播放", systemImage: "play.fill").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent).tint(MobileTheme.accentFill)
            }
        }
        .padding(14)
        .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func playVersion(_ version: MergedLibraryVersion?) {
        guard let version else { return }
        Task { @MainActor in
            isPreparingPlay = true
            playItem = await model.playbackItem(for: version)
            isPreparingPlay = false
        }
    }
}

// MARK: - Files tab

struct MobileFilesPage: View {
    @EnvironmentObject private var model: MobileLibraryModel
    var onImport: () -> Void
    var onAddSource: () -> Void

    var body: some View {
        List {
            Section {
                if model.webdavSources.isEmpty && model.jellyfinSources.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("按原始文件夹或服务器媒体库浏览").font(.headline)
                        Text("添加来源后可直接浏览目录与影片资料，也可以只浏览不扫描。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("添加 WebDAV / Jellyfin / Emby", action: onAddSource).buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 6)
                }
                ForEach(model.webdavSources) { source in
                    NavigationLink {
                        MobileWebDAVBrowserView(source: source).environmentObject(model)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name).font(.headline)
                                Text(source.baseURL.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: { Image(systemName: "externaldrive.fill").foregroundStyle(MobileTheme.accent) }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("扫描") { Task { try? await model.scanWebDAV(source) } }.tint(.blue)
                    }
                }
                ForEach(model.jellyfinSources) { source in
                    NavigationLink {
                        MobileJellyfinBrowserView(source: source).environmentObject(model)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.name).font(.headline)
                                Text("\(source.kind == "emby" ? "Emby" : "Jellyfin") · \(source.username)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "play.tv.fill").foregroundStyle(MobileTheme.accent) }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("扫描") { Task { try? await model.scanJellyfin(source) } }.tint(.blue)
                    }
                }
                Button(action: onAddSource) { Label("添加或管理来源", systemImage: "plus.circle") }
            } header: { Text("来源") } footer: {
                Text("浏览目录不会自动扫描整个媒体库；需要合并检索时在媒体库菜单选择「扫描全部来源到媒体库」。")
            }

            Section("本机文件") {
                Button(action: onImport) { Label("从「文件」导入视频…", systemImage: "square.and.arrow.down") }
                Button { model.scanLocalFiles() } label: {
                    Label("扫描「文件」App 中的 OpenFuse 文件夹", systemImage: "arrow.triangle.2.circlepath")
                }
                Text("支持 MKV、MP4、MOV 等。也可以在 Mac 的访达「文件共享」里，或 iPhone 的「文件」App → 我的 iPhone → OpenFuse 中直接拷入视频。")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            if let status = model.status {
                Section { Text(status).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("文件")
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Sheets

private struct MobileEditWorkSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let group: LibraryGroup
    @State private var title = ""
    @State private var year = ""
    @State private var overview = ""
    @State private var poster = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("影视资料纠错") {
                    TextField("标题", text: $title)
                    TextField("年份", text: $year).keyboardType(.numberPad)
                    TextField("简介", text: $overview, axis: .vertical).lineLimit(4...10)
                    TextField("海报 URL 或本机图片路径", text: $poster)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    Button("清除手动纠错") {
                        model.clearOverride(workID: group.primary.id)
                        dismiss()
                    }
                    .foregroundStyle(MobileTheme.danger)
                } footer: {
                    Text("手动修改只保存在这台设备上，不会被重新扫描覆盖；手动分组的合并/拆分规则不受影响。")
                }
            }
            .navigationTitle("编辑资料")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        model.setOverride(
                            workID: group.primary.id, title: title,
                            year: Int(year.trimmingCharacters(in: .whitespaces)), overview: overview, poster: poster
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                let work = group.primary
                title = work.title
                year = work.year.map(String.init) ?? ""
                overview = work.overview ?? ""
                poster = model.posterURL(for: work)?.absoluteString ?? ""
            }
        }
    }
}

private struct MobileMergeGroupSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss
    let group: LibraryGroup

    private var targets: [LibraryGroup] {
        model.groups.filter { $0.key != group.key && $0.primary.kind == group.primary.kind }
    }

    var body: some View {
        NavigationStack {
            List(targets) { target in
                Button {
                    model.mergeWork(group.primary, into: target.primary)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(target.primary.title).foregroundStyle(.primary)
                            Text(target.sourceLabel).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.triangle.merge").foregroundStyle(MobileTheme.accent)
                    }
                }
            }
            .overlay {
                if targets.isEmpty {
                    ContentUnavailableView("没有可合并的目标", systemImage: "arrow.triangle.merge", description: Text("先扫描另一个来源，或确认目标作品类型相同。"))
                }
            }
            .navigationTitle("合并到…")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

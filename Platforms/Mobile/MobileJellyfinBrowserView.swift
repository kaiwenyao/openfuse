import OpenFuseData
import SwiftUI

/// Direct Jellyfin / Emby browsing. Pushed inside an existing NavigationStack
/// (媒体来源), so this view must not create its own stack.
struct MobileJellyfinBrowserView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let source: JellyfinSource

    @State private var views: [JellyfinItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && views.isEmpty {
                ProgressView("正在加载媒体库…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, views.isEmpty {
                ContentUnavailableView {
                    Label("无法加载媒体库", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await loadViews() } }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                }
            } else if views.isEmpty {
                ContentUnavailableView("没有可用的媒体库", systemImage: "rectangle.stack", description: Text("服务器未返回媒体库，请确认账号权限后重试。"))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 14, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(views) { item in
                            NavigationLink(value: item) {
                                JellyfinPosterCard(
                                    item: item,
                                    imageURL: model.jellyfinImageURL(source: source, itemID: item.id, tag: item.primaryImageTag, type: "Primary", maxWidth: 480)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
                .refreshable { await loadViews() }
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(source.name)
        .navigationDestination(for: JellyfinItem.self) { item in
            jellyfinDestination(source: source, item: item)
        }
        .task { await loadViews() }
    }

    private func loadViews() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            views = try await model.loadJellyfinViews(source)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@ViewBuilder
private func jellyfinDestination(source: JellyfinSource, item: JellyfinItem) -> some View {
    if item.itemType == "Series" {
        MobileJellyfinSeriesView(source: source, item: item)
    } else if item.isPlayable {
        MobileJellyfinDetailView(source: source, item: item)
    } else {
        MobileJellyfinItemsView(source: source, parent: item)
    }
}

// MARK: - Folder / library item grid

struct MobileJellyfinItemsView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let source: JellyfinSource
    let parent: JellyfinItem

    @State private var items: [JellyfinItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @AppStorage("openfuse.browserLayout") private var layout = "grid"

    private var filteredItems: [JellyfinItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView("正在加载…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("无法加载内容", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await loadItems() } }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                }
            } else if items.isEmpty {
                ContentUnavailableView("这里是空的", systemImage: "folder", description: Text("没有可显示的子项目。"))
            } else if filteredItems.isEmpty {
                ContentUnavailableView("没有匹配的结果", systemImage: "magnifyingglass", description: Text("换个关键词试试。"))
            } else if layout == "grid" {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12, alignment: .top)], alignment: .leading, spacing: 16) {
                        ForEach(filteredItems) { item in
                            NavigationLink(value: item) {
                                JellyfinPosterCard(
                                    item: item,
                                    imageURL: model.jellyfinImageURL(source: source, itemID: item.id, tag: item.primaryImageTag, type: "Primary", maxWidth: 480)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
                .refreshable { await loadItems() }
            } else {
                List(filteredItems) { item in
                    NavigationLink(value: item) {
                        HStack(spacing: 12) {
                            MobileRemoteImage(
                                url: model.jellyfinImageURL(source: source, itemID: item.id, tag: item.primaryImageTag, type: "Primary", maxWidth: 200),
                                contentMode: .fill
                            )
                            .frame(width: 48, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(MobileTheme.text)
                                    .lineLimit(2)
                                Text(itemSubtitle(item))
                                    .font(.caption)
                                    .foregroundStyle(MobileTheme.secondary)
                                    .lineLimit(1)
                                if let progress = itemProgress(item) {
                                    ProgressView(value: progress)
                                        .tint(MobileTheme.accent)
                                }
                            }
                            if item.userData?.played == true {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(MobileTheme.accent)
                                    .accessibilityLabel("已看")
                            }
                        }
                        .frame(minHeight: 44)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await loadItems() }
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(parent.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    layout = layout == "grid" ? "list" : "grid"
                } label: {
                    Image(systemName: layout == "grid" ? "list.bullet" : "square.grid.2x2")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(layout == "grid" ? "切换为列表" : "切换为网格")
            }
        }
        .task { await loadItems() }
    }

    private func loadItems() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            items = try await model.loadJellyfinItems(source, parentID: parent.id)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private func itemSubtitle(_ item: JellyfinItem) -> String {
    var parts: [String] = []
    if let label = item.episodeLabel { parts.append(label) }
    if let year = item.productionYear { parts.append(String(year)) }
    return parts.isEmpty ? item.subtitle : parts.joined(separator: " · ")
}

private func itemProgress(_ item: JellyfinItem) -> Double? {
    guard let ticks = item.userData?.playbackPositionTicks, ticks > 0,
          let total = item.runTimeTicks, total > 0 else { return nil }
    let ratio = Double(ticks) / Double(total)
    return ratio > 0 && ratio < 1 ? ratio : nil
}

private struct JellyfinPosterCard: View {
    let item: JellyfinItem
    let imageURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                MobileRemoteImage(url: imageURL, contentMode: .fill)
                if let progress = itemProgress(item) {
                    ProgressView(value: progress)
                        .tint(MobileTheme.accent)
                        .background(.black.opacity(0.35))
                }
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if item.userData?.played == true {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, MobileTheme.accentFill)
                        .padding(6)
                        .accessibilityLabel("已看")
                }
            }
            Text(item.name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MobileTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38, alignment: .topLeading)
            Text(itemSubtitle(item))
                .font(.caption)
                .foregroundStyle(MobileTheme.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Series detail

private struct MobileJellyfinSeasonGroup: Identifiable {
    let id: String
    let title: String
    let episodes: [JellyfinItem]
}

private struct MobileJellyfinSeriesView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let source: JellyfinSource
    let item: JellyfinItem

    @State private var series: JellyfinItem
    @State private var groups: [MobileJellyfinSeasonGroup] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var detailError: String?
    @State private var playbackItem: MobilePlaybackItem?
    @State private var playingID: String?
    @State private var playError: String?

    init(source: JellyfinSource, item: JellyfinItem) {
        self.source = source
        self.item = item
        _series = State(initialValue: item)
    }

    private var allEpisodes: [JellyfinItem] {
        groups.flatMap(\.episodes)
    }

    /// Next episode to play: first unplayed episode (resuming its position if
    /// any), otherwise the first episode in the show.
    private var nextEpisode: JellyfinItem? {
        allEpisodes.first { $0.userData?.played != true } ?? allEpisodes.first
    }

    var body: some View {
        Group {
            if isLoading && groups.isEmpty {
                ProgressView("正在加载剧集…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, groups.isEmpty {
                ContentUnavailableView {
                    Label("无法加载剧集", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                }
            } else {
                content
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(series.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .fullScreenCover(item: $playbackItem) { playback in
            MobilePlayerView(item: playback)
                .environmentObject(model)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ZStack(alignment: .bottomLeading) {
                    MobileRemoteImage(url: backdropURL, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 230)
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(series.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                        Text(itemSubtitle(series))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity)
                .clipped()

                VStack(alignment: .leading, spacing: 14) {
                    if let detailError {
                        Label("剧集资料未完全加载：\(detailError)", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(MobileTheme.secondary)
                    }
                    JellyfinRatingChips(ratings: [series.communityRatingLabel, series.criticRatingLabel].compactMap { $0 })
                    if let genres = series.genres, !genres.isEmpty {
                        JellyfinRatingChips(ratings: genres)
                    }
                    if let nextEpisode {
                        Button {
                            Task { await play(nextEpisode) }
                        } label: {
                            HStack {
                                if playingID != nil { ProgressView().tint(.white) }
                                Label((nextEpisode.userData?.playbackPositionTicks ?? 0) > 0 ? "续播 \(mobileTimecode(Double(nextEpisode.userData?.playbackPositionTicks ?? 0) / 10_000_000))" : "播放", systemImage: "play.fill")
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MobileTheme.accentFill)
                        .disabled(playingID != nil)
                    }
                    if let playError {
                        Text(playError).font(.footnote).foregroundStyle(MobileTheme.danger)
                    }
                    if let overview = series.overview, !overview.isEmpty {
                        MobileExpandableOverview(text: overview, lineLimit: 4)
                    }
                    if let people = series.people, !people.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("演职员").font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(people) { person in
                                        VStack(spacing: 4) {
                                            MobileRemoteImage(
                                                url: person.personID.flatMap {
                                                    model.jellyfinImageURL(source: source, itemID: $0, tag: person.primaryImageTag, type: "Primary", maxWidth: 200)
                                                },
                                                contentMode: .fill
                                            )
                                            .frame(width: 60, height: 60)
                                            .clipShape(Circle())
                                            Text(person.name)
                                                .font(.caption.weight(.medium))
                                                .lineLimit(1)
                                            Text(person.role ?? person.type ?? "")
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
                }
                .padding(.horizontal, 16)

                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.title)
                            .font(.headline)
                            .padding(.horizontal, 16)
                        LazyVStack(spacing: 10) {
                            ForEach(group.episodes) { episode in
                                episodeRow(episode)
                                    .padding(.horizontal, 16)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 28)
        }
        .refreshable { await load() }
    }

    private var backdropURL: URL? {
        if series.backdropImageTag != nil {
            return model.jellyfinImageURL(source: source, itemID: series.id, tag: series.backdropImageTag, type: "Backdrop", maxWidth: 1280)
        }
        return model.jellyfinImageURL(source: source, itemID: series.id, tag: series.primaryImageTag, type: "Primary", maxWidth: 960)
    }

    private func episodeRow(_ episode: JellyfinItem) -> some View {
        HStack(spacing: 8) {
            NavigationLink(value: episode) {
                HStack(spacing: 12) {
                    MobileRemoteImage(
                        url: model.jellyfinImageURL(source: source, itemID: episode.id, tag: episode.primaryImageTag, type: "Primary", maxWidth: 400),
                        contentMode: .fill
                    )
                    .frame(width: 120, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(episode.episodeLabel ?? "单集")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MobileTheme.accent)
                        Text(episode.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MobileTheme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if episode.userData?.played == true {
                            Text("已看")
                                .font(.caption2)
                                .foregroundStyle(MobileTheme.secondary)
                        } else if let progress = itemProgress(episode) {
                            ProgressView(value: progress).tint(MobileTheme.accent)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            Button {
                Task { await play(episode) }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(playingID != nil)
            .accessibilityLabel("播放 \(episode.name)")
        }
        .padding(10)
        .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        detailError = nil
        do {
            let children = try await model.loadJellyfinItems(source, parentID: item.id)
            if let full = try? await model.loadJellyfinItem(source, id: item.id) {
                series = full
            } else {
                detailError = model.status ?? "简介或图片可能不完整"
            }

            let seasonItems = children.filter { $0.itemType == "Season" }
                .sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
            var buckets: [Int: (title: String, episodes: [JellyfinItem])] = [:]
            if !seasonItems.isEmpty {
                for (index, seasonItem) in seasonItems.enumerated() {
                    guard !Task.isCancelled else { return }
                    let number = seasonItem.indexNumber ?? (index + 1)
                    let episodes = (try? await model.loadJellyfinItems(source, parentID: seasonItem.id)) ?? []
                        .filter { $0.itemType == "Episode" || $0.isPlayable }
                        .sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
                    buckets[number] = (seasonItem.name, episodes)
                }
            }
            // Direct episodes (single-season shows or seasons without a folder):
            // merge any episodes not already fetched under a season container.
            let fetchedIDs = Set(buckets.values.flatMap { $0.episodes.map(\.id) })
            for child in children where child.itemType == "Episode" || (child.isPlayable && child.itemType != "Season") {
                guard !fetchedIDs.contains(child.id) else { continue }
                let seasonNumber = child.parentIndexNumber ?? 1
                var bucket = buckets[seasonNumber] ?? ("第 \(seasonNumber) 季", [])
                if !bucket.episodes.contains(where: { $0.id == child.id }) {
                    bucket.episodes.append(child)
                    bucket.episodes.sort { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
                }
                buckets[seasonNumber] = bucket
            }
            groups = buckets.keys.sorted().map { key in
                let bucket = buckets[key]!
                return MobileJellyfinSeasonGroup(id: "season-\(key)", title: bucket.title, episodes: bucket.episodes)
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func play(_ target: JellyfinItem) async {
        guard playingID == nil else { return }
        playingID = target.id
        playError = nil
        defer { playingID = nil }
        let subtitle = [target.episodeLabel, target.seriesName].compactMap { $0 }.joined(separator: " · ")
        if let result = await model.jellyfinPlaybackItem(
            source: source, itemID: target.id, title: target.name,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            workID: nil, episodeID: target.id,
            seasonNumber: target.parentIndexNumber ?? 0, episodeNumber: target.indexNumber ?? 0,
            preferredMediaSourceID: nil, versionLabel: nil, forceHLS: false
        ) {
            playbackItem = result
        } else {
            playError = model.status ?? "无法播放该集"
        }
    }
}

// MARK: - Movie / Episode detail

private struct MobileJellyfinDetailView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    let source: JellyfinSource
    let item: JellyfinItem

    @State private var detail: JellyfinItem
    @State private var mediaSources: [JellyfinMediaSource] = []
    @State private var selectedSourceID: String?
    @State private var isLoadingDetail = true
    @State private var detailError: String?
    @State private var playbackItem: MobilePlaybackItem?
    @State private var isPreparingPlayback = false
    @State private var playbackError: String?

    init(source: JellyfinSource, item: JellyfinItem) {
        self.source = source
        self.item = item
        _detail = State(initialValue: item)
    }

    private var resumeSeconds: TimeInterval? {
        guard let ticks = detail.userData?.playbackPositionTicks, ticks > 0 else { return nil }
        let seconds = Double(ticks) / 10_000_000
        return seconds >= 10 ? seconds : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack(alignment: .bottomLeading) {
                    MobileRemoteImage(url: heroImageURL, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 230)
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 4) {
                        if let label = detail.episodeLabel {
                            Text(label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MobileTheme.accent)
                        }
                        Text(detail.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(metaLine)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity)
                .clipped()

                VStack(alignment: .leading, spacing: 16) {
                    if isLoadingDetail {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载完整资料…")
                                .font(.footnote)
                                .foregroundStyle(MobileTheme.secondary)
                        }
                    }
                    if let detailError {
                        HStack {
                            Text("详细资料加载失败：\(detailError)")
                                .font(.footnote)
                                .foregroundStyle(MobileTheme.secondary)
                            Spacer()
                            Button("重试") { Task { await loadDetail() } }
                                .font(.footnote.weight(.medium))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }

                    JellyfinRatingChips(ratings: [detail.communityRatingLabel, detail.criticRatingLabel].compactMap { $0 })
                    if let genres = detail.genres, !genres.isEmpty {
                        JellyfinRatingChips(ratings: genres)
                    }

                    Button {
                        Task { await play() }
                    } label: {
                        HStack(spacing: 8) {
                            if isPreparingPlayback {
                                ProgressView().tint(.white)
                                Text("正在准备播放…")
                            } else {
                                Image(systemName: "play.fill")
                                Text(playTitle)
                            }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MobileTheme.accentFill)
                    .disabled(isPreparingPlayback || !detail.isPlayable)
                    .accessibilityLabel(playTitle)

                    if let playbackError {
                        Text(playbackError)
                            .font(.footnote)
                            .foregroundStyle(MobileTheme.danger)
                    }

                    if mediaSources.count > 1 {
                        versionSection
                    }

                    if let overview = detail.overview, !overview.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("简介").font(.headline)
                            MobileExpandableOverview(text: overview, lineLimit: 4)
                        }
                    }

                    if let people = detail.people, !people.isEmpty {
                        peopleSection(people)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(MobileTheme.background)
        .navigationTitle(detail.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadDetail() }
        .fullScreenCover(item: $playbackItem) { playback in
            MobilePlayerView(item: playback)
                .environmentObject(model)
        }
    }

    private var heroImageURL: URL? {
        if detail.backdropImageTag != nil {
            return model.jellyfinImageURL(source: source, itemID: detail.id, tag: detail.backdropImageTag, type: "Backdrop", maxWidth: 1280)
        }
        return model.jellyfinImageURL(source: source, itemID: detail.id, tag: detail.primaryImageTag, type: "Primary", maxWidth: 960)
    }

    private var metaLine: String {
        var parts: [String] = []
        if let release = detail.releaseLabel { parts.append(release) }
        if let ticks = detail.runTimeTicks, ticks > 0 {
            parts.append("\(Int(Double(ticks) / 10_000_000 / 60)) 分钟")
        }
        if let rating = detail.officialRating, !rating.isEmpty { parts.append(rating) }
        return parts.joined(separator: " · ")
    }

    private var playTitle: String {
        if let resumeSeconds { return "续播（\(mobileTimecode(resumeSeconds))）" }
        return "播放"
    }

    private var versionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("版本").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(mediaSources) { sourceItem in
                        let isSelected = selectedSourceID == sourceItem.id
                        Button {
                            selectedSourceID = sourceItem.id
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sourceItem.name.isEmpty ? "默认版本" : sourceItem.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MobileTheme.text)
                                    .lineLimit(1)
                                Text(versionSubtitle(sourceItem))
                                    .font(.caption)
                                    .foregroundStyle(MobileTheme.secondary)
                                    .lineLimit(1)
                            }
                            .padding(10)
                            .frame(minWidth: 140, minHeight: 60, alignment: .leading)
                            .background(MobileTheme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSelected ? MobileTheme.accent : Color.clear, lineWidth: 2)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func versionSubtitle(_ media: JellyfinMediaSource) -> String {
        var parts: [String] = []
        if let container = media.container, !container.isEmpty { parts.append(container.uppercased()) }
        if let size = media.size, size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return parts.isEmpty ? "可播放源" : parts.joined(separator: " · ")
    }

    private func peopleSection(_ people: [JellyfinPerson]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演职员").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(people) { person in
                        VStack(spacing: 4) {
                            MobileRemoteImage(
                                url: person.personID.flatMap {
                                    model.jellyfinImageURL(source: source, itemID: $0, tag: person.primaryImageTag, type: "Primary", maxWidth: 200)
                                },
                                contentMode: .fill
                            )
                            .frame(width: 60, height: 60)
                            .clipShape(Circle())
                            Text(person.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text(person.role ?? person.type ?? "")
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

    private func loadDetail() async {
        isLoadingDetail = true
        detailError = nil
        do {
            let full = try await model.loadJellyfinItem(source, id: item.id)
            detail = full
        } catch is CancellationError {
            isLoadingDetail = false
            return
        } catch {
            detailError = error.localizedDescription
        }
        isLoadingDetail = false

        if detail.isPlayable {
            var sources = detail.mediaSources ?? []
            if let client = model.jellyfinClient(for: source),
               let info = try? await client.playbackInfo(itemID: detail.id),
               !info.mediaSources.isEmpty {
                sources = info.mediaSources
            }
            mediaSources = sources
            if selectedSourceID == nil || !sources.contains(where: { $0.id == selectedSourceID }) {
                selectedSourceID = sources.first?.id
            }
        }
    }

    private func play() async {
        guard !isPreparingPlayback else { return }
        isPreparingPlayback = true
        playbackError = nil
        defer { isPreparingPlayback = false }
        let subtitle: String? = detail.itemType == "Episode"
            ? [detail.episodeLabel, detail.seriesName].compactMap { $0 }.joined(separator: " · ")
            : detail.releaseLabel
        let chosen = mediaSources.first { $0.id == selectedSourceID }
        var versionLabel: String?
        if mediaSources.count > 1, let chosen {
            versionLabel = "\(chosen.name) · \((chosen.container ?? "MP4").uppercased())"
        }
        if let playback = await model.jellyfinPlaybackItem(
            source: source, itemID: detail.id, title: detail.name, subtitle: subtitle?.isEmpty == true ? nil : subtitle,
            workID: nil, episodeID: detail.itemType == "Episode" ? detail.id : nil,
            seasonNumber: detail.parentIndexNumber ?? 0, episodeNumber: detail.indexNumber ?? 0,
            preferredMediaSourceID: selectedSourceID, versionLabel: versionLabel, forceHLS: false
        ) {
            playbackItem = playback
        } else {
            playbackError = model.status ?? "无法播放，请检查网络或服务器转码设置"
        }
    }
}

private struct JellyfinRatingChips: View {
    let ratings: [String]

    var body: some View {
        if !ratings.isEmpty {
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
    }
}

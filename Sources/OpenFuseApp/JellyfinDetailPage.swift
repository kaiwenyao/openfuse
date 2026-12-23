import AppKit
import OpenFuseCore
import SwiftUI

/// In-window Jellyfin work page: hero backdrop, season/episode selection,
/// ratings, people and the selected file's technical summary. Selecting an
/// episode only updates this page; playback starts from the play button.
struct JellyfinDetailPage: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var systemColorScheme
    let source: JellyfinSource
    let itemID: String
    let initialEpisodeID: String?
    var onBack: () -> Void

    @State private var item: JellyfinItem?
    @State private var series: JellyfinItem?
    @State private var seasons: [JellyfinItem] = []
    @State private var episodes: [JellyfinItem] = []
    @State private var selectedSeasonID: String?
    @State private var selectedEpisodeID: String?
    @State private var playback: JellyfinPlaybackInfo?
    @State private var selectedSourceID: String?
    @State private var externalRatings: [String] = []
    @State private var externalRatingsFromSeries = false
    @State private var people: [JellyfinPerson] = []
    @State private var peopleFromSeries = false
    @State private var isLoading = true
    @State private var isPlaybackLoading = false
    @State private var playBusy = false
    @State private var errorMessage: String?
    @State private var showMediaInfo = false
    @State private var selectionToken = UUID()
    /// Busy while the episodes of another season load; the strip on screen
    /// stays, but nothing in it can be clicked.
    @State private var seasonLoad = FolderLoadState<JellyfinItem>()
    @State private var failedSeason: JellyfinItem?

    private var currentItem: JellyfinItem { item ?? placeholderItem }
    private var placeholderItem: JellyfinItem {
        JellyfinItem(id: itemID, name: "", itemType: nil, collectionType: nil, parentID: nil,
                     seriesID: nil, seriesName: nil, seasonID: nil, indexNumber: nil,
                     parentIndexNumber: nil, productionYear: nil, overview: nil,
                     runTimeTicks: nil, imageTags: nil, userData: nil, dateCreated: nil,
                     mediaSources: nil)
    }
    private var isSeries: Bool { series != nil || currentItem.itemType == "Episode" }
    private var currentSource: JellyfinMediaSource? {
        guard let playback, !playback.mediaSources.isEmpty else { return nil }
        return playback.mediaSources.first { $0.id == selectedSourceID }
            ?? playback.mediaSources.first { $0.supportsDirectPlay == true }
            ?? playback.mediaSources[0]
    }
    private var mediaSummary: JellyfinMediaSummary? {
        currentSource.map(JellyfinMediaSummary.init(source:))
    }
    private var heroItem: JellyfinItem {
        if let series, series.backdropImageTag != nil { return series }
        return currentItem
    }
    private var hasBackdrop: Bool {
        model.jellyfinImageURL(source: source, item: heroItem, type: "Backdrop", maxWidth: 1600) != nil
    }
    private var heroTextColor: Color { hasBackdrop ? .white : Theme.text }
    private var heroSecondaryColor: Color { hasBackdrop ? .white.opacity(0.82) : Theme.secondary }

    var body: some View {
        Group {
            if isLoading && item == nil {
                ProgressView("正在读取资料…")
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, item == nil {
                ContentUnavailableView {
                    Label("无法读取资料", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await loadInitial() } }
                        .secondaryActionStyle()
                        .controlSize(.large)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 32) {
                            hero
                            if isSeries {
                                episodeStrip
                                    .id("episodes-section")
                            }
                            castSection
                            technicalSection
                                .id("technical-section")
                        }
                        .padding(.bottom, 32)
                    }
                    // The backdrop runs to the top edge of the window.
                    .ignoresSafeArea(edges: .top)
                    .onAppear {
                        if ProcessInfo.processInfo.environment["OPENFUSE_DETAIL_SCROLL_TECHNICAL"] == "1" {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo("technical-section", anchor: .bottom)
                                }
                            }
                        } else if initialEpisodeID != nil {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                proxy.scrollTo("episodes-section", anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .artworkUnderToolbar()
        .task { await loadInitial() }
        .task(id: seasonLoad.generation) { [generation = seasonLoad.generation] in
            await loadSeason(generation)
        }
    }

    // MARK: - Hero

    /// Full-bleed backdrop with the title block on its lower edge. The text
    /// sizes the hero, so an expanded synopsis makes it taller instead of
    /// running out of the picture.
    private var hero: some View {
        HStack(alignment: .bottom, spacing: 28) {
            if !hasBackdrop, let poster = model.jellyfinImageURL(source: source, item: currentItem, maxWidth: 400) {
                ArtworkBox(aspect: currentItem.itemType == "Episode" ? 16 / 9 : 2 / 3, cornerRadius: 14) {
                    RemoteImage(url: poster, maxPixelSize: 1024) { ArtworkPlaceholder(systemImage: "film") }
                }
                .frame(width: currentItem.itemType == "Episode" ? 300 : 210)
                .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
            }
            heroInfo
                .frame(maxWidth: 720, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.pageInset)
        .padding(.top, hasBackdrop ? 210 : 80)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, minHeight: hasBackdrop ? 470 : 0, alignment: .bottomLeading)
        .background {
            if hasBackdrop { heroBackdrop }
        }
        .environment(\.colorScheme, hasBackdrop ? .dark : systemColorScheme)
    }

    private var heroBackdrop: some View {
        Color.black
            .overlay {
                RemoteImage(
                    url: model.jellyfinImageURL(source: source, item: heroItem, type: "Backdrop", maxWidth: 1920),
                    maxPixelSize: 2048
                ) { Color(white: 0.12) }
            }
            .clipped()
            .overlay {
                // The text sits on whatever the server returns, so its half of
                // the picture has to be dark enough for white on a white frame.
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.30), location: 0),
                        .init(color: .black.opacity(0.10), location: 0.25),
                        .init(color: .black.opacity(0.62), location: 0.55),
                        .init(color: .black.opacity(0.88), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .accessibilityHidden(true)
    }

    private var heroInfo: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if let seriesName = series?.name ?? currentItem.seriesName, currentItem.itemType == "Episode" {
                    Text(seriesName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(heroSecondaryColor)
                }
                Text(titleText)
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(heroTextColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .textSelection(.enabled)
                Text(metadataLine)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(heroSecondaryColor)
                    .lineLimit(2)
            }
            HStack(spacing: 12) {
                Button {
                    Task { await play() }
                } label: {
                    Label(playLabel, systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                }
                .primaryActionStyle()
                .controlSize(.large)
                .disabled(playback == nil || playBusy)
                if isPlaybackLoading || playBusy { ProgressView().controlSize(.small) }
                if let source = currentSource {
                    Text(versionText(source))
                        .font(.callout)
                        .foregroundStyle(heroSecondaryColor)
                        .lineLimit(1)
                }
            }
            if let overview = currentItem.overview, !overview.isEmpty {
                ExpandableOverview(
                    text: overview,
                    collapsedLines: 3,
                    fontSize: 13,
                    color: hasBackdrop ? .white.opacity(0.9) : Theme.secondary,
                    lineSpacing: 3,
                    resetID: currentItem.id,
                    toggleColor: hasBackdrop ? .white : Theme.accent
                )
            }
            if !ratingChips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    RatingChips(ratings: ratingChips)
                }
            }
        }
    }

    private var titleText: String {
        if currentItem.itemType == "Episode" {
            return [currentItem.episodeLabel, currentItem.name].compactMap { $0 }.joined(separator: " · ")
        }
        return currentItem.name
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let ticks = currentItem.runTimeTicks, ticks > 0 {
            parts.append(Timecode.long(JellyfinTicks.seconds(ticks)))
        }
        if let release = currentItem.releaseLabel ?? series?.releaseLabel { parts.append(release) }
        if let rating = currentItem.officialRating ?? series?.officialRating, !rating.isEmpty { parts.append(rating) }
        let genres = currentItem.genres ?? series?.genres
        if let genres, !genres.isEmpty { parts.append(genres.joined(separator: " · ")) }
        return parts.joined(separator: "  ·  ")
    }

    private var playLabel: String {
        guard let position = currentItem.userData?.playbackPositionTicks, position > 0 else {
            return "播放"
        }
        return "继续观看"
    }

    private func versionText(_ source: JellyfinMediaSource) -> String {
        source.name.isEmpty ? "当前版本" : source.name
    }

    // MARK: - Seasons and episodes

    @ViewBuilder
    private var seasonSelector: some View {
        if seasons.count > 1 {
            if seasonLoad.isBusy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在读取分集")
            }
            Picker("季", selection: Binding(
                get: { seasonLoad.request?.target.id ?? selectedSeasonID ?? seasons[0].id },
                set: { id in
                    guard id != selectedSeasonID, let season = seasons.first(where: { $0.id == id }) else { return }
                    selectSeason(season)
                }
            )) {
                ForEach(seasons) { season in
                    Text(season.name).tag(season.id)
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(seasonLoad.isBusy)
            .accessibilityLabel("选择季")
        }
    }

    private var episodeStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "分集", detail: episodes.isEmpty ? nil : "\(episodes.count) 集") {
                seasonSelector
            }
            .padding(.horizontal, Metrics.pageInset)

            if let failedSeason {
                HStack(spacing: 8) {
                    Label("无法读取「\(failedSeason.name)」", systemImage: "wifi.exclamationmark")
                        .foregroundStyle(Theme.warning)
                    Button("重试") { selectSeason(failedSeason) }
                        .buttonStyle(.link)
                }
                .font(.callout)
                .padding(.horizontal, Metrics.pageInset)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(episodes) { episode in
                            episodeCard(episode)
                                .id(episode.id)
                        }
                    }
                    .padding(.horizontal, Metrics.pageInset)
                    .padding(.vertical, 10)
                }
                .padding(.vertical, -10)
                .onAppear {
                    if let selectedEpisodeID {
                        proxy.scrollTo(selectedEpisodeID, anchor: .center)
                    }
                }
                .onChange(of: selectedEpisodeID) { _, newValue in
                    if let newValue {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func episodeCard(_ episode: JellyfinItem) -> some View {
        let selected = episode.id == selectedEpisodeID
        let progress = watchProgress(episode)
        return Button {
            guard !seasonLoad.isBusy else { return }
            Task { await selectEpisode(episode) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                EpisodeStillFrame(isSelected: selected, progress: progress) {
                    if let url = model.jellyfinImageURL(source: source, item: episode, maxWidth: 480) {
                        RemoteImage(url: url, maxPixelSize: 512) { ArtworkPlaceholder(systemImage: "film") }
                    } else {
                        ArtworkPlaceholder(systemImage: "film")
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text([episode.episodeLabel, episode.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline)
                        .foregroundStyle(selected ? Theme.accent : Theme.text)
                        .lineLimit(1)
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.callout)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(width: 216, alignment: .leading)
            .contentShape(Rectangle())
        }
        .cardHover(name: episode.name)
        .buttonStyle(.plain)
        .folderBlocked(seasonLoad.isBusy)
        .accessibilityLabel("\(episode.episodeLabel ?? "") \(episode.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func watchProgress(_ episode: JellyfinItem) -> Double {
        guard let position = episode.userData?.playbackPositionTicks,
              let duration = episode.runTimeTicks, duration > 0 else { return 0 }
        return min(max(Double(position) / Double(duration), 0), 1)
    }

    // MARK: - Ratings

    private var ratingChips: [String] {
        var chips: [String] = []
        let seriesLabel = "整剧 · "
        if let rating = currentItem.communityRating, rating > 0 {
            chips.append(String(format: "社区评分 %.1f/10", rating))
        } else if let rating = series?.communityRating, rating > 0 {
            chips.append(String(format: "\(seriesLabel)社区评分 %.1f/10", rating))
        }
        if let rating = currentItem.criticRating, rating > 0 {
            chips.append(String(format: "影评人 %.0f%%", rating))
        } else if let rating = series?.criticRating, rating > 0 {
            chips.append(String(format: "\(seriesLabel)影评人 %.0f%%", rating))
        }
        chips.append(contentsOf: externalRatings.map { externalRatingsFromSeries ? "本剧 · \($0)" : $0 })
        return chips
    }

    // MARK: - Cast

    @ViewBuilder
    private var castSection: some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: peopleFromSeries ? "本剧演职员" : "演职员")
                    .padding(.horizontal, Metrics.pageInset)
                MediaRail {
                    ForEach(people) { person in
                        personCard(person)
                    }
                }
            }
        }
    }

    private func personCard(_ person: JellyfinPerson) -> some View {
        VStack(spacing: 8) {
            Color.clear
                .frame(width: 88, height: 88)
                .overlay {
                    if let url = model.jellyfinPersonImageURL(source: source, person: person) {
                        RemoteImage(url: url, maxPixelSize: 256) { personPlaceholder }
                    } else {
                        personPlaceholder
                    }
                }
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Theme.stroke, lineWidth: 1))
            VStack(spacing: 2) {
                Text(person.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text(roleLabel(person))
                    .font(.callout)
                    .foregroundStyle(Theme.secondary)
            }
            .lineLimit(2)
            .multilineTextAlignment(.center)
        }
        .frame(width: 104)
        .accessibilityElement(children: .combine)
    }

    private var personPlaceholder: some View {
        ZStack {
            Theme.elevated
            Image(systemName: "person.fill")
                .font(.system(size: 32))
                .foregroundStyle(Theme.secondary)
        }
    }

    private func roleLabel(_ person: JellyfinPerson) -> String {
        let type = (person.type ?? "").lowercased()
        let kind: String
        switch type {
        case "director": kind = "导演"
        case "actor": kind = "演员"
        case "writer": kind = "编剧"
        case "producer": kind = "制片"
        default: kind = person.type ?? ""
        }
        if let role = person.role, !role.isEmpty, type == "actor" {
            return "\(kind) · \(role)"
        }
        return kind
    }

    // MARK: - Technical information

    @ViewBuilder
    private var technicalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let playback, !playback.mediaSources.isEmpty {
                SectionHeader(title: "媒体信息") {
                    if playback.mediaSources.count > 1 {
                        Picker("版本", selection: Binding(
                            get: { selectedSourceID ?? playback.mediaSources[0].id },
                            set: { newValue in
                                selectedSourceID = newValue
                                showMediaInfo = false
                                model.setJellyfinDetailSelection(
                                    source: source,
                                    detailItemID: itemID,
                                    seasonID: selectedSeasonID,
                                    episodeID: selectedEpisodeID,
                                    mediaSourceID: newValue
                                )
                            }
                        )) {
                            ForEach(playback.mediaSources) { media in
                                Text(media.name.isEmpty ? media.id : media.name).tag(media.id)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("选择版本")
                    }
                }
            }

            if let summary = mediaSummary {
                VStack(alignment: .leading, spacing: 12) {
                    Text(summary.shortLine)
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    DisclosureGroup("全部参数", isExpanded: $showMediaInfo) {
                        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
                            ForEach(summary.detailLines, id: \.0) { pair in
                                GridRow {
                                    Text(pair.0).foregroundStyle(Theme.secondary)
                                    Text(pair.1)
                                        .foregroundStyle(Theme.text)
                                        .textSelection(.enabled)
                                }
                            }
                            if summary.detailLines.isEmpty {
                                Text("服务器没有返回更多参数").foregroundStyle(Theme.secondary)
                            }
                        }
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10)
                    }
                    .foregroundStyle(Theme.secondary)
                }
                .font(.callout)
                .padding(16)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .artworkEdge(cornerRadius: 14)
            } else if isPlaybackLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取文件参数…")
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .padding(.horizontal, Metrics.pageInset)
    }

    // MARK: - Loading

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        let token = UUID()
        selectionToken = token
        do {
            let base = try await model.loadJellyfinItem(source: source, itemID: itemID)
            guard selectionToken == token else { return }
            item = base
            if base.itemType == "Episode", let seriesID = base.seriesID {
                let seriesDetail = try? await model.loadJellyfinItem(source: source, itemID: seriesID)
                let seasonEntries = (try? await model.loadJellyfinItems(source: source, parentID: seriesID)) ?? []
                guard selectionToken == token else { return }
                series = seriesDetail
                seasons = seasonEntries.filter { $0.itemType == "Season" }
                    .sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
                let savedSeason = model.jellyfinSelectedSeasonID(for: source)
                selectedSeasonID = savedSeason
                    ?? base.seasonID
                    ?? seasons.first?.id
                if let seasonID = selectedSeasonID {
                    let seasonEpisodes = (try? await model.loadJellyfinItems(source: source, parentID: seasonID)) ?? []
                    guard selectionToken == token else { return }
                    episodes = seasonEpisodes.filter { $0.itemType == "Episode" }
                        .sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
                }
                selectedEpisodeID = episodes.contains(where: { $0.id == initialEpisodeID })
                    ? initialEpisodeID
                    : (episodes.first(where: { $0.id == base.id })?.id ?? episodes.first?.id ?? base.id)
                if let selectedEpisodeID,
                   let selected = episodes.first(where: { $0.id == selectedEpisodeID }) {
                    let detail = (try? await model.loadJellyfinItem(source: source, itemID: selectedEpisodeID)) ?? selected
                    guard selectionToken == token else { return }
                    item = detail
                }
            }
            // Left while this was loading: the page must not be remembered as open.
            guard selectionToken == token, !Task.isCancelled else { return }
            model.setJellyfinDetailSelection(
                source: source,
                detailItemID: itemID,
                seasonID: selectedSeasonID,
                episodeID: selectedEpisodeID,
                mediaSourceID: model.jellyfinSelectedMediaSourceID(for: source)
            )
            await loadPlaybackAndExtras(for: currentItem)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func selectSeason(_ season: JellyfinItem) {
        guard seasonLoad.enter(season, itemID: season.id) else { return }
        failedSeason = nil
        FolderAnnouncement.opening(season.name)
    }

    /// The season changes together with its episodes. Leaving the page cancels
    /// the request, and a failure keeps the season that was on screen.
    private func loadSeason(_ generation: Int) async {
        guard let season = seasonLoad.request?.target, seasonLoad.request?.id == generation else { return }
        let result: Result<[JellyfinItem], Error>
        do {
            result = .success(try await model.loadJellyfinItems(source: source, parentID: season.id))
        } catch {
            result = .failure(error)
        }
        guard seasonLoad.finish(generation) != nil, !Task.isCancelled else { return }
        switch result {
        case .success(let items):
            // Only the listing blocks; the first episode's details do not.
            showSeason(season, episodes: items)
        case .failure(let error):
            failedSeason = season
            FolderAnnouncement.failed("无法读取\(season.name)，\(error.localizedDescription)")
        }
    }

    private func showSeason(_ season: JellyfinItem, episodes seasonEpisodes: [JellyfinItem]) {
        let token = UUID()
        selectionToken = token
        selectedSeasonID = season.id
        episodes = seasonEpisodes.filter { $0.itemType == "Episode" }
            .sorted { ($0.indexNumber ?? 0) < ($1.indexNumber ?? 0) }
        guard let first = episodes.first else {
            selectedEpisodeID = nil
            playback = nil
            isPlaybackLoading = false
            return
        }
        selectedEpisodeID = first.id
        // Saved before the requests: afterwards the page may already be closed.
        model.setJellyfinDetailSelection(
            source: source,
            detailItemID: itemID,
            seasonID: season.id,
            episodeID: first.id,
            mediaSourceID: model.jellyfinSelectedMediaSourceID(for: source)
        )
        Task {
            let detail = (try? await model.loadJellyfinItem(source: source, itemID: first.id)) ?? first
            guard selectionToken == token else { return }
            item = detail
            await loadPlaybackAndExtras(for: currentItem)
        }
    }

    private func selectEpisode(_ episode: JellyfinItem) async {
        failedSeason = nil
        guard episode.id != selectedEpisodeID else { return }
        let token = UUID()
        selectionToken = token
        selectedEpisodeID = episode.id
        model.setJellyfinDetailSelection(
            source: source,
            detailItemID: itemID,
            seasonID: selectedSeasonID,
            episodeID: episode.id,
            mediaSourceID: model.jellyfinSelectedMediaSourceID(for: source)
        )
        let detail = (try? await model.loadJellyfinItem(source: source, itemID: episode.id)) ?? episode
        guard selectionToken == token else { return }
        item = detail
        await loadPlaybackAndExtras(for: currentItem)
    }

    private func loadPlaybackAndExtras(for item: JellyfinItem) async {
        let token = UUID()
        selectionToken = token
        isPlaybackLoading = true
        playback = nil
        selectedSourceID = nil
        do {
            let info = try await model.loadJellyfinPlaybackInfo(source: source, itemID: item.id)
            guard selectionToken == token, currentItem.id == item.id else { return }
            playback = info
            let preferred = model.jellyfinSelectedMediaSourceID(for: source)
            selectedSourceID = info.mediaSources.first(where: { $0.id == preferred })?.id
                ?? info.mediaSources.first?.id
            if ProcessInfo.processInfo.environment["OPENFUSE_EXPAND_MEDIA_INFO"] == "1" {
                showMediaInfo = true
            }
            externalRatings = await model.jellyfinExternalRatings(for: item)
            externalRatingsFromSeries = false
            if externalRatings.isEmpty, let series {
                externalRatings = await model.jellyfinExternalRatings(for: series)
                externalRatingsFromSeries = !externalRatings.isEmpty
            }
            guard selectionToken == token else { return }
            if let itemPeople = item.people, !itemPeople.isEmpty {
                people = itemPeople
                peopleFromSeries = false
            } else if let seriesPeople = series?.people, !seriesPeople.isEmpty {
                people = seriesPeople
                peopleFromSeries = true
            } else {
                people = []
                peopleFromSeries = false
            }
        } catch {
            guard selectionToken == token else { return }
            errorMessage = error.localizedDescription
        }
        isPlaybackLoading = false
        writeDebugState()
    }

    private func writeDebugState() {
        guard ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_JELLYFIN_DETAIL"] == "1" else { return }
        var payload: [String: Any] = [
            "title": currentItem.name,
            "itemID": currentItem.id,
            "selectedEpisodeID": selectedEpisodeID ?? "",
            "selectedSeasonID": selectedSeasonID ?? "",
            "selectedMediaSourceID": selectedSourceID ?? "",
            "playTargetItemID": currentItem.id,
            "isSeries": isSeries,
            "people": people.map { ["name": $0.name, "role": $0.role ?? "", "type": $0.type ?? ""] },
            "ratings": ratingChips,
        ]
        if let summary = mediaSummary {
            payload["shortLine"] = summary.shortLine
            payload["details"] = summary.detailLines.map { [$0.0, $0.1] }
        }
        let dir = model.acceptanceDirectory()
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("jellyfin-detail.json"), options: .atomic)
        }
    }

    private func play() async {
        guard let playback, let selectedSourceID else { return }
        playBusy = true
        await model.openJellyfinItem(
            source: source,
            itemID: currentItem.id,
            preferredMediaSourceID: selectedSourceID
        )
        playBusy = false
    }
}

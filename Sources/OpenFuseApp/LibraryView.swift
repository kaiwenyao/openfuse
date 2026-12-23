import AppKit
import OpenFuseCore
import SwiftUI

struct LibraryPoster: View {
    @EnvironmentObject private var model: AppModel
    let work: LibraryWork

    var body: some View {
        if let url = model.posterURL(for: work) {
            // Up to 200pt wide and 300pt tall (600px at 2x); the height drives
            // the bucket.
            RemoteImage(url: url, maxPixelSize: ImageLoadPolicy.maxPixelSize(pointSize: 300)) { placeholder }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.4, brightness: 0.38),
                    Color(hue: hue + 0.08, saturation: 0.5, brightness: 0.18),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 10) {
                Image(systemName: work.kind == .movie ? "film" : "tv")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.white.opacity(0.7))
                Text(work.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .lineLimit(3)
            }
        }
    }

    /// Stable across launches, unlike `hashValue`, so a work without a poster
    /// keeps its colour.
    private var hue: Double {
        Double(work.title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
    }
}

extension AppModel {
    /// Every poster kind resolves to one URL; the loader handles WebDAV auth,
    /// local files and caching.
    func posterURL(for work: LibraryWork) -> URL? {
        guard let parsed = PosterRef.parse(work.poster) else { return nil }
        switch parsed.kind {
        case "jellyfin":
            return jellyfinPosterURL(sourceID: work.sourceID, itemID: parsed.value, tag: parsed.extra)
        case "plex":
            return plexPosterURL(sourceID: work.sourceID, itemID: parsed.value)
        case "file":
            return URL(fileURLWithPath: parsed.value)
        case "remote":
            return URL(string: parsed.value)
        default:
            return nil
        }
    }
}

struct LibraryCard: View {
    @EnvironmentObject private var model: AppModel
    let group: LibraryGroup

    private var work: LibraryWork { group.primary }

    var body: some View {
        Button {
            model.route = .library(work)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkBox(aspect: 2 / 3) { LibraryPoster(work: work) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(work.title)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
                // One line each, so every card in a row has the same height;
                // the full title is in the tooltip.
                .lineLimit(1)
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(work.title)
        .accessibilityLabel("\(work.title)，\(work.kind == .movie ? "电影" : "剧集")，\(subtitle)")
        .cardHover(name: work.title)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let year = work.year { parts.append(String(year)) }
        if work.kind == .series {
            if work.seasonCount > 0 { parts.append("\(work.seasonCount) 季") }
            if work.episodeCount > 0 { parts.append("\(work.episodeCount) 集") }
        } else if let version = model.libraryVersions(itemID: work.id + "-main").first {
            parts.append(version.dynamicRange.map { "\(version.name) · \($0)" } ?? version.name)
        }
        if group.works.count > 1 {
            parts.append(group.sourceLabel)
        } else if parts.isEmpty {
            parts.append(LibraryAggregation.sourceLabel(work.sourceKind))
        }
        return parts.joined(separator: " · ")
    }
}

struct LibraryDetailView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("openfuse.spoilerProtection") private var spoilerProtection = false
    let work: LibraryWork

    @State private var mergedEpisodes: [MergedLibraryEpisode] = []
    @State private var selectedSeasonNumber: Int?
    @State private var selectedVersionID: String?
    @State private var isLoading = true
    @State private var showEdit = false
    @State private var showMerge = false
    @State private var revealSpoiler = false
    @State private var records: [String: PlaybackRecord] = [:]

    private var group: LibraryGroup? { model.group(for: work) }
    private var primary: LibraryWork {
        model.currentWork(id: work.id) ?? group?.primary ?? work
    }
    private var isMovie: Bool { primary.kind == .movie }
    private var activeGroup: LibraryGroup {
        group ?? LibraryGroup(id: primary.id, key: primary.mergeKey, primary: primary, works: [primary])
    }
    private var hideSpoilers: Bool {
        spoilerProtection && !revealSpoiler && model.watchState(for: activeGroup) != .watched
    }

    private var seasonNumbers: [Int] {
        Array(Set(mergedEpisodes.filter { $0.seasonNumber > 0 }.map(\.seasonNumber))).sorted()
    }

    private var visibleEpisodes: [MergedLibraryEpisode] {
        if isMovie { return mergedEpisodes }
        guard let season = selectedSeasonNumber else { return mergedEpisodes }
        return mergedEpisodes.filter { $0.seasonNumber == season }
    }

    private var movieVersions: [MergedLibraryVersion] {
        mergedEpisodes.first?.versions ?? []
    }

    private var selectedMovieVersion: MergedLibraryVersion? {
        movieVersions.first { $0.id == selectedVersionID } ?? movieVersions.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                hero
                if !isMovie { episodeSection }
            }
            .padding(.horizontal, Metrics.pageInset)
            .padding(.top, 20)
            .padding(.bottom, 36)
        }
        .background { AmbientBackdrop(url: model.posterURL(for: primary)) }
        .artworkUnderToolbar()
        .navigationTitle(primary.title)
        .toolbar { toolbar }
        .task { await load() }
        .onReceive(model.metadataPrefetch.libraryDidChange) { mergedEpisodes = model.mergedEpisodes(for: activeGroup) }
        .sheet(isPresented: $showEdit) {
            LibraryEditView(work: primary)
                .environmentObject(model)
        }
        .sheet(isPresented: $showMerge) {
            LibraryMergeView(current: primary)
                .environmentObject(model)
        }
    }

    // MARK: - Hero

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 32) {
            ArtworkBox(aspect: 2 / 3, cornerRadius: 14) { LibraryPoster(work: primary) }
                .frame(width: 230)
                .shadow(color: .black.opacity(0.28), radius: 24, y: 12)

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(primary.title)
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .textSelection(.enabled)
                    MetaLine(parts: metaParts)
                }
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    playControls
                }
                overview
            }
            .frame(maxWidth: 680, alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    private var metaParts: [String] {
        var parts: [String] = []
        if let year = primary.year { parts.append(String(year)) }
        parts.append(isMovie ? "电影" : "剧集")
        if !isMovie {
            if primary.seasonCount > 0 { parts.append("\(primary.seasonCount) 季") }
            if primary.episodeCount > 0 { parts.append("\(primary.episodeCount) 集") }
        } else if let runtime = mergedEpisodes.first?.runtime, runtime >= 60 {
            parts.append("\(Int(runtime / 60)) 分钟")
        }
        if let group, group.works.count > 1 {
            parts.append(group.sourceLabel)
        } else {
            parts.append(LibraryAggregation.sourceLabel(primary.sourceKind))
        }
        return parts
    }

    @ViewBuilder
    private var overview: some View {
        if hideSpoilers {
            HStack(spacing: 8) {
                Text("简介已隐藏（防剧透）")
                    .foregroundStyle(Theme.secondary)
                Button("显示") { revealSpoiler = true }
                    .buttonStyle(.link)
            }
            .font(.body)
        } else if let overview = primary.overview, !overview.isEmpty {
            ExpandableOverview(
                text: overview,
                collapsedLines: 4,
                fontSize: 13,
                lineSpacing: 3,
                resetID: primary.id + MetadataLanguage.current().identifier
            )
        }
    }

    /// What the main button plays: the episode in progress, otherwise the
    /// first one not finished yet, otherwise the first.
    private var nextEpisode: MergedLibraryEpisode? {
        let ordered = mergedEpisodes.filter { $0.seasonNumber > 0 } + mergedEpisodes.filter { $0.seasonNumber <= 0 }
        let inProgress = ordered
            .filter { progress(of: $0) > 0 && progress(of: $0) < 1 }
            .max { (records[$0.id]?.lastPlayedAt ?? .distantPast) < (records[$1.id]?.lastPlayedAt ?? .distantPast) }
        return inProgress ?? ordered.first { progress(of: $0) < 1 } ?? ordered.first
    }

    private func progress(of episode: MergedLibraryEpisode) -> Double {
        guard let record = records[episode.id] else { return 0 }
        if record.isFinished { return 1 }
        guard record.duration > 0 else { return 0 }
        // Never reads as finished: only `isFinished` decides that.
        return min(0.99, max(0, record.position / record.duration))
    }

    @ViewBuilder
    private var playControls: some View {
        if isMovie {
            if let movie = mergedEpisodes.first, !movieVersions.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        if let selectedMovieVersion {
                            model.playMergedVersion(selectedMovieVersion)
                        }
                    } label: {
                        playLabel(progress(of: movie) > 0 && progress(of: movie) < 1 ? "继续播放" : "播放")
                    }
                    .primaryActionStyle()
                    if movieVersions.count > 1 {
                        Picker("版本", selection: Binding(
                            get: { selectedVersionID ?? movieVersions[0].id },
                            set: { selectedVersionID = $0 }
                        )) {
                            ForEach(movieVersions) { version in
                                Text(version.label).tag(version.id)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .help("选择版本")
                    } else if let label = selectedMovieVersion?.label {
                        Text(label)
                            .font(.callout)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .controlSize(.large)
            }
        } else if let next = nextEpisode, let version = next.versions.first {
            let resuming = progress(of: next) > 0 && progress(of: next) < 1
            Button {
                model.playMergedVersion(version)
            } label: {
                playLabel([resuming ? "继续播放" : "播放", next.episodeLabel].compactMap { $0 }.joined(separator: " "))
            }
            .primaryActionStyle()
            .controlSize(.large)
        }
    }

    private func playLabel(_ title: String) -> some View {
        Label(title, systemImage: "play.fill")
            .font(.headline)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { model.route = .home } label: {
                Label("返回", systemImage: "chevron.left")
            }
            .help("返回")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("编辑信息…") { showEdit = true }
                Button("合并到…") { showMerge = true }
                if let group, group.works.count > 1 || model.libraryOverrides[primary.id]?.mergeGroupID != nil {
                    Button("拆分") { model.splitWork(primary) }
                }
                if model.libraryOverrides[primary.id]?.mergeGroupID != nil {
                    Button("恢复自动合并") { model.clearGrouping(workID: primary.id) }
                }
            } label: {
                Label("更多", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help("编辑、合并与拆分")
        }
    }

    // MARK: - Episodes

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "剧集", detail: "\(visibleEpisodes.count) 集") {
                if seasonNumbers.count > 1 {
                    Picker("季", selection: Binding(
                        get: { selectedSeasonNumber ?? seasonNumbers[0] },
                        set: { selectedSeasonNumber = $0 }
                    )) {
                        ForEach(seasonNumbers, id: \.self) { number in
                            Text("第 \(number) 季").tag(number)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("选择季")
                }
            }
            LazyVStack(spacing: 2) {
                ForEach(visibleEpisodes) { episode in
                    LibraryEpisodeRow(
                        episode: episode,
                        progress: progress(of: episode),
                        hidesOverview: hideSpoilers
                    ) { model.playMergedVersion($0) }
                }
            }
            .padding(.horizontal, -12)
        }
    }

    private func load() async {
        isLoading = true
        let group = model.group(for: work) ?? LibraryGroup(
            id: work.id, key: work.mergeKey, primary: work, works: [work]
        )
        mergedEpisodes = model.mergedEpisodes(for: group)
        records = model.playbackRecords(for: mergedEpisodes)
        // Open on the season the user is in the middle of.
        selectedSeasonNumber = nextEpisode.map(\.seasonNumber).flatMap { $0 > 0 ? $0 : nil }
            ?? seasonNumbers.first
        selectedVersionID = mergedEpisodes.first?.versions.first?.id
        isLoading = false
    }
}

private struct LibraryEpisodeRow: View {
    let episode: MergedLibraryEpisode
    let progress: Double
    let hidesOverview: Bool
    let play: (MergedLibraryVersion) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                if let version = episode.versions.first { play(version) }
            } label: {
                EpisodeNumberBadge(number: episode.episodeNumber, progress: progress)
            }
            .buttonStyle(.plain)
            .help("播放")
            .accessibilityLabel("播放 \(episode.episodeLabel ?? "") \(episode.title)")

            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                MetaLine(parts: [
                    episode.episodeLabel ?? "",
                    episode.runtime >= 60 ? "\(Int(episode.runtime / 60)) 分钟" : "",
                    progress >= 1 ? "已看完" : (progress > 0 ? "已看 \(Int(progress * 100))%" : ""),
                ])
                if !hidesOverview, let overview = episode.overview, !overview.isEmpty {
                    ExpandableOverview(text: overview, collapsedLines: 2, fontSize: 12, resetID: episode.id)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if episode.versions.count > 1 {
                Menu("\(episode.versions.count) 个版本") {
                    ForEach(episode.versions) { version in
                        Button(version.label) { play(version) }
                    }
                }
                .fixedSize()
                .help("选择版本播放")
            }
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if let version = episode.versions.first { play(version) }
        }
        .cardHover(name: episode.id, row: true)
    }
}

/// Episode number that turns into a play glyph under the pointer, with a ring
/// for the watch progress.
private struct EpisodeNumberBadge: View {
    let number: Int
    let progress: Double
    @Environment(\.cardIsHovered) private var hovered

    var body: some View {
        ZStack {
            Circle().fill(hovered ? Theme.accentFill : Theme.elevated)
            if hovered {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            } else if progress >= 1 {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.accent)
            } else {
                Text("\(number)")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.text)
            }
            if progress > 0, progress < 1 {
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.5)
            }
        }
        .frame(width: 42, height: 42)
        .contentShape(Circle())
    }
}

struct LibraryEditView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let work: LibraryWork

    @State private var title: String
    @State private var year: String
    @State private var overview: String
    @State private var poster: String

    init(work: LibraryWork) {
        self.work = work
        _title = State(initialValue: work.title)
        _year = State(initialValue: work.year.map(String.init) ?? "")
        _overview = State(initialValue: work.overview ?? "")
        var posterValue = ""
        if let parsed = PosterRef.parse(work.poster), parsed.kind != "jellyfin" {
            posterValue = parsed.value
        }
        _poster = State(initialValue: posterValue)
    }

    var body: some View {
        SheetScaffold(
            title: "编辑媒体信息",
            subtitle: "仅修改本地媒体库，不改服务器或文件名。",
            systemImage: "pencil",
            width: 580
        ) {
            Form {
                TextField("标题", text: $title)
                TextField("年份", text: $year, prompt: Text("2026"))
                TextField("海报", text: $poster, prompt: Text(verbatim: "https://… 或 /Users/…/poster.jpg"))
                TextField("简介", text: $overview, axis: .vertical)
                    .lineLimit(4...8)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("恢复原始信息", role: .destructive) {
                model.clearOverride(workID: work.id)
                dismiss()
            }
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                model.setOverride(
                    workID: work.id,
                    title: title,
                    year: Int(year),
                    overview: overview,
                    poster: poster.isEmpty ? nil : poster
                )
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

struct LibraryMergeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let current: LibraryWork
    @State private var search = ""

    private var currentKey: String { model.groupKey(for: current) }

    private var candidates: [LibraryWork] {
        model.libraryWorks
            .filter { $0.kind == current.kind }
            .filter { model.groupKey(for: $0) != currentKey }
            .filter {
                search.isEmpty
                    || $0.title.localizedCaseInsensitiveContains(search)
                    || ($0.overview ?? "").localizedCaseInsensitiveContains(search)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        SheetScaffold(
            title: "合并到另一部作品",
            subtitle: "把《\(current.title)》及其来源/版本并入所选作品；不会修改文件或服务器。",
            systemImage: "arrow.triangle.merge",
            width: 540
        ) {
            TextField("搜索作品", text: $search)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            List(candidates) { candidate in
                HStack(spacing: 12) {
                    ArtworkBox(aspect: 2 / 3, cornerRadius: 5) { LibraryPoster(work: candidate) }
                        .frame(width: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.title)
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                        MetaLine(parts: [
                            candidate.year.map(String.init) ?? "",
                            candidate.kind == .movie ? "电影" : "剧集",
                            LibraryAggregation.sourceLabel(candidate.sourceKind),
                        ])
                    }
                    .lineLimit(1)
                    Spacer()
                    Button("合并") {
                        model.mergeWork(current, into: candidate)
                        dismiss()
                    }
                    .accessibilityLabel("合并到 \(candidate.title)")
                }
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
            .frame(height: 340)
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView("没有可合并的作品", systemImage: "rectangle.stack")
                }
            }
        } footer: {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }
}

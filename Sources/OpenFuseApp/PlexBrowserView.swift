import OpenFuseCore
import SwiftUI

/// One level below the source root.
private enum PlexFolder: Hashable, Sendable {
    case section(PlexSection)
    case item(PlexMetadata)

    var id: String {
        switch self {
        case .section(let section): return "section-\(section.key)"
        case .item(let item): return "item-\(item.ratingKey)"
        }
    }

    var title: String {
        switch self {
        case .section(let section): return section.title
        case .item(let item): return item.title
        }
    }

    /// Movies and episodes have a page of their own but nothing to list.
    var hasListing: Bool {
        guard case .item(let item) = self else { return true }
        return item.type == "show" || item.type == "season"
    }
}

private struct PlexListing {
    var items: [PlexMetadata] = []
    var errorText: String?
}

/// Navigation of the Plex browser. A page is pushed together with its listing,
/// so the folder on screen stays (blocked) until the next one is ready.
@MainActor
private final class PlexBrowserState: ObservableObject {
    @Published var path: [PlexFolder] = []
    @Published var sections: [PlexSection] = []
    @Published var rootError: String?
    @Published var listings: [String: PlexListing] = [:]
    @Published var load = FolderLoadState<[PlexFolder]>()

    func open(_ folder: PlexFolder) {
        guard !load.isBusy, path.last != folder else { return }
        if folder.hasListing {
            guard load.enter(path + [folder], itemID: folder.id) else { return }
            FolderAnnouncement.opening(folder.title)
        } else {
            path.append(folder)
        }
    }

    func reload() { load.supersede(with: path, kind: .reload) }

    /// Listings of the levels above are kept, so going back never loads; it only
    /// has to drop whatever is in flight. Returns false at the root.
    func back() -> Bool {
        let step = load.backStep(current: path)
        load.cancel()
        if step == .cancel {
            FolderAnnouncement.cancelled()
            return true
        }
        guard !path.isEmpty else { return false }
        path.removeLast()
        return true
    }

    var backLabel: String {
        if load.request?.kind == .enter { return "取消打开" }
        return path.isEmpty ? "关闭来源" : "返回上一级"
    }

    func run(_ generation: Int, client: PlexClient?) async {
        guard let request = load.request, request.id == generation else { return }
        var listing = PlexListing()
        var loadedSections: [PlexSection] = []
        do {
            guard let client else { throw PlexBrowserError.missingToken }
            switch request.target.last {
            case nil: loadedSections = try await client.sections()
            case .section(let section): listing.items = try await client.items(sectionKey: section.key)
            case .item(let item): listing.items = try await client.children(ratingKey: item.ratingKey)
            }
        } catch {
            listing.errorText = error.localizedDescription
        }
        guard load.finish(generation) != nil, !Task.isCancelled else { return }
        if let folder = request.target.last {
            listings[folder.id] = listing
        } else {
            sections = loadedSections
            rootError = listing.errorText
        }
        path = request.target
        if let errorText = listing.errorText {
            FolderAnnouncement.failed("无法读取目录，\(errorText)")
        } else if request.kind != .reload, let folder = request.target.last {
            FolderAnnouncement.opened(folder.title, count: listing.items.count)
        }
    }
}

private enum PlexBrowserError: LocalizedError {
    case missingToken
    var errorDescription: String? { "缺少 Plex token" }
}

struct PlexBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource

    @StateObject private var state = PlexBrowserState()

    private let columns = [GridItem(.adaptive(minimum: 210, maximum: 260), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        NavigationStack(path: $state.path) {
            PlexPage(loading: state.load.request?.kind == .reload, errorText: state.rootError, onRetry: state.reload) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(state.sections) { section in
                        PlexFolderButton(state: state, folder: .section(section)) { isLoading in
                            PlexSectionCard(section: section, isLoading: isLoading)
                        }
                    }
                }
            }
            .navigationTitle(source.name)
            .toolbar { backButton }
            .navigationDestination(for: PlexFolder.self) { folder in
                Group {
                    switch folder {
                    case .section(let section):
                        PlexSectionView(source: source, section: section, state: state)
                    case .item(let item):
                        PlexMetadataView(source: source, metadata: item, state: state)
                    }
                }
                .environmentObject(model)
                // Same button as the other browsers: while a folder is being
                // opened it cancels instead of leaving the page.
                .navigationBarBackButtonHidden(true)
                .toolbar { backButton }
            }
        }
        .onAppear {
            if state.sections.isEmpty { state.reload() }
        }
        .onChange(of: state.path) { _, _ in
            // Popped by the system while a folder was loading: its listing must
            // not push a page on top of the one the user went back to.
            state.load.cancel()
        }
        .task(id: state.load.generation) { [generation = state.load.generation] in
            let isRoot = state.load.request?.target.isEmpty == true
            await state.run(generation, client: model.plexClient(for: source))
            if isRoot { openRequestedFolder() }
        }
    }

    private var backButton: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                if !state.back() { model.route = .home }
            } label: {
                Label(state.backLabel, systemImage: "chevron.left")
            }
            .help(state.backLabel)
        }
    }

    /// Acceptance hook (`OPENFUSE_PLEX_SECTION`, `OPENFUSE_PLEX_ITEM`).
    private func openRequestedFolder() {
        let environment = ProcessInfo.processInfo.environment
        guard let key = environment["OPENFUSE_PLEX_SECTION"],
              let section = state.sections.first(where: { $0.key == key }) else { return }
        state.open(.section(section))
        guard let itemKey = environment["OPENFUSE_PLEX_ITEM"] else { return }
        Task {
            while state.load.isBusy { try? await Task.sleep(nanoseconds: 50_000_000) }
            if let item = state.listings[PlexFolder.section(section).id]?.items.first(where: { $0.ratingKey == itemKey }) {
                state.open(.item(item))
            }
        }
    }
}

private struct PlexFolderButton<Card: View>: View {
    @ObservedObject var state: PlexBrowserState
    let folder: PlexFolder
    /// Gets whether this folder is the one being opened.
    @ViewBuilder var card: (Bool) -> Card

    var body: some View {
        let isLoading = state.load.isLoading(folder.id)
        Button { state.open(folder) } label: { card(isLoading) }
            .buttonStyle(.plain)
            .folderBlocked(state.load.isBusy, isLoading: isLoading)
            .cardHover(name: folder.title)
    }
}

private struct PlexSectionCard: View {
    let section: PlexSection
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkBox(aspect: 16 / 9) {
                ArtworkPlaceholder(systemImage: section.type == "movie" ? "film.stack" : "tv")
            }
            .folderProgress(isLoading)
            PlexCaption(title: section.title, detail: section.type == "movie" ? "电影库" : "电视剧库")
        }
    }
}

private struct PlexCaption: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(Theme.text)
            Text(detail).font(.callout).foregroundStyle(Theme.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, 2)
        .help(title)
    }
}

/// Scrolling page with the shared inset, loading and error states.
private struct PlexPage<Content: View>: View {
    let loading: Bool
    let errorText: String?
    var onRetry: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let errorText {
                    HStack(spacing: 10) {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                        Button("重试", action: onRetry)
                            .secondaryActionStyle()
                            .disabled(loading)
                    }
                }
                content()
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.pageInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
    }
}

private struct PlexSectionView: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource
    let section: PlexSection
    @ObservedObject var state: PlexBrowserState

    private var listing: PlexListing { state.listings[PlexFolder.section(section).id] ?? PlexListing() }

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterMinimum, maximum: Metrics.posterMaximum), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        PlexPage(loading: state.load.request?.kind == .reload, errorText: listing.errorText, onRetry: state.reload) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(listing.items) { item in
                    PlexFolderButton(state: state, folder: .item(item)) { isLoading in
                        VStack(alignment: .leading, spacing: 8) {
                            PlexThumb(source: source, item: item)
                                .folderProgress(isLoading)
                            PlexCaption(title: item.title, detail: item.year.map(String.init) ?? " ")
                        }
                    }
                }
            }
        }
        .navigationTitle(section.title)
        .navigationSubtitle(source.name)
    }
}

private struct PlexMetadataView: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource
    let metadata: PlexMetadata
    @ObservedObject var state: PlexBrowserState

    private var listing: PlexListing { state.listings[PlexFolder.item(metadata).id] ?? PlexListing() }
    private var children: [PlexMetadata] { listing.items }

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterMinimum, maximum: Metrics.posterMaximum), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        PlexPage(loading: state.load.request?.kind == .reload, errorText: listing.errorText, onRetry: state.reload) {
            HStack(alignment: .bottom, spacing: 30) {
                PlexThumb(source: source, item: metadata, cornerRadius: 14)
                    .frame(width: 210)
                    .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
                VStack(alignment: .leading, spacing: 12) {
                    Text(metadata.title)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .textSelection(.enabled)
                    MetaLine(parts: [metadata.episodeLabel ?? "", metadata.year.map(String.init) ?? ""])
                    if isPlayable {
                        Button {
                            Task { await model.openPlexMetadata(metadata, source: source) }
                        } label: {
                            Label("播放", systemImage: "play.fill")
                                .font(.headline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 2)
                        }
                        .primaryActionStyle()
                        .controlSize(.large)
                    }
                    if let summary = metadata.summary, !summary.isEmpty {
                        ExpandableOverview(
                            text: summary,
                            collapsedLines: 4,
                            fontSize: 13,
                            lineSpacing: 3,
                            resetID: metadata.ratingKey
                        )
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                Spacer(minLength: 0)
            }
            if let media = metadata.media, !media.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "版本与音轨")
                    ForEach(media.indices, id: \.self) { index in
                        versionRow(media[index], index: index)
                    }
                }
            }
            if !children.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeader(title: metadata.type == "show" ? "季" : "集", detail: "\(children.count)")
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                        ForEach(children) { child in
                            PlexFolderButton(state: state, folder: .item(child)) { isLoading in
                                childCard(child, isLoading: isLoading)
                            }
                        }
                    }
                }
            }
        }
        .background {
            AmbientBackdrop(url: model.plexPosterURL(sourceID: source.id, itemID: metadata.ratingKey))
        }
        .navigationTitle(metadata.title)
        .task { await autoplayIfRequested() }
    }

    private func versionRow(_ media: PlexMedia, index: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(versionTitle(media, index: index))
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                let audio = audioStreams(media)
                if !audio.isEmpty {
                    Text(audio.map { stream in
                        let name = stream.displayTitle ?? stream.codec ?? "音频"
                        let channels = stream.channels.map { " · \($0)ch" } ?? ""
                        return name + channels
                    }.joined(separator: " / "))
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Button("播放此版本") {
                Task { await model.openPlexMedia(metadata, source: source, mediaIndex: index) }
            }
            .secondaryActionStyle()
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .artworkEdge(cornerRadius: 14)
    }

    private func childCard(_ child: PlexMetadata, isLoading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if child.type == "episode" {
                ArtworkBox(aspect: 16 / 9) {
                    ZStack {
                        Theme.elevated
                        Text(child.index.map(String.init) ?? "集")
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.secondary)
                    }
                }
            } else {
                PlexThumb(source: source, item: child)
                    .folderProgress(isLoading)
            }
            PlexCaption(title: child.title, detail: child.episodeLabel ?? " ")
        }
    }

    private var isPlayable: Bool {
        metadata.type == "movie" || metadata.type == "episode"
    }

    /// Acceptance hook (`OPENFUSE_PLEX_AUTOPLAY=1`).
    private func autoplayIfRequested() async {
        guard isPlayable, ProcessInfo.processInfo.environment["OPENFUSE_PLEX_AUTOPLAY"] == "1" else { return }
        await model.openPlexMetadata(metadata, source: source)
    }

    private func versionTitle(_ media: PlexMedia, index: Int) -> String {
        let resolution = media.videoResolution.map { $0.lowercased() == "4k" ? "2160p" : "\($0)p" }
        let container = media.container?.uppercased()
        return [resolution, container].compactMap { $0 }.joined(separator: " · ").isEmpty
            ? "版本 \(index + 1)"
            : [resolution, container].compactMap { $0 }.joined(separator: " · ")
    }

    private func audioStreams(_ media: PlexMedia) -> [PlexStream] {
        (media.parts ?? []).flatMap { $0.streams ?? [] }.filter { $0.streamType == 2 }
    }
}

private struct PlexThumb: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource
    let item: PlexMetadata
    var cornerRadius: CGFloat = Metrics.cardRadius

    var body: some View {
        ArtworkBox(aspect: 2 / 3, cornerRadius: cornerRadius) {
            RemoteImage(url: model.plexPosterURL(sourceID: source.id, itemID: item.ratingKey), maxPixelSize: 512) {
                ArtworkPlaceholder(systemImage: "film")
            }
        }
    }
}

private extension PlexMetadata {
    var episodeLabel: String? {
        guard let index, index > 0 else { return nil }
        if let parentIndex { return String(format: "S%02dE%02d", parentIndex, index) }
        return String(format: "E%02d", index)
    }
}

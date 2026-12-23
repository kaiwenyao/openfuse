import OpenFuseCore
import SwiftUI

struct PlexBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource

    @State private var path = NavigationPath()
    @State private var sections: [PlexSection] = []
    @State private var isLoading = false
    @State private var errorText: String?

    private let columns = [GridItem(.adaptive(minimum: 210, maximum: 260), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        NavigationStack(path: $path) {
            PlexPage(loading: isLoading, errorText: errorText) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                    ForEach(sections) { section in
                        NavigationLink(value: section) {
                            PlexSectionCard(section: section)
                        }
                        .buttonStyle(.plain)
                        .cardHover(name: section.title)
                    }
                }
            }
            .navigationTitle(source.name)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { model.route = .home } label: {
                        Label("关闭来源", systemImage: "chevron.left")
                    }
                    .help("关闭来源")
                }
            }
            .navigationDestination(for: PlexSection.self) { section in
                PlexSectionView(source: source, section: section)
                    .environmentObject(model)
            }
            .navigationDestination(for: PlexMetadata.self) { metadata in
                PlexMetadataView(source: source, metadata: metadata)
                    .environmentObject(model)
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard sections.isEmpty else { return }
        guard let client = model.plexClient(for: source) else {
            errorText = "缺少 Plex token"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            sections = try await client.sections()
            let environment = ProcessInfo.processInfo.environment
            let section = environment["OPENFUSE_PLEX_SECTION"]
                .flatMap { key in sections.first(where: { $0.key == key }) }
            if let section {
                path.append(section)
                if let itemKey = environment["OPENFUSE_PLEX_ITEM"] {
                    let items = try await client.items(sectionKey: section.key)
                    if let item = items.first(where: { $0.ratingKey == itemKey }) {
                        path.append(item)
                    }
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct PlexSectionCard: View {
    let section: PlexSection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkBox(aspect: 16 / 9) {
                ArtworkPlaceholder(systemImage: section.type == "movie" ? "film.stack" : "tv")
            }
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
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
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

    @State private var items: [PlexMetadata] = []
    @State private var loading = true
    @State private var errorText: String?

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterMinimum, maximum: Metrics.posterMaximum), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        PlexPage(loading: loading, errorText: errorText) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(items) { item in
                    NavigationLink(value: item) {
                        VStack(alignment: .leading, spacing: 8) {
                            PlexThumb(source: source, item: item)
                            PlexCaption(title: item.title, detail: item.year.map(String.init) ?? " ")
                        }
                    }
                    .buttonStyle(.plain)
                    .cardHover(name: item.title)
                }
            }
        }
        .navigationTitle(section.title)
        .navigationSubtitle(source.name)
        .task { await load() }
    }

    private func load() async {
        guard items.isEmpty else { loading = false; return }
        guard let client = model.plexClient(for: source) else { errorText = "缺少 Plex token"; loading = false; return }
        do {
            items = try await client.items(sectionKey: section.key)
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

private struct PlexMetadataView: View {
    @EnvironmentObject private var model: AppModel
    let source: PlexSource
    let metadata: PlexMetadata

    @State private var children: [PlexMetadata] = []
    @State private var loading = true
    @State private var errorText: String?

    private let columns = [GridItem(.adaptive(minimum: Metrics.posterMinimum, maximum: Metrics.posterMaximum), spacing: Metrics.posterSpacing, alignment: .top)]

    var body: some View {
        PlexPage(loading: loading, errorText: errorText) {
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
                            NavigationLink(value: child) { childCard(child) }
                                .buttonStyle(.plain)
                                .cardHover(name: child.title)
                        }
                    }
                }
            }
        }
        .background {
            AmbientBackdrop(url: model.plexPosterURL(sourceID: source.id, itemID: metadata.ratingKey))
        }
        .navigationTitle(metadata.title)
        .task { await load() }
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

    private func childCard(_ child: PlexMetadata) -> some View {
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
            }
            PlexCaption(title: child.title, detail: child.episodeLabel ?? " ")
        }
    }

    private var isPlayable: Bool {
        metadata.type == "movie" || metadata.type == "episode"
    }

    private func load() async {
        guard metadata.type == "show" || metadata.type == "season" else {
            loading = false
            if isPlayable,
               ProcessInfo.processInfo.environment["OPENFUSE_PLEX_AUTOPLAY"] == "1" {
                await model.openPlexMetadata(metadata, source: source)
            }
            return
        }
        guard children.isEmpty else { loading = false; return }
        guard let client = model.plexClient(for: source) else { errorText = "缺少 Plex token"; loading = false; return }
        do {
            children = try await client.children(ratingKey: metadata.ratingKey)
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
        if isPlayable,
           ProcessInfo.processInfo.environment["OPENFUSE_PLEX_AUTOPLAY"] == "1" {
            await model.openPlexMetadata(metadata, source: source)
        }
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

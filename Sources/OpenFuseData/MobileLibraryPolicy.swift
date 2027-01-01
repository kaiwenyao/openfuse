import Foundation

public enum MobileWatchState: String, CaseIterable, Sendable {
    case unwatched, inProgress, watched
}

/// Pure library and playback decisions shared by the iOS screens and unit tests.
public enum MobileLibraryPolicy {
    public static func groups(
        works: [LibraryWork],
        overrides: [String: LibraryOverride],
        metadata: [String: LibraryItemMetadata] = [:]
    ) -> [LibraryGroup] {
        let resolved = works.map { work -> LibraryWork in
            let localized = metadata[work.id].map(work.applying) ?? work
            return overrides[work.id]?.apply(to: localized) ?? localized
        }
        let grouped = Dictionary(grouping: resolved) { overrides[$0.id]?.mergeGroupID ?? $0.mergeKey }
        return grouped.map { key, values in
            let sorted = values.sorted { lhs, rhs in
                let left = rank(lhs.sourceKind), right = rank(rhs.sourceKind)
                if left != right { return left > right }
                if lhs.episodeCount != rhs.episodeCount { return lhs.episodeCount > rhs.episodeCount }
                return lhs.id < rhs.id
            }
            return LibraryGroup(id: sorted[0].id, key: key, primary: sorted[0], works: sorted)
        }.sorted { $0.primary.sortTitle.localizedStandardCompare($1.primary.sortTitle) == .orderedAscending }
    }

    public static func requiresMPV(
        url: URL,
        sidecarSubtitles: [SubtitleTrack] = [],
        preferredEngine: String = "auto"
    ) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" { return false }
        if preferredEngine == "mpv" { return true }
        if preferredEngine == "avplayer" { return false }
        if !["mp4", "m4v", "mov"].contains(ext) { return true }
        // External ASS/SSA styling is only rendered faithfully by libass.
        return sidecarSubtitles.contains { $0.format == .ass || $0.format == .ssa }
    }

    public static func watchState(records: [PlaybackRecord?]) -> MobileWatchState {
        let present = records.compactMap { $0 }
        if present.isEmpty { return .unwatched }
        if present.allSatisfy(\.isFinished) { return .watched }
        if present.contains(where: { $0.isFinished || $0.position >= ResumePolicy.minimumResumePosition }) {
            return .inProgress
        }
        return .unwatched
    }

    public static func resolutionHeight(_ values: [String?]) -> Int? {
        let heights = values.compactMap { value -> Int? in
            guard let value else { return nil }
            let upper = value.uppercased()
            if upper.contains("4K") || upper.contains("2160") { return 2160 }
            if let range = value.range(of: #"(\d{3,4})[pP]"#, options: .regularExpression) {
                return Int(value[range].dropLast())
            }
            return Int(value.filter(\.isNumber))
        }
        return heights.max()
    }

    private static func rank(_ kind: String) -> Int {
        switch kind {
        case "jellyfin", "emby": return 3
        case "local", "smb": return 2
        case "webdav": return 1
        default: return 0
        }
    }
}

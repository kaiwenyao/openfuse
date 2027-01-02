import Foundation

public struct BrowserSearchOutcome: Equatable, Sendable {
    public var entries: [RemoteEntry]
    public var searchedDirectories: Int
    public var failedDirectories: Int
    public var isTruncated: Bool

    public init(
        entries: [RemoteEntry],
        searchedDirectories: Int,
        failedDirectories: Int = 0,
        isTruncated: Bool = false
    ) {
        self.entries = entries
        self.searchedDirectories = searchedDirectories
        self.failedDirectories = failedDirectories
        self.isTruncated = isTruncated
    }
}

/// Recursive filename/folder search for on-demand WebDAV browsing. Uses
/// breadth-first Depth-1 listings for compatibility with servers that reject
/// `Depth: infinity`, and tolerates individual unreadable subdirectories.
public enum BrowserSearch {
    private struct DirectoryBatch: Sendable {
        var path: String
        var depth: Int
        var entries: [RemoteEntry]?
        var failed: Bool
    }

    /// Value-type accumulator, mutated only by the caller task after each batch.
    private struct Accumulator {
        let root: String
        let tokens: [String]
        let maxDepth: Int
        let maxDirectories: Int
        let maxResults: Int
        var visited: Set<String>
        var resultPaths: Set<String> = []
        var results: [RemoteEntry] = []
        var queue: [(path: String, depth: Int)] = []
        var hitResultLimit = false

        init(root: String, tokens: [String], maxDepth: Int, maxDirectories: Int, maxResults: Int) {
            self.root = root
            self.tokens = tokens
            self.maxDepth = maxDepth
            self.maxDirectories = maxDirectories
            self.maxResults = maxResults
            self.visited = [root]
        }

        mutating func absorb(_ listing: [RemoteEntry], depth: Int) {
            for entry in listing.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                let path = normalizePath(entry.path)
                guard path != root, root.isEmpty || path.hasPrefix(root + "/") else { continue }
                if entry.isDirectory {
                    let name = entry.folderDisplayName
                    if !name.hasPrefix("."), !["@eaDir", "#recycle", "$RECYCLE.BIN"].contains(name),
                       depth < maxDepth, !visited.contains(path), visited.count < maxDirectories {
                        visited.insert(path)
                        queue.append((path, depth + 1))
                    }
                }
                if entry.isDirectory || entry.isPlayableVideo,
                   BrowserSearch.matches(entry: entry, tokens: tokens, root: root),
                   !resultPaths.contains(path) {
                    if results.count < maxResults {
                        resultPaths.insert(path)
                        results.append(entry)
                    } else {
                        hitResultLimit = true
                    }
                }
            }
        }
    }

    public static func matches(entry: RemoteEntry, query: String, rootPath: String = "") -> Bool {
        let tokens = normalizedTokens(query)
        guard !tokens.isEmpty else { return false }
        return matches(entry: entry, tokens: tokens, root: normalizePath(rootPath))
    }

    public static func search(
        rootPath: String,
        query: String,
        initialEntries: [RemoteEntry]? = nil,
        maxDepth: Int = 8,
        maxDirectories: Int = 300,
        maxResults: Int = 200,
        concurrency: Int = 6,
        list: @escaping @Sendable (String) async throws -> [RemoteEntry]
    ) async throws -> BrowserSearchOutcome {
        let tokens = normalizedTokens(query)
        guard !tokens.isEmpty, maxResults > 0, maxDirectories > 0 else {
            return BrowserSearchOutcome(entries: [], searchedDirectories: 0)
        }
        let root = normalizePath(rootPath)
        var accumulator = Accumulator(
            root: root, tokens: tokens, maxDepth: maxDepth,
            maxDirectories: maxDirectories, maxResults: maxResults
        )
        var failedDirectories = 0
        var searchedDirectories = 0

        let rootListing: [RemoteEntry]
        if let initialEntries {
            rootListing = initialEntries
        } else {
            rootListing = try await list(root)
            try Task.checkCancellation()
        }
        searchedDirectories = 1
        accumulator.absorb(rootListing, depth: 0)

        while !accumulator.queue.isEmpty, !accumulator.hitResultLimit {
            try Task.checkCancellation()
            let batch = Array(accumulator.queue.prefix(max(1, concurrency)))
            accumulator.queue.removeFirst(batch.count)

            let listings: [DirectoryBatch] = await withTaskGroup(of: DirectoryBatch.self) { group in
                for item in batch {
                    group.addTask {
                        do {
                            return DirectoryBatch(path: item.path, depth: item.depth, entries: try await list(item.path), failed: false)
                        } catch {
                            return DirectoryBatch(path: item.path, depth: item.depth, entries: nil, failed: true)
                        }
                    }
                }
                var values: [DirectoryBatch] = []
                for await value in group { values.append(value) }
                return values
            }
            try Task.checkCancellation()

            for item in listings.sorted(by: { $0.path < $1.path }) {
                if item.failed {
                    failedDirectories += 1
                } else {
                    searchedDirectories += 1
                    accumulator.absorb(item.entries ?? [], depth: item.depth)
                }
            }
        }

        return BrowserSearchOutcome(
            entries: accumulator.results,
            searchedDirectories: searchedDirectories,
            failedDirectories: failedDirectories,
            isTruncated: accumulator.hitResultLimit || !accumulator.queue.isEmpty
        )
    }

    private static func normalizePath(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    private static func normalizedTokens(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
    }

    private static func matches(entry: RemoteEntry, tokens: [String], root: String) -> Bool {
        guard entry.isDirectory || entry.isPlayableVideo else { return false }
        let path = normalizePath(entry.path)
        guard path != root, root.isEmpty || path.hasPrefix(root + "/") else { return false }
        let relative = root.isEmpty ? path : String(path.dropFirst(root.count + 1))
        let title = entry.isDirectory ? entry.folderDisplayName : entry.baseName
        let foldedTitle = fold(title)
        if tokens.allSatisfy({ foldedTitle.contains($0) }) { return true }
        // A second token can pin a season/episode inside a matching show folder
        // ("三体 E02"); a lone show name should return the folder, not every file.
        guard tokens.count > 1 else { return false }
        let haystack = fold(title + "\n" + relative)
        return tokens.allSatisfy { haystack.contains($0) }
    }
}

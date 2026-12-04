import Foundation

/// Which WebDAV rows belong on screen. Directories and videos always stay;
/// sidecars such as `.nfo`, posters and subtitles stay hidden until the user
/// asks for them. Episode matching still sees the full listing.
public enum BrowserEntryVisibility {
    public static func visible(_ entries: [RemoteEntry], showOtherFiles: Bool) -> [RemoteEntry] {
        guard !showOtherFiles else { return entries }
        return entries.filter { $0.isDirectory || $0.isPlayableVideo }
    }

    /// Copy for a directory whose grid has nothing to show.
    public static func emptyMessage(visibleCount: Int, totalCount: Int) -> String {
        if visibleCount == 0, totalCount > 0 {
            return "只有字幕、图片等非媒体文件"
        }
        return "这个目录是空的"
    }
}

import Foundation

/// Whether the videos of one folder are named only by their position in a show
/// ("01.mp4", "第3集.mp4", "EP03.mkv"), as cloud drives often have them. Such a
/// name means nothing alone: "300.mkv" is a film. The other files and the name
/// of the folder decide, so everything that shows, looks up or orders these
/// files asks here and gets the same answer.
public struct BareEpisodeNames: Equatable, Sendable {
    /// "第3集", "EP03": cannot be the title of a film.
    var acceptsSpelled = false
    /// "01": only as part of a series of numbers.
    var acceptsDigits = false

    public static let none = BareEpisodeNames(acceptsSpelled: false, acceptsDigits: false)
    /// For a file that is already known to be an episode.
    public static let all = BareEpisodeNames(acceptsSpelled: true, acceptsDigits: true)

    private init(acceptsSpelled: Bool, acceptsDigits: Bool) {
        self.acceptsSpelled = acceptsSpelled
        self.acceptsDigits = acceptsDigits
    }

    /// - Parameters:
    ///   - fileNames: everything in the folder; only videos count.
    ///   - folder: path below the source root. Empty for the root itself.
    public init(fileNames: [String], folder: String) {
        let videos = fileNames.filter(Self.isVideo)
        let bare = videos.filter { Self.position($0) != nil }.count
        // Files that name season and episode themselves do not speak against it.
        let films = videos.filter {
            Self.position($0) == nil && VideoNaming.parse(fileName: $0, parentFolder: "").episode == nil
        }.count
        self = bare >= max(films, 2) && Self.canNameShow(folder)
            ? Self.positions(fileNames: videos, folder: folder) : .none
    }

    /// The names that count something, whether or not the folder names a show.
    static func positions(fileNames: [String], folder: String) -> BareEpisodeNames {
        var spelled = Set<Int>()
        var digits = Set<Int>()
        var isPadded = false
        var hasFourDigits = false
        for position in fileNames.filter(isVideo).compactMap(position) {
            hasFourDigits = hasFourDigits || position.hasFourDigits
            if position.isSpelled { spelled.insert(position.number) } else { digits.insert(position.number) }
            isPadded = isPadded || position.isPadded
        }
        let numbers = spelled.union(digits)
        let isSeason = VideoNaming.seasonNumber(fromFolder: (folder as NSString).lastPathComponent) != nil
        // "0501", "0502": home videos named by date.
        let areDates = !isSeason && hasFourDigits && (numbers.min() ?? 0) >= 100
        let acceptsDigits = !digits.isEmpty && !areDates
            && isSeries(numbers, hinted: isPadded || !spelled.isEmpty, inSeasonFolder: isSeason)
        return BareEpisodeNames(
            acceptsSpelled: spelled.count > 1 || (acceptsDigits && !spelled.isEmpty), acceptsDigits: acceptsDigits
        )
    }

    /// The episode this file name stands for in its folder.
    func episode(in fileName: String) -> (number: Int, title: String?)? {
        guard acceptsSpelled || acceptsDigits, let position = Self.position(fileName),
              position.isSpelled ? acceptsSpelled : acceptsDigits else { return nil }
        return (position.number, position.title)
    }

    // MARK: - Names

    private struct Position {
        var number: Int
        var title: String?
        var isSpelled: Bool
        var isPadded = false
        var hasFourDigits = false
    }

    private static func isVideo(_ name: String) -> Bool {
        VideoNaming.videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static let quality = try! NSRegularExpression(
        pattern: #"(?i)[\[【(（][^\]】)）]*[\]】)）]|[\s._-]+(?:2160p|1080p|720p|576p|480p|4k|uhd|hd|bluray|blu-ray|web-?dl|webrip|remux|x26[45]|h\.?26[45]|hevc|av1|aac|dts|hdr)(?![a-z0-9]).*$"#
    )
    private static let leadingQuality = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:2160p|1080p|720p|576p|480p|4k|uhd|hd|bluray|blu-ray|web-?dl|webrip|remux|x26[45]|hevc|hdr)(?![a-z0-9])[\s._-]*)+"#
    )
    private static let onlySeason = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:season|s)[\s._-]*\d+|第\s*[\d０-９一二三四五六七八九十]+\s*季)$"#
    )
    private static let chinese = try! NSRegularExpression(pattern: #"^第\s*(\d{1,4}|[一二三四五六七八九十]{1,3})\s*[集话話期回](.*)$"#)
    private static let latin = try! NSRegularExpression(pattern: #"(?i)^(?:ep?|episode)[\s._-]*(\d{1,4})$"#)

    private static let separators = CharacterSet(charactersIn: " ._-–—:")
    private static let episodeCount = try! NSRegularExpression(pattern: #"[\s._-]*(?:全\s*\d+\s*[集话話回]|\d+\s*[集话話回]全|全集|完结).*$"#)

    /// Without brackets, quality tags and "全39集".
    static func withoutLabels(_ name: String) -> String {
        remove(episodeCount, from: remove(quality, from: remove(leadingQuality, from: name)))
    }

    private static func remove(_ labels: NSRegularExpression, from text: String) -> String {
        labels.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            .trimmingCharacters(in: separators)
    }

    private static func position(_ fileName: String) -> Position? {
        var base = (fileName as NSString).deletingPathExtension
        // Only the digits: a Japanese title keeps its full-width letters.
        base = String(String.UnicodeScalarView(base.unicodeScalars.map { scalar in
            (0xFF10...0xFF19).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value - 0xFF10 + 48)) : scalar
        }))
        base = remove(quality, from: remove(leadingQuality, from: base))
        let range = NSRange(base.startIndex..., in: base)
        if let match = chinese.firstMatch(in: base, range: range),
           let digits = Range(match.range(at: 1), in: base), let rest = Range(match.range(at: 2), in: base),
           let number = Int(base[digits]) ?? value(ofNumeral: String(base[digits])), number > 0 {
            let title = String(base[rest]).trimmingCharacters(in: separators)
            return Position(number: number, title: title.isEmpty ? nil : title, isSpelled: true)
        }
        if let match = latin.firstMatch(in: base, range: range),
           let digits = Range(match.range(at: 1), in: base), let number = Int(base[digits]), number > 0 {
            return Position(number: number, isSpelled: true)
        }
        // A year is a film or a date, never an episode, and "9 (2009)" is a film.
        guard VideoNaming.year(in: fileName) == nil, (1...4).contains(base.utf8.count), base.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(base), number > 0, !(1900...2099).contains(number) else { return nil }
        return Position(number: number, isSpelled: false, isPadded: base.hasPrefix("0"), hasFourDigits: base.count == 4)
    }

    /// 一 … 九十九.
    static func value(ofNumeral text: String) -> Int? {
        let ones = Array("一二三四五六七八九")
        let parts = text.split(separator: "十", omittingEmptySubsequences: false)
        func one(_ part: Substring, empty: Int) -> Int? {
            if part.isEmpty { return empty }
            return part.count == 1 ? ones.firstIndex(of: part.first!).map { $0 + 1 } : nil
        }
        switch parts.count {
        case 1: return one(parts[0], empty: 0)
        case 2:
            guard let tens = one(parts[0], empty: 1), let rest = one(parts[1], empty: 0) else { return nil }
            return tens * 10 + rest
        default: return nil
        }
    }

    // MARK: - Folder

    /// Films with numbers for titles are few and far apart (9, 21, 300);
    /// episodes follow each other. Some may be missing.
    private static func isSeries(_ numbers: Set<Int>, hinted: Bool, inSeasonFolder: Bool) -> Bool {
        guard numbers.count > 1, let first = numbers.min(), let last = numbers.max() else { return false }
        let density = Double(numbers.count) / Double(last - first + 1)
        if hinted { return density >= 0.25 }
        return density >= 0.6 && (first == 1 || numbers.count > 2 || inSeasonFolder)
    }

    /// Folders that say where files came from or what kind they are. Compared
    /// without digits and punctuation, so "Movies 2" and "电影-2023" count too.
    private static let genericNames: Set<String> = [
        "下载", "我的下载", "下载文件", "电影", "影片", "电影合集", "视频", "我的视频", "影视", "影音", "影视资源", "媒体", "媒体库",
        "电视", "电视剧", "剧集", "连续剧", "国产剧", "美剧", "英剧", "韩剧", "日剧", "港剧", "台剧", "泰剧", "短剧",
        "动漫", "动画", "动画片", "番剧", "综艺", "纪录片", "合集", "其他", "其它", "资源", "我的资源", "我的文件", "文件",
        "来自分享", "分享", "转存", "云盘", "网盘", "百度网盘", "阿里云盘", "夸克网盘", "桌面", "文稿", "新建文件夹", "未命名文件夹",
        "正片", "花絮", "特典", "番外", "预告", "预告片", "录像", "录屏", "相册", "照片", "已看", "未看", "临时",
        "download", "downloads", "movie", "movies", "film", "films", "video", "videos", "media", "tv", "tvshow",
        "tvshows", "tvseries", "series", "show", "shows", "anime", "documentary", "documentaries", "desktop",
        "documents", "newfolder", "untitledfolder", "other", "others", "misc", "temp", "tmp", "nas", "public", "share",
        "shared", "home", "dcim", "camera", "photos", "recordings", "specials", "special", "sp", "ova", "extras",
        "extra", "bonus", "trailers", "sample", "samples", "disc", "disk", "cd", "dvd", "bluray", "bdmv", "stream",
        "part", "pt", "vol", "volume", "chapter", "season", "s", "ep", "episode", "episodes", "p", "k", "uhd", "hd", "hdr", "kuhd", "khdr",
    ]

    /// "第一部", "上", "国语中字": which part or version this is, not of what.
    /// Two shows with such a folder each would become one.
    private static let partOrVersion = try! NSRegularExpression(pattern:
        #"^(?:第\s*[\d一二三四五六七八九十百]+\s*[季部章卷辑輯篇集回期]|[上中下前后後][部集篇卷季]?|(?:[国國粤粵英日韩韓中双雙原][语語文英字]|中英|字幕|配音|[中双雙无無内內外]?[字挂掛嵌]|版|[高超蓝藍标標]清|高码率|高碼率|原声|原聲|[\s._&+-])+)$"#)

    private static func canNameShow(_ folder: String) -> Bool {
        let name = VideoNaming.showName(parentFolder: folder)
        let title = withoutLabels(name)
        guard VideoNaming.seasonNumber(fromFolder: name) == nil, !MediaNameParser.clean(title).isEmpty,
              partOrVersion.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) == nil
        else { return false }
        return !isGeneric(title)
    }

    static func isGeneric(_ name: String) -> Bool {
        let letters = String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter(CharacterSet.letters.contains)))
        return letters.isEmpty || genericNames.contains(letters)
    }

    static func isOnlySeason(_ folder: String) -> Bool {
        let name = withoutLabels(folder)
        return onlySeason.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
}

extension BareEpisodeNames {
    /// The library title of every folder that holds bare names, by folder.
    ///
    /// The library joins equal titles, and an unknown label ("甲剧/珍藏" and
    /// "乙剧/珍藏") must not make two shows one: with both claiming the same
    /// episode, the wrong video would play. The later folder then adds the name
    /// of the one above it.
    static func showTitles(_ folders: [String: (names: BareEpisodeNames, files: [String])]) -> [String: String] {
        var shows: [String: [String]] = [:]
        for folder in folders.keys where folders[folder]?.names != BareEpisodeNames.none {
            let isSeason = VideoNaming.seasonNumber(fromFolder: (folder as NSString).lastPathComponent) != nil
            shows[isSeason ? (folder as NSString).deletingLastPathComponent : folder, default: []].append(folder)
        }
        var claimed: [String: Set<String>] = [:]
        var titles: [String: String] = [:]
        for (show, seasons) in shows.sorted(by: { $0.key < $1.key }) {
            var episodes = Set<String>()
            for folder in seasons {
                guard let (names, files) = folders[folder] else { continue }
                let season = VideoNaming.seasonNumber(fromFolder: (folder as NSString).lastPathComponent) ?? 1
                episodes.formUnion(files.compactMap { names.episode(in: $0).map { "\(season)|\($0.number)" } })
            }
            var title = MediaNameParser.clean(VideoNaming.showName(parentFolder: show))
            let above = (show as NSString).deletingLastPathComponent
            if claimed[title.lowercased()]?.isDisjoint(with: episodes) == false, canNameShow(above) {
                title = MediaNameParser.clean(VideoNaming.showName(parentFolder: above)) + " " + title
            }
            claimed[title.lowercased(), default: []].formUnion(episodes)
            for folder in seasons { titles[folder] = title }
        }
        return titles
    }

    /// For a local file, whose folder is known by its full path: the part below
    /// the library root it belongs to, as the scan of that root sees it.
    static func local(fileNames: [String], folder: String, roots: [String]) -> BareEpisodeNames {
        let root = roots.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { folder == $0 || folder.hasPrefix($0 + "/") }
            .max { $0.count < $1.count }
        return BareEpisodeNames(fileNames: fileNames, folder: root.map { String(folder.dropFirst($0.count)) } ?? folder)
    }
}

extension VideoNaming {
    /// The videos of one folder, each read with the others in view.
    static func parse(_ videos: [RemoteEntry], in directory: String) -> [(RemoteEntry, Parsed)] {
        let bare = BareEpisodeNames(fileNames: videos.map(\.name), folder: directory)
        return videos.map { ($0, parse(fileName: $0.name, parentFolder: directory, bare: bare)) }
    }
}

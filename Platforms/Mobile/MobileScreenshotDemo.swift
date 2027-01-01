import OpenFuseData
import UIKit

/// Screenshot-only fixture (`OPENFUSE_SCREENSHOT_DEMO=1`). Never runs in normal launches.
extension MobileLibraryModel {
    func seedScreenshotDemoIfNeeded() {
        guard ProcessInfo.processInfo.environment["OPENFUSE_SCREENSHOT_DEMO"] == "1",
              let sampleVideo = Bundle.main.url(forResource: "openfuse-mobile", withExtension: "mp4") else { return }
        let root = documentsDirectory.appendingPathComponent("ScreenshotDemo", isDirectory: true)
        do {
            // Old simulator installs can keep rows whose app-container UUID no longer exists.
            for existing in (try? libraryStore.works()) ?? [] where existing.sourceKind == "local" {
                try? libraryStore.removeSource(kind: "local", sourceID: existing.sourceID)
            }
            for record in playbackStore.allRecords() where record.mediaPath.contains("/ScreenshotDemo/") {
                playbackStore.remove(path: record.mediaPath)
            }
            try? FileManager.default.removeItem(at: root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            struct Film { let title: String, year: Int, folder: String, colors: (String, String), plot: String }
            let films = [
                Film(title: "星尘漫游", year: 2025, folder: "Stardust Odyssey (2025)", colors: ("182B5A", "D47A3A"), plot: "在深空航行的人类舰队收到一段来自万年前的信号。年轻的领航员必须穿越星尘带，在燃料与信念之间作出选择。"),
                Film(title: "雾港来信", year: 2024, folder: "Letters from Mist Harbor (2024)", colors: ("164E4B", "E0A458"), plot: "海港城市连续大雾的第七天，一封没有寄件人的信让失散多年的兄妹重新相遇，也揭开旧灯塔封存多年的秘密。"),
                Film(title: "山间放映员", year: 2023, folder: "The Mountain Projectionist (2023)", colors: ("264A34", "B46B36"), plot: "一位老放映员背着胶片机走遍山村，最后一趟旅程里，他遇见了一群把电影当成星星的孩子。"),
                Film(title: "长夜咖啡馆", year: 2022, folder: "Midnight Cafe (2022)", colors: ("3C254D", "C98B44"), plot: "只在午夜营业的街角咖啡馆迎来四位陌生人。窗外大雨不停，他们各自说出一段从未对人提起的往事。"),
            ]
            for (index, film) in films.enumerated() {
                let folder = root.appendingPathComponent(film.folder, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let poster = folder.appendingPathComponent("poster.jpg")
                writeArtwork(title: film.title, year: film.year, colors: film.colors, size: CGSize(width: 600, height: 900), to: poster)
                try nfoMovie(title: film.title, year: film.year, plot: film.plot).write(to: folder.appendingPathComponent("movie.nfo"), atomically: true, encoding: .utf8)
                let baseName = "\(film.title) (\(film.year))"
                let video = folder.appendingPathComponent("\(baseName).mp4")
                try linkOrCopy(sampleVideo, to: video)
                if index == 0 {
                    let srt = """
                    1
                    00:00:00,200 --> 00:00:06,000
                    我们收到的不是噪音，是一封来自一万年前的信。

                    2
                    00:00:06,200 --> 00:00:13,000
                    穿过这片星尘带，就再也回不到原来的航线。

                    3
                    00:00:13,200 --> 00:00:19,500
                    那就把坐标写下来，让后来的人找到我们。
                    """
                    try srt.write(to: folder.appendingPathComponent("\(baseName).zh-Hans.srt"), atomically: true, encoding: .utf8)
                    let srtHant = srt.replacingOccurrences(of: "我们收到的不是噪音，是一封来自一万年前的信。", with: "我們收到的不是噪音，是一封來自一萬年前的信。")
                    try srtHant.write(to: folder.appendingPathComponent("\(baseName).zh-Hant.srt"), atomically: true, encoding: .utf8)
                }
                if index == 1 {
                    let uhd = folder.appendingPathComponent("\(film.title) (\(film.year)) 4K 2160p.mp4")
                    try? FileManager.default.removeItem(at: uhd)
                    try linkOrCopy(sampleVideo, to: uhd)
                }
            }

            struct Show { let title: String, year: Int, seasons: Int, episodes: Int, colors: (String, String), plot: String }
            let shows = [
                Show(title: "深渊回响", year: 2025, seasons: 2, episodes: 8, colors: ("142D4C", "D05343"), plot: "近海科考站在海底热泉附近发现规律性声波。随着下潜深度增加，队员们的记忆开始出现无法解释的偏差，而岸上的救援队只给了他们四十八小时。"),
                Show(title: "纸上城市", year: 2024, seasons: 1, episodes: 6, colors: ("27446B", "D8A657"), plot: "建筑系学生偶然得到一本画满陌生街巷的手绘地图，每当她在地图上修改一条道路，现实中的城市也会在清晨悄然改变。"),
                Show(title: "北境列车", year: 2023, seasons: 1, episodes: 5, colors: ("1E4658", "BFD5DC"), plot: "一列横穿雪原的夜班列车在大雪中临时停运，车厢里的乘客必须在漫长寒夜里互相依靠，找出列车改道的真正原因。"),
            ]
            let episodeTitles = ["暴雨前的信号", "不归航标", "深层回声", "离线九小时", "失温的指南针", "白雾中的门", "第二次下潜", "黎明返航"]
            for show in shows {
                let showFolder = root.appendingPathComponent("\(show.title) (\(show.year))", isDirectory: true)
                for season in 1...show.seasons {
                    let seasonFolder = showFolder.appendingPathComponent("Season \(String(format: "%02d", season))", isDirectory: true)
                    try FileManager.default.createDirectory(at: seasonFolder, withIntermediateDirectories: true)
                    writeArtwork(title: show.title, year: show.year, colors: show.colors, size: CGSize(width: 600, height: 900), to: seasonFolder.appendingPathComponent("poster.jpg"))
                    let tvNFO = """
                    <?xml version="1.0" encoding="UTF-8"?><tvshow><title>\(show.title)</title><year>\(show.year)</year><plot>\(show.plot)</plot></tvshow>
                    """
                    try tvNFO.write(to: showFolder.appendingPathComponent("tvshow.nfo"), atomically: true, encoding: .utf8)
                    try tvNFO.write(to: seasonFolder.appendingPathComponent("tvshow.nfo"), atomically: true, encoding: .utf8)
                    let count = season == 1 ? show.episodes : 4
                    for ep in 1...count {
                        let epTitle = episodeTitles[(ep - 1 + season - 1) % episodeTitles.count]
                        let base = "\(show.title) S\(String(format: "%02d", season))E\(String(format: "%02d", ep))"
                        let video = seasonFolder.appendingPathComponent("\(base).mp4")
                        try linkOrCopy(sampleVideo, to: video)
                        if ep > 1 {
                            // Keep the folder poster as the show's portrait cover; give episodes
                            // 2+ their own clean landscape still for cards and episode rows.
                            writeArtwork(
                                title: epTitle, year: nil, colors: (show.colors.0, show.colors.1),
                                size: CGSize(width: 960, height: 540), to: seasonFolder.appendingPathComponent("\(base)-thumb.jpg")
                            )
                        }
                        let epPlot = "第 \(ep) 集：围绕「\(epTitle)」展开的线索逐步汇合，主角在信任与真相之间作出艰难选择。夜色降临后，上一集留下的谜团终于有了答案，却引出了更深的疑问。"
                        let epNFO = """
                        <?xml version="1.0" encoding="UTF-8"?><episodedetails><title>\(epTitle)</title><season>\(season)</season><episode>\(ep)</episode><plot>\(epPlot)</plot></episodedetails>
                        """
                        try epNFO.write(to: seasonFolder.appendingPathComponent("\(base).nfo"), atomically: true, encoding: .utf8)
                    }
                }
            }
            let scanned = try LibraryScanner.scanLocal(directory: root)
            try libraryStore.replace(source: scanned)
            reload()

            // Populate believable Continue Watching records.
            if let abyss = groups.first(where: { $0.primary.title.contains("深渊回响") }) {
                let episodes = modelEpisodes(for: abyss.primary.id)
                if episodes.count >= 2 {
                    seedRecord(episodes[0], duration: 2700, position: 2700, finished: true)
                    seedRecord(episodes[1], duration: 2700, position: 1180, finished: false)
                }
            }
            if let film = groups.first(where: { $0.primary.title.contains("雾港来信") }),
               let ep = modelEpisodes(for: film.primary.id).first {
                seedRecord(ep, duration: 5400, position: 2060, finished: false)
            }
            if let film = groups.first(where: { $0.primary.title.contains("星尘漫游") }),
               let ep = modelEpisodes(for: film.primary.id).first {
                seedRecord(ep, duration: 6000, position: 4100, finished: false)
            }
            reload()
        } catch {
            status = "截图演示数据写入失败：\(error.localizedDescription)"
        }
    }

    private func modelEpisodes(for workID: String) -> [LibraryEpisode] {
        (try? libraryStore.episodes(workID: workID)) ?? []
    }

    private func seedRecord(_ episode: LibraryEpisode, duration: Double, position: Double, finished: Bool) {
        guard let urlString = episode.fileURL,
              let url = URL(string: urlString) ?? Optional(URL(fileURLWithPath: urlString)),
              let fingerprint = try? MediaFingerprint(url: url) else { return }
        _ = finished // PlaybackStore computes finished state from ratio / position.
        playbackStore.update(
            fingerprint: fingerprint, duration: duration, position: position,
            displayTitle: workTitle(for: episode.workID), finished: finished,
            sourceKind: episode.sourceKind, sourceID: episode.sourceID, remotePath: episode.remotePath
        )
    }

    private func workTitle(for id: String) -> String? {
        works.first { $0.id == id }?.title
    }

    private func linkOrCopy(_ source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) { return }
        do { try FileManager.default.linkItem(at: source, to: destination) }
        catch { try FileManager.default.copyItem(at: source, to: destination) }
    }

    private func nfoMovie(title: String, year: Int, plot: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><movie><title>\(title)</title><year>\(year)</year><plot>\(plot)</plot></movie>"
    }

    private func writeArtwork(title: String, year: Int?, colors: (String, String), size: CGSize, to url: URL) {
        let renderer = UIGraphicsImageRenderer(size: size)
        let data = renderer.jpegData(withCompressionQuality: 0.88) { ctx in
            let cg = ctx.cgContext
            func rgb(_ hex: String) -> UIColor {
                let value = UInt32(hex, radix: 16) ?? 0x223355
                return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
            }
            let palette = [rgb(colors.0).cgColor, rgb(colors.1).cgColor] as CFArray
            let space = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: space, colors: palette, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size.width, y: size.height), options: [])
            }
            cg.setFillColor(UIColor.white.withAlphaComponent(0.12).cgColor)
            cg.fillEllipse(in: CGRect(x: size.width * 0.48, y: size.height * 0.12, width: size.width * 0.7, height: size.width * 0.7))
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.32).cgColor)
            cg.setLineWidth(3)
            cg.strokeEllipse(in: CGRect(x: -size.width * 0.2, y: size.height * 0.2, width: size.width * 0.8, height: size.width * 0.8))
            let shade = CGGradient(colorsSpace: space, colors: [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.78).cgColor] as CFArray, locations: [0, 1])
            if let shade {
                cg.drawLinearGradient(shade, start: CGPoint(x: 0, y: size.height * 0.45), end: CGPoint(x: 0, y: size.height), options: [])
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byWordWrapping
            let fontSize: CGFloat = size.height > size.width ? 58 : 46
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .heavy),
                .foregroundColor: UIColor.white, .paragraphStyle: style,
            ]
            if size.height > size.width {
                NSString(string: title).draw(in: CGRect(x: 28, y: size.height - fontSize * 2.5, width: size.width - 56, height: fontSize * 2.1), withAttributes: attrs)
            }
            if let year, size.height > size.width {
                let sub: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26, weight: .medium), .foregroundColor: UIColor.white.withAlphaComponent(0.85), .paragraphStyle: style]
                NSString(string: String(year)).draw(in: CGRect(x: 20, y: size.height - 44, width: size.width - 40, height: 34), withAttributes: sub)
            }
        }
        try? data.write(to: url, options: .atomic)
    }
}

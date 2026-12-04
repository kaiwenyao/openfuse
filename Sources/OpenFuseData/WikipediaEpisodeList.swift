import Foundation

/// One episode row of a Wikipedia "list of episodes" article, read from the
/// page's wikitext. `season`/`number` follow the page's own numbering, so an
/// article that lists several seasons is split correctly and a per-season
/// article is read as one season.
public struct WikipediaEpisode: Hashable, Sendable {
    public var season: Int
    public var number: Int
    /// Localised title in the page's language, when the row has one.
    public var title: String?
    /// Original-language title, for alignment with the English listing.
    public var originalTitle: String?
    public var summary: String?

    public init(season: Int, number: Int, title: String?, originalTitle: String?, summary: String?) {
        self.season = season
        self.number = number
        self.title = title
        self.originalTitle = originalTitle
        self.summary = summary
    }
}

/// Reads episode lists out of a Wikipedia article's wikitext.
///
/// Pure Foundation, no networking, so it is testable against stored samples.
/// Two layouts are understood, which together cover the wikis that publish
/// per-episode summaries:
///
/// - `{{Episode list ...}}` tables (zh, en, es, …): one row per episode with
///   `EpisodeNumber2` / `EpisodeNumber`, `Title`, `AltTitle` and
///   `ShortSummary`; the season comes from a `EpisodeNumber2` column or from
///   the `=== Season 1 ===` heading above the table.
/// - One article per season with a `{{…/Épisode}}` infobox per episode and a
///   `==== Synopsis ====` subsection under each (fr).
///
/// Everything else yields no episodes, and the caller falls back to its other
/// sources. Rows that cannot be numbered are dropped rather than guessed.
public enum WikipediaEpisodeList {
    public static func episodes(fromWikitext wikitext: String) -> [WikipediaEpisode] {
        episodesBySeason(fromWikitext: wikitext).sorted { ($0.key, $0.value.first?.number ?? 0) < ($1.key, $1.value.first?.number ?? 0) }
            .flatMap(\.value)
    }

    public static func episodesBySeason(fromWikitext wikitext: String) -> [Int: [WikipediaEpisode]] {
        let tables = tableEpisodes(bySeason: wikitext)
        let infoboxes = infoboxEpisodes(bySeason: wikitext)
        guard tables.isEmpty else { return tables }
        return infoboxes
    }

    // MARK: - `{{Episode list}}` tables

    static func tableEpisodes(bySeason text: String) -> [Int: [WikipediaEpisode]] {
        var result: [Int: [WikipediaEpisode]] = [:]
        var headingSeason: Int?
        var cursor = text.startIndex
        for template in topLevelTemplates(in: text, named: "Episode list", from: cursor) {
            guard let range = text.range(of: template, range: cursor..<text.endIndex) else { continue }
            if let heading = lastHeading(in: text[cursor..<range.lowerBound]) {
                headingSeason = seasonNumber(inHeading: heading)
            }
            cursor = range.upperBound
            let fields = parseTemplateFields(template)
            let seasonColumn = fields["EpisodeNumber2"] != nil
            guard let number = seasonColumn ? intField(fields, "EpisodeNumber2") : intField(fields, "EpisodeNumber") else { continue }
            let season = intField(fields, "SeasonNumber")
                ?? (seasonColumn ? nil : headingSeason)
                ?? headingSeason
            guard let season else { continue }
            result[season, default: []].append(
                WikipediaEpisode(
                    season: season,
                    number: number,
                    title: clean(fields["Title"]),
                    originalTitle: clean(fields["AltTitle"]),
                    summary: clean(fields["ShortSummary"])
                )
            )
        }
        return result
    }

    // MARK: - Per-season infoboxes (fr)

    /// `{{Saison de série télévisée/Épisode | numéro = 3 (1-03) | titre original = {{langue|en|…}} }}`
    /// followed by `==== Synopsis ====` prose, one per episode.
    static func infoboxEpisodes(bySeason text: String) -> [Int: [WikipediaEpisode]] {
        var result: [Int: [WikipediaEpisode]] = [:]
        let infoboxNames = ["Saison de série télévisée/Épisode", "Épisode de série télévisée", "Épisode"]
        var cursor = text.startIndex
        while cursor < text.endIndex {
            var found: (template: String, range: Range<String.Index>, fields: [String: String])?
            for name in infoboxNames {
                if let template = topLevelTemplates(in: text, named: name, from: cursor, limit: 1).first,
                   let range = text.range(of: template, range: cursor..<text.endIndex) {
                    let fields = parseTemplateFields(template)
                    // An infobox always carries a number and an original title;
                    // a bare `{{Épisode}}` link elsewhere does not.
                    if fields["numéro"] != nil || fields["titre original"] != nil || fields["numéroEpisode"] != nil {
                        found = (template, range, fields)
                        break
                    }
                }
            }
            guard let hit = found else { break }
            cursor = hit.range.upperBound
            let rawNumber = hit.fields["numéro"] ?? hit.fields["numéroEpisode"] ?? ""
            let parsedNumber = infoboxNumber(rawNumber)
            guard let number = parsedNumber?.number else { continue }
            let season = parsedNumber?.season ?? 1
            let original = clean(hit.fields["titre original"]) ?? clean(hit.fields["OriginalAirDate"])
            var title = clean(hit.fields["traduction titre"]) ?? clean(hit.fields["autre titre"])
            if title == nil, let heading = headingBefore(hit.range.lowerBound, in: text) {
                title = clean(headingTitle(inHeading: heading))
            }
            let summary = synopsis(after: hit.range.upperBound, in: text)
            result[season, default: []].append(
                WikipediaEpisode(season: season, number: number, title: title, originalTitle: original, summary: summary)
            )
        }
        return result
    }

    /// `3 (1-03)`, `12`, `1-03` → (season, number) where the season is only
    /// known from the `1-03` form.
    static func infoboxNumber(_ raw: String) -> (season: Int?, number: Int)? {
        let cleaned = stripTemplates(raw, keepTextArguments: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = cleaned.range(of: #"(\d+)\s*-\s*(\d+)"#, options: .regularExpression) {
            let parts = cleaned[range].split(separator: "-")
            if parts.count == 2, let season = Int(parts[0]), let number = Int(parts[1]) {
                return (season, number)
            }
        }
        if let number = Int(cleaned.replacingOccurrences(of: #"\(.*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)) {
            return (nil, number)
        }
        return nil
    }

    /// The `==== Synopsis ====` (or `==== Résumé ====`) subsection that follows
    /// an episode infobox, up to the next heading of the same or higher level.
    static func synopsis(after index: String.Index, in text: String) -> String? {
        let rest = text[index...]
        let lines = rest.split(separator: "\n", omittingEmptySubsequences: false)
        guard let headingOffset = lines.firstIndex(where: { isHeading($0, matching: #"(?i)^(?:synopsis|résumé|zusammenfassung|sinopsis|sinopse|あらすじ|剧情)$"#) }) else {
            return nil
        }
        let level = headingLevel(lines[headingOffset])
        var body: [Substring] = []
        for line in lines[(headingOffset + 1)...] {
            if isHeading(line, matching: #".+"#), headingLevel(line) <= level { break }
            body.append(line)
        }
        return clean(body.joined(separator: "\n"))
    }

    static func headingBefore(_ index: String.Index, in text: String) -> String? {
        let lines = text[..<index].split(separator: "\n", omittingEmptySubsequences: false)
        return lines.last(where: { isHeading($0, matching: #".+"#) }).map(String.init)
    }

    /// A line that is a MediaWiki heading whose title (inside the `=` signs)
    /// matches the regular expression in full.
    static func isHeading<S: StringProtocol>(_ line: S, matching pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let (title, _) = headingParts(line.trimmingCharacters(in: .whitespaces)) else { return false }
        let range = NSRange(title.startIndex..., in: title)
        guard let match = regex.firstMatch(in: title, range: range) else { return false }
        return match.range == range
    }

    static func headingLevel<S: StringProtocol>(_ line: S) -> Int {
        headingParts(line.trimmingCharacters(in: .whitespaces))?.1 ?? 0
    }

    /// `=== Title ===` → ("Title", 3).
    static func headingParts(_ line: String) -> (String, Int)? {
        var leading = 0
        var index = line.startIndex
        while index < line.endIndex, line[index] == "=" { leading += 1; index = line.index(after: index) }
        guard leading >= 2 else { return nil }
        var trailing = 0
        index = line.index(before: line.endIndex)
        while index > line.startIndex, line[index] == "=" { trailing += 1; index = line.index(before: index) }
        guard trailing >= 2 else { return nil }
        let title = line[line.index(line.startIndex, offsetBy: leading)..<line.index(line.endIndex, offsetBy: -trailing)]
        return (String(title).trimmingCharacters(in: .whitespaces), leading)
    }

    static func lastHeading(in text: Substring) -> String? {
        text.split(separator: "\n", omittingEmptySubsequences: false).last(where: { isHeading($0, matching: #".+"#) }).map(String.init)
    }

    static func headingTitle(inHeading heading: String) -> String? {
        var title = heading.trimmingCharacters(in: CharacterSet(charactersIn: "= \n"))
        // "Épisode 3 : ''Braquages''" → "Braquages".
        if let colon = title.range(of: #"[:：]"#, options: .regularExpression) {
            title = String(title[colon.upperBound...])
        }
        return clean(title)
    }

    // MARK: - Templates

    /// Top-level templates whose name starts with `name` (`{{Episode list|…}}`,
    /// `{{Episode list}}`), honouring nested braces. `{{Episode list/…}}`
    /// sub-templates do not count.
    static func topLevelTemplates(in text: String, named name: String, from start: String.Index, limit: Int = .max) -> [String] {
        var results: [String] = []
        var searchRange = start..<text.endIndex
        while results.count < limit, let open = text.range(of: "{{" + name, options: .caseInsensitive, range: searchRange) {
            guard let (_, end) = matchingTemplate(in: text, from: open.lowerBound) else { break }
            let template = String(text[open.lowerBound..<end])
            let afterName = template.dropFirst(2 + name.count).drop(while: { $0.isWhitespace })
            if afterName.first == "|" || afterName.hasPrefix("}}") {
                results.append(template)
            }
            searchRange = end..<text.endIndex
        }
        return results
    }

    static func matchingTemplate(in text: String, from start: String.Index) -> (inner: Substring, end: String.Index)? {
        var depth = 0
        var index = start
        while index < text.endIndex {
            if index < text.index(before: text.endIndex), text[index] == "{", text[text.index(after: index)] == "{" {
                depth += 1; index = text.index(index, offsetBy: 2); continue
            }
            if index < text.index(before: text.endIndex), text[index] == "}", text[text.index(after: index)] == "}" {
                depth -= 1
                let end = text.index(index, offsetBy: 2)
                if depth == 0 { return (text[text.index(start, offsetBy: 2)..<index], end) }
                index = end; continue
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// `|Title=Foo|AltTitle=Bar` → fields. A key that appears twice keeps its
    /// first value, so a stray duplicate never overrides the real one.
    static func parseTemplateFields(_ template: String) -> [String: String] {
        var fields: [String: String] = [:]
        guard let (inner, _) = matchingTemplate(in: template, from: template.startIndex) else { return fields }
        let parts = splitTopLevel(String(inner), separator: "|")
        guard parts.count > 1 else { return fields }
        for part in parts.dropFirst() {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let key = part[..<equals].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = part[part.index(after: equals)...]
            if !key.isEmpty, fields[key] == nil { fields[key] = String(value) }
        }
        return fields
    }

    /// Splits on `|` outside `{{ }}` and `[[ ]]`.
    static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var braceDepth = 0
        var bracketDepth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let two = index < text.index(before: text.endIndex) ? text[index...text.index(after: index)] : ""
            if two == "{{" { braceDepth += 1; current.append("{{"); index = text.index(index, offsetBy: 2); continue }
            if two == "}}" { braceDepth -= 1; current.append("}}"); index = text.index(index, offsetBy: 2); continue }
            if two == "[[" { bracketDepth += 1; current.append("[["); index = text.index(index, offsetBy: 2); continue }
            if two == "]]" { bracketDepth -= 1; current.append("]]"); index = text.index(index, offsetBy: 2); continue }
            if text[index] == separator, braceDepth == 0, bracketDepth == 0 {
                parts.append(current); current = ""; index = text.index(after: index); continue
            }
            current.append(text[index])
            index = text.index(after: index)
        }
        parts.append(current)
        return parts
    }

    // MARK: - Cleaning

    /// Wikitext to plain text: refs, templates, links, HTML, emphasis and the
    /// odd non-breaking space.
    public static func clean(_ wikitext: String?) -> String? {
        guard var text = wikitext?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: #"(?s)<ref[^>/]*/>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?s)<ref[^>]*>.*?</ref>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?s)<ref[^>]*>.*?</ref\s*>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        text = stripTemplates(text, keepTextArguments: true)
        text = text.replacingOccurrences(of: #"\[\[(?:[^|\]]*\|)?([^\]]*)\]\]"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[https?://\S+\s+([^\]]+)\]"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[https?://\S+\]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"''+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"</?(?:p|div|span|b|i|small|big|nowiki|ref)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "&quot;", with: "\"")
        text = text.replacingOccurrences(of: "&#39;", with: "'")
        text = text.replacingOccurrences(of: "&#160;", with: " ")
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Removes `{{...}}` templates. A formatting template's text argument
    /// survives (`{{lang|en|Pilot}}` → `Pilot`, `{{langue|en|Pilot}}` →
    /// `Pilot`); citation and navigation templates disappear entirely.
    static func stripTemplates(_ text: String, keepTextArguments: Bool) -> String {
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            if index < text.index(before: text.endIndex), text[index] == "{", text[text.index(after: index)] == "{" {
                guard let (inner, end) = matchingTemplate(in: text, from: index) else {
                    output.append(text[index]); index = text.index(after: index); continue
                }
                if keepTextArguments, let kept = textArgument(of: inner) { output.append(kept) }
                index = end
                continue
            }
            output.append(text[index])
            index = text.index(after: index)
        }
        return output
    }

    /// The text a formatting template stands for: the last unnamed argument of
    /// a template whose parameters are all unnamed and short (`{{lang|en|Pilot}}`).
    /// Named parameters mean a content template (a citation, an infobox) and
    /// yield nothing.
    static func textArgument(of inner: Substring) -> String? {
        let parts = splitTopLevel(String(inner), separator: "|")
        guard parts.count >= 2 else { return nil }
        let arguments = parts.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        guard arguments.allSatisfy({ !$0.contains("=") }) else { return nil }
        guard let last = arguments.last, !last.isEmpty, last.count <= 200 else { return nil }
        return last
    }

    // MARK: - Helpers

    static func intField(_ fields: [String: String], _ key: String) -> Int? {
        guard let raw = fields[key] else { return nil }
        let cleaned = stripTemplates(raw, keepTextArguments: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'"))
        return Int(cleaned)
    }

    /// `=== Season 1 (2011–12) ===`, `=== 第一季（2011－2012年） ===`,
    /// `== Staffel 2 ==`, `=== 시즌 1 ===` → the season number.
    static func seasonNumber(inHeading heading: String) -> Int? {
        let trimmed = heading.trimmingCharacters(in: CharacterSet(charactersIn: "= \n\t"))
        if let range = trimmed.range(of: #"第[一二三四五六七八九十]+季"#, options: .regularExpression) {
            if let value = chineseNumeral(String(trimmed[range].dropFirst().dropLast())) { return value }
        }
        if let range = trimmed.range(of: #"(?i)(?:season|staffel|saison|temporada|시즌|сезон)\s*(\d+)"#, options: .regularExpression) {
            return Int(trimmed[range].filter(\.isNumber))
        }
        // A bare leading number ("1 (2011)") or "Season 1" without a keyword.
        if let range = trimmed.range(of: #"^\d+"#, options: .regularExpression) {
            return Int(trimmed[range])
        }
        return nil
    }

    static func chineseNumeral(_ numeral: String) -> Int? {
        let digits: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if numeral.count == 1 { return digits[numeral.first!] }
        if numeral == "十" { return 10 }
        if numeral.first == "十", let ones = digits[numeral.last!] { return 10 + ones }
        if numeral.last == "十", let tens = digits[numeral.first!] { return tens * 10 }
        if numeral.count == 3, numeral.dropFirst().first == "十",
           let tens = digits[numeral.first!], let ones = digits[numeral.last!] {
            return tens * 10 + ones
        }
        return nil
    }
}

import Foundation

/// Effective metadata language for this app. The in-app choice stored under
/// `settingsKey` wins when it names one of `selectableIdentifiers`; otherwise
/// macOS decides: a per-app language override in the app's AppleLanguages
/// defaults, else the system preferred-language order. Simplified/Traditional
/// Chinese are kept distinct.
public struct MetadataLanguage: Hashable, Sendable {
    public let identifier: String
    public let wikipedia: [String]
    public let tmdb: String
    public let isChinese: Bool
    public let isTraditionalChinese: Bool

    /// `UserDefaults` key holding the in-app choice: `systemIdentifier` or one
    /// of `selectableIdentifiers`.
    public static let settingsKey = "openfuse.metadataLanguage"

    /// The stored value that means "follow macOS". Also what an unset or
    /// unrecognized value falls back to.
    public static let systemIdentifier = "system"

    /// Languages offered in Settings, in menu order.
    public static let selectableIdentifiers: [String] = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es"]

    /// Menu label for a language identifier. An identifier outside the list
    /// (a macOS language we do not offer) is returned unchanged.
    public static func displayName(for identifier: String) -> String {
        switch identifier {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁體中文"
        case "en": return "English"
        case "ja": return "日本語"
        case "ko": return "한국어"
        case "fr": return "Français"
        case "de": return "Deutsch"
        case "es": return "Español"
        case "zh": return "中文"
        default: return identifier
        }
    }

    /// The part before the first hyphen: `zh-Hans` → `zh`, `en` → `en`.
    public static func baseCode(_ identifier: String) -> String {
        String(identifier.split(separator: "-").first ?? "")
    }

    /// How to record text that a source reported in `languageCode` (a
    /// Wikipedia or Bangumi language code). zh.wikipedia answers "zh" but
    /// serves the requested Hans/Hant variant, so text in this language is
    /// recorded with this identifier; anything else keeps its own code.
    public func recordedLanguage(_ languageCode: String) -> String {
        Self.baseCode(languageCode) == Self.baseCode(identifier) ? identifier : languageCode
    }

    /// Whether text recorded in `languageCode` is in this language. Caches
    /// written before `recordedLanguage` existed hold the bare "zh" for a
    /// zh-Hans/zh-Hant extract, so the base code decides.
    public func matchesRecordedLanguage(_ languageCode: String) -> Bool {
        Self.baseCode(languageCode) == Self.baseCode(identifier)
    }

    public static func current(defaults: UserDefaults = .standard) -> MetadataLanguage {
        if let setting = defaults.string(forKey: settingsKey), selectableIdentifiers.contains(setting) {
            return resolve(setting)
        }
        let override = defaults.array(forKey: "AppleLanguages") as? [String]
        let preferred = override?.first ?? Locale.preferredLanguages.first ?? "en"
        return resolve(preferred)
    }

    public static func resolve(_ raw: String) -> MetadataLanguage {
        let normalized = raw.replacingOccurrences(of: "_", with: "-")
        let lower = normalized.lowercased()
        if lower.hasPrefix("zh") {
            let traditional = lower.contains("hant") || lower.contains("tw") || lower.contains("hk") || lower.contains("mo")
            return MetadataLanguage(
                identifier: traditional ? "zh-Hant" : "zh-Hans",
                wikipedia: ["zh", "en"],
                tmdb: traditional ? "zh-TW" : "zh-CN",
                isChinese: true,
                isTraditionalChinese: traditional
            )
        }
        if lower.hasPrefix("ja") {
            return MetadataLanguage(identifier: "ja", wikipedia: ["ja", "en"], tmdb: "ja-JP", isChinese: false, isTraditionalChinese: false)
        }
        if lower.hasPrefix("ko") {
            return MetadataLanguage(identifier: "ko", wikipedia: ["ko", "en"], tmdb: "ko-KR", isChinese: false, isTraditionalChinese: false)
        }
        if lower.hasPrefix("fr") {
            return MetadataLanguage(identifier: "fr", wikipedia: ["fr", "en"], tmdb: "fr-FR", isChinese: false, isTraditionalChinese: false)
        }
        if lower.hasPrefix("de") {
            return MetadataLanguage(identifier: "de", wikipedia: ["de", "en"], tmdb: "de-DE", isChinese: false, isTraditionalChinese: false)
        }
        if lower.hasPrefix("es") {
            return MetadataLanguage(identifier: "es", wikipedia: ["es", "en"], tmdb: "es-ES", isChinese: false, isTraditionalChinese: false)
        }
        let base = lower.split(separator: "-").first.map(String.init) ?? "en"
        return MetadataLanguage(identifier: base, wikipedia: [base, "en"], tmdb: "\(base)-\(base.uppercased())", isChinese: false, isTraditionalChinese: false)
    }

    public func convert(_ text: String) -> String {
        guard isTraditionalChinese else { return text }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        return mutable as String
    }

    public func convertToHans(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hant-Hans" as CFString, false)
        return mutable as String
    }

    /// Converts a Chinese title into the user's script. Other languages are
    /// left untouched.
    public func localizedTitle(_ text: String) -> String {
        guard isChinese else { return text }
        return isTraditionalChinese ? convert(text) : convertToHans(text)
    }

    public func localized(_ simplified: String?, traditional: String? = nil, english: String?) -> String? {
        if isTraditionalChinese {
            return traditional ?? simplified.map(convert) ?? english
        }
        if isChinese {
            return simplified ?? english
        }
        return english
    }
}

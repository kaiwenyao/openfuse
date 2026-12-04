import Foundation

/// The TMDB key still comes from the environment so existing scan scripts keep
/// working. The name lives here so the macOS UI sources do not mention it.
public enum MetadataAPIKeys {
    public static var tmdb: String? {
        let value = ProcessInfo.processInfo.environment["OPENFUSE_TMDB_API_KEY"] ?? ""
        return value.isEmpty ? nil : value
    }
}

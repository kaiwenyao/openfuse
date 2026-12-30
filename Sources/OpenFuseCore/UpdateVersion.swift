import Foundation

/// A parsed release version such as "0.12.3" or "v0.12.3".
///
/// GitHub release tags use a leading "v", `CFBundleShortVersionString` does
/// not, and `CFBundleVersion` is only the commit count. Only the numeric
/// release version is compared here.
public struct VersionNumber: Comparable, Equatable {
    public let components: [Int]

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if let cutoff = text.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            text = String(text[..<cutoff])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }

        var values: [Int] = []
        values.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part)
            else { return nil }
            values.append(value)
        }
        components = values
    }

    /// "v0.12.3" → "0.12.3"; used when showing the version in Settings.
    public var displayString: String {
        components.map { String($0) }.joined(separator: ".")
    }

    public static func < (lhs: VersionNumber, rhs: VersionNumber) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    /// `nil` when either version cannot be parsed.
    public static func isNewer(latestTag: String, than current: String) -> Bool? {
        guard let latest = VersionNumber(latestTag),
              let currentVersion = VersionNumber(current)
        else { return nil }
        return latest > currentVersion
    }
}

import Combine
import Foundation
import OpenFuseCore

/// Checks GitHub Releases for a newer OpenFuse version, following AnyPaste's
/// UpdateChecker. Automatic checks run at most once a day (toggleable in
/// Settings); manual checks run from Settings or the OpenFuse menu. It never
/// downloads or installs a release itself: a newer version only offers the
/// release page and the installer command, which re-signs with the user's
/// persistent local identity so Keychain access survives the upgrade.
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(latest: String)
        case updateAvailable(latest: String, pageURL: URL)
        case failed(message: String)
    }

    static let repository = "kaiwenyao/openfuse"
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let latestReleasePageURL = URL(string: "https://github.com/\(repository)/releases/latest")!
    static let installCommand =
        "curl -fsSL https://github.com/\(repository)/releases/latest/download/install-openfuse-macos.sh | bash"

    static let autoCheckEnabledKey = "openfuse.updates.autoCheckEnabled"
    private static let lastAutoCheckKey = "openfuse.updates.lastAutoCheck"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    @Published private(set) var phase: Phase = .idle

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private init() {}

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static var isAutoCheckEnabled: Bool {
        UserDefaults.standard.object(forKey: autoCheckEnabledKey) as? Bool ?? true
    }

    var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    var availableUpdate: (latest: String, pageURL: URL)? {
        if case .updateAvailable(let latest, let pageURL) = phase { return (latest, pageURL) }
        return nil
    }

    /// Called once on app launch. Throttled to once per 24 hours so restarting
    /// the app repeatedly does not hit GitHub's unauthenticated rate limit.
    func checkAutomatically() {
        guard Self.isAutoCheckEnabled else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastAutoCheckKey)
        guard Date().timeIntervalSince1970 - last >= Self.autoCheckInterval else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastAutoCheckKey)
        check()
    }

    func check() {
        guard !isChecking else { return }
        phase = .checking

        var request = URLRequest(
            url: Self.releasesAPIURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("OpenFuse/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        Self.session.dataTask(with: request) { [weak self] data, response, error in
            let result = Self.evaluate(data: data, response: response, error: error)
            DispatchQueue.main.async {
                self?.phase = result
            }
        }.resume()
    }

    static func isNewer(latestTag: String, than current: String) -> Bool? {
        VersionNumber.isNewer(latestTag: latestTag, than: current)
    }

    // MARK: - Response handling

    private static func evaluate(data: Data?, response: URLResponse?, error: Error?) -> Phase {
        if let error {
            return .failed(message: message(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            return .failed(message: "GitHub 没有返回有效的响应，请稍后重试。")
        }
        switch http.statusCode {
        case 200:
            break
        case 403, 429:
            return .failed(message: "GitHub 查询受限（可能触发频率限制），请稍后重试。")
        case 404:
            return .failed(message: "GitHub 上还没有可用的 Release。")
        default:
            return .failed(message: "检查更新失败（HTTP \(http.statusCode)）。")
        }
        guard let data, !data.isEmpty else {
            return .failed(message: "GitHub 返回的内容为空，请稍后重试。")
        }

        let release: GitHubRelease
        do {
            release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            return .failed(message: "无法解析 GitHub 返回的版本信息。")
        }

        let tag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let latest = VersionNumber(tag) else {
            return .failed(message: "无法识别最新版本号 \(tag)。")
        }
        guard let newer = isNewer(latestTag: tag, than: currentVersion) else {
            return .failed(message: "无法识别当前版本号 \(currentVersion)。")
        }
        if newer {
            return .updateAvailable(
                latest: latest.displayString,
                pageURL: releasePageURL(from: release.htmlURL)
            )
        }
        return .upToDate(latest: latest.displayString)
    }

    private static func message(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "检查更新失败：\(error.localizedDescription)"
        }
        switch urlError.code {
        case .notConnectedToInternet:
            return "没有网络连接，请检查网络后重试。"
        case .timedOut:
            return "连接 GitHub 超时，请稍后重试。"
        case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed:
            return "无法连接 GitHub，请检查网络后重试。"
        default:
            return "检查更新失败：\(urlError.localizedDescription)"
        }
    }

    private static func releasePageURL(from raw: String?) -> URL {
        guard let raw,
              let url = URL(string: raw),
              url.scheme == "https",
              url.host == "github.com"
        else {
            return latestReleasePageURL
        }
        return url
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let htmlURL: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }
    }
}

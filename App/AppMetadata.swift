import Foundation
import Observation

enum AppMetadata {
    static let appName = "BiLiDropWatch"
    static let subtitle = "面向 Apple 芯片 Mac 的原生 B 站直播掉宝助手"
    static let copyright = "Copyright © 2026 Miohalation"
    static let licenseName = "GNU General Public License v3.0"
    static let licenseShort = "GPL-3.0"

    static let repositoryURL = URL(string: "https://github.com/MiohalationM/BiLiDropWatch")!
    static let releasesURL = URL(string: "https://github.com/MiohalationM/BiLiDropWatch/releases")!
    static let issuesURL = URL(string: "https://github.com/MiohalationM/BiLiDropWatch/issues")!
    static let licenseURL = URL(string: "https://github.com/MiohalationM/BiLiDropWatch/blob/main/LICENSE")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/MiohalationM/BiLiDropWatch/releases/latest")!

    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "1.3.0"
    }

    static var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "11"
    }

    static var displayVersion: String {
        "v\(currentVersion) (\(currentBuild))"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

@MainActor @Observable
final class UpdateChecker {
    struct ReleaseInfo: Equatable, Sendable {
        let tagName: String
        let version: String
        let title: String
        let notes: String
        let htmlURL: URL
        let publishedAt: String?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case updateAvailable(ReleaseInfo)
        case noReleasesPublished
        case failed(String)
    }

    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let publishedAt: String?
        let draft: Bool?
        let prerelease: Bool?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case draft
            case prerelease
        }
    }

    private final class GitHubRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        private static let allowedHosts: Set<String> = [
            "api.github.com",
            "github.com"
        ]

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let url = request.url,
                  url.scheme?.lowercased() == "https",
                  url.user == nil,
                  url.password == nil,
                  let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                  Self.allowedHosts.contains(host) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: GitHubRedirectGuard(), delegateQueue: nil)
    }()

    var state: State = .idle
    var lastCheckedAt: Date?
    private var checkTask: Task<Void, Never>?

    func checkForUpdates() {
        checkTask?.cancel()
        state = .checking

        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: AppMetadata.latestReleaseAPIURL, timeoutInterval: 12)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("BiLiDropWatch/\(AppMetadata.currentVersion)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await Self.session.data(for: request)
                guard !Task.isCancelled else { return }
                guard let http = response as? HTTPURLResponse else {
                    state = .failed("无效的服务器响应")
                    return
                }

                lastCheckedAt = Date()

                if http.statusCode == 404 {
                    state = .noReleasesPublished
                    return
                }
                if http.statusCode == 403 || http.statusCode == 429 {
                    state = .failed(Self.rateLimitMessage(for: http))
                    return
                }
                if (300..<400).contains(http.statusCode) {
                    state = .failed("检查更新失败：已拦截不安全的重定向（HTTP \(http.statusCode)）")
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    state = .failed("检查更新失败（HTTP \(http.statusCode)）")
                    return
                }

                let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
                if payload.draft == true || payload.prerelease == true {
                    state = .noReleasesPublished
                    return
                }

                let remoteVersion = Self.normalizedVersion(payload.tagName)
                guard Self.isVersion(remoteVersion, newerThan: AppMetadata.currentVersion) else {
                    state = .upToDate(AppMetadata.currentVersion)
                    return
                }

                let destinationURL = Self.validatedReleaseURL(payload.htmlURL)
                let release = ReleaseInfo(
                    tagName: payload.tagName,
                    version: remoteVersion,
                    title: (payload.name ?? payload.tagName).trimmingCharacters(in: .whitespacesAndNewlines),
                    notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    htmlURL: destinationURL,
                    publishedAt: payload.publishedAt
                )
                state = .updateAvailable(release)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed("网络连接失败，请检查网络或直接访问 GitHub 发布页")
            }
        }
    }

    static func validatedReleaseURL(_ raw: String) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              url.port == nil,
              url.host?.lowercased() == "github.com" else {
            return AppMetadata.releasesURL
        }
        let rawPath = url.path
        guard !rawPath.split(separator: "/").contains("..") else {
            return AppMetadata.releasesURL
        }
        let requiredPrefix = "/miohalationm/bilidropwatch/releases/"
        let normalizedPath = url.standardized.path.lowercased()
        guard normalizedPath.hasPrefix(requiredPrefix),
              normalizedPath.count > requiredPrefix.count else {
            return AppMetadata.releasesURL
        }
        return url
    }

    private static func rateLimitMessage(for response: HTTPURLResponse, now: Date = Date()) -> String {
        if let resetHeader = response.value(forHTTPHeaderField: "X-RateLimit-Reset")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let epoch = TimeInterval(resetHeader) {
            let resetDate = Date(timeIntervalSince1970: epoch)
            let remaining = resetDate.timeIntervalSince(now)
            if remaining > 0 && remaining <= 24 * 3600 {
                let minutes = max(1, Int(ceil(remaining / 60)))
                let timeText = resetDate.formatted(date: .omitted, time: .shortened)
                return "GitHub API 请求频率受限，预计 \(timeText)（约 \(minutes) 分钟后）恢复，也可直接前往发布页查看"
            }
        }
        if let retryHeader = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let seconds = TimeInterval(retryHeader),
           seconds > 0 && seconds <= 24 * 3600 {
            let minutes = max(1, Int(ceil(seconds / 60)))
            return "GitHub API 请求频率受限，请约 \(minutes) 分钟后再试或直接前往发布页查看"
        }
        return "GitHub API 请求频率受限，请稍后再试或直接前往发布页查看"
    }

    static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let parsedCandidate = parseSemVer(candidate)
        let parsedCurrent = parseSemVer(current)

        let maxCount = max(parsedCandidate.numbers.count, parsedCurrent.numbers.count)
        for index in 0..<maxCount {
            let lhs = index < parsedCandidate.numbers.count ? parsedCandidate.numbers[index] : 0
            let rhs = index < parsedCurrent.numbers.count ? parsedCurrent.numbers[index] : 0
            if lhs != rhs { return lhs > rhs }
        }

        // Stable release (nil prerelease) is newer than any prerelease of identical numbers.
        switch (parsedCandidate.prerelease, parsedCurrent.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return true
        case (.some, nil):
            return false
        case let (.some(lhsPre), .some(rhsPre)):
            return lhsPre.compare(rhsPre, options: .numeric) == .orderedDescending
        }
    }

    private static func parseSemVer(_ raw: String) -> (numbers: [Int], prerelease: String?) {
        let clean = normalizedVersion(raw)
        let withoutBuild = clean.split(separator: "+", maxSplits: 1).first.map(String.init) ?? clean
        let parts = withoutBuild.split(separator: "-", maxSplits: 1)
        let core = String(parts.first ?? "")
        let prerelease = parts.count > 1 ? String(parts[1]) : nil
        let numbers = core.split(separator: ".").map { Int($0) ?? 0 }
        return (numbers, prerelease)
    }
}

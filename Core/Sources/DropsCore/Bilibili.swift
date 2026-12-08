import Foundation

public struct Account: Codable, Identifiable, Sendable, Equatable {
    public let id: Int64
    public let name: String
    public var alias: String = ""
    public var displayName: String { alias.isEmpty ? name : alias }

    public init(id: Int64, name: String, alias: String = "") {
        self.id = id
        self.name = name
        self.alias = alias
    }
}

public enum BiliError: LocalizedError, Sendable, Equatable {
    case signedOut, badResponse
    public var errorDescription: String? {
        switch self {
        case .signedOut: "登录已过期，请重新登录"
        case .badResponse: "B 站暂时未返回可用数据"
        }
    }
}

public enum Bilibili: Sendable {
    public static let loginURL = URL(string: "https://passport.bilibili.com/login")!
    public static let defaultRoom = "23612045"

    public static func isBilibiliHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        // Strip at most ONE trailing FQDN dot; reject leading dots, multiple trailing dots, and empty labels ("..").
        let name = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.hasSuffix("."),
              !name.contains("..") else {
            return false
        }
        return name == "bilibili.com" || name.hasSuffix(".bilibili.com")
    }

    public static func roomID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let direct = pureNumericRoomID(value) {
            return direct
        }
        let normalizedURLString: String
        if value.hasPrefix("//") {
            normalizedURLString = "https:" + value
        } else if !value.contains("://") && value.lowercased().hasPrefix("live.bilibili.com/") {
            normalizedURLString = "https://" + value
        } else {
            normalizedURLString = value
        }
        guard let url = URL(string: normalizedURLString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.user == nil,
              url.password == nil,
              let rawHost = url.host?.lowercased() else {
            return nil
        }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        guard !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."), host == "live.bilibili.com" else {
            return nil
        }
        let segments = url.path.split(separator: "/")
        switch segments.count {
        case 1:
            return pureNumericRoomID(String(segments[0]))
        case 2 where segments[0].lowercased() == "blanc" || segments[0].lowercased() == "h5":
            return pureNumericRoomID(String(segments[1]))
        default:
            return nil
        }
    }

    private static func pureNumericRoomID(_ text: String) -> String? {
        guard let number = Int64(text), number > 0, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        return String(number)
    }

    public static func officialURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              let host = url.host, isBilibiliHost(host), url.user == nil, url.password == nil else { return nil }
        return url
    }

    public static func roomURL(_ id: String) -> URL {
        URL(string: "https://live.bilibili.com/\(id)")!
    }

    public static func taskIDs(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split { $0.isWhitespace || ",，;；".contains($0) }
            .map(String.init)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func account(
        cookie: String,
        configuration: URLSessionConfiguration? = nil
    ) async throws -> Account {
        let client = LiveBilibiliClient(cookieHeader: cookie, configuration: configuration)
        defer { Task { await client.close() } }
        do {
            let info = try await client.checkLogin()
            guard info.loggedIn, info.mid > 0 else {
                throw BiliError.signedOut
            }
            let name = info.uname.isEmpty ? String(info.mid) : info.uname
            return Account(id: info.mid, name: name)
        } catch let error as BiliError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw error
        } catch BilibiliAPIError.notLoggedIn {
            throw BiliError.signedOut
        } catch {
            throw BiliError.badResponse
        }
    }
}

import Foundation

public struct Account: Codable, Identifiable, Sendable, Equatable {
    public let id: Int64
    public let name: String
    public var alias: String = ""
    public var displayName: String { alias.isEmpty ? name : alias }
}

public struct Reward: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let minutes: Int?
    public let target: Int?
    public let status: Int?
    public let group: String?

    var parentID: String { String(id.prefix { $0 != "/" }) }
}

public struct ProgressSnapshot: Sendable {
    public let rewards: [Reward]
    public let platformDay: Date
    public let usedPreviousValues: Bool

    public init(rewards: [Reward], serverTime: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        self.init(rewards: rewards, platformDay: calendar.startOfDay(for: serverTime), usedPreviousValues: false)
    }

    private init(rewards: [Reward], platformDay: Date, usedPreviousValues: Bool) {
        self.rewards = rewards
        self.platformDay = platformDay
        self.usedPreviousValues = usedPreviousValues
    }

    public func retainingMissingValues(from previous: ProgressSnapshot?, requestedIDs: [String]) -> Self {
        guard let previous, previous.platformDay == platformDay else { return self }
        let oldByID = Dictionary(uniqueKeysWithValues: previous.rewards.map { ($0.id, $0) })
        var retained = false
        let updated = rewards.map { reward in
            guard let old = oldByID[reward.id] else { return reward }
            let minutes = reward.minutes ?? old.minutes
            let status = reward.status ?? old.status
            retained = retained || minutes != reward.minutes || status != reward.status
            return Reward(id: reward.id, title: reward.title, minutes: minutes, target: reward.target,
                          status: status, group: reward.group)
        }
        let updatedIDs = Set(rewards.map(\.id))
        let requested = Set(requestedIDs)
        let missing = previous.rewards.filter { requested.contains($0.parentID) && !updatedIDs.contains($0.id) }
        return Self(rewards: updated + missing, platformDay: platformDay, usedPreviousValues: retained || !missing.isEmpty)
    }
}

public struct Room: Sendable {
    public let title: String
    public let live: Bool
}

public enum BiliError: LocalizedError {
    case signedOut, badResponse, missingActivity
    public var errorDescription: String? {
        switch self {
        case .signedOut: "登录已过期，请重新登录"
        case .badResponse: "B 站暂时未返回可用数据"
        case .missingActivity: "未在直播间找到活动任务，可手动填写任务 ID"
        }
    }
}

public enum Bilibili {
    public static let loginURL = URL(string: "https://passport.bilibili.com/login")!
    public static let defaultRoom = "23612045"

    public static func isBilibiliHost(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return name == "bilibili.com" || name.hasSuffix(".bilibili.com")
    }

    public static func roomID(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = Int64(value), number > 0, value.utf8.allSatisfy({ (48...57).contains($0) }) {
            return String(number)
        }
        guard let url = URL(string: value), url.scheme == "https" || url.scheme == "http",
              url.host?.lowercased() == "live.bilibili.com" else { return nil }
        let segments = url.path.split(separator: "/")
        switch segments.count {
        case 1: return roomID(String(segments[0]))
        case 2 where segments[0] == "blanc" || segments[0] == "h5":
            return roomID(String(segments[1]))
        default: return nil
        }
    }

    public static func officialURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https",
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

    public static func account(cookie: String) async throws -> Account {
        let (object, _) = try await request("https://api.bilibili.com/x/web-interface/nav", cookie: cookie)
        guard object["isLogin"] as? Bool == true, let uid = object["mid"] as? Int64, uid > 0 else {
            throw BiliError.signedOut
        }
        return Account(id: uid, name: object["uname"] as? String ?? String(uid))
    }

    public static func room(_ id: String) async throws -> Room {
        let (object, _) = try await request("https://api.live.bilibili.com/room/v1/Room/get_info",
                                       query: ["room_id": id])
        return Room(title: object["title"] as? String ?? "直播间 \(id)", live: object["live_status"] as? Int == 1)
    }

    public static func discover(at url: URL) async throws -> [String] {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { throw BiliError.badResponse }
        let ids = discover(in: html)
        guard !ids.isEmpty else { throw BiliError.missingActivity }
        return ids
    }

    public static func discover(in html: String) -> [String] {
        var ids: [String] = []
        for marker in ["__BILIACT_EVAPAGEDATA__", "__INITIAL_STATE__"] {
            for segment in html.components(separatedBy: marker).dropFirst() {
                guard let range = segment.range(of: #"^\s*(?:\])?\s*=\s*\{"#, options: .regularExpression),
                      let object = objectLiteral(in: segment[segment.index(before: range.upperBound)...]) else { continue }
                let pattern = #"(?:"taskId"|"task_id"|'taskId'|'task_id'|\btaskId\b|\btask_id\b)\s*:\s*["']([A-Za-z0-9_-]+)["']"#
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                for match in regex.matches(in: object, range: NSRange(object.startIndex..., in: object)) {
                    if let value = Range(match.range(at: 1), in: object) { ids.append(String(object[value])) }
                }
            }
        }
        return taskIDs(ids.joined(separator: ","))
    }

    private static func objectLiteral(in text: Substring) -> String? {
        var depth = 0
        var quote: Character?
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if let current = quote {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == current { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return String(text[...index]) }
            }
        }
        return nil
    }

    public static func progress(ids: [String], cookie: String) async throws -> ProgressSnapshot {
        let (data, serverTime) = try await request("https://api.bilibili.com/x/task/totalv2",
                                     query: ["task_ids": ids.joined(separator: ","),
                                             "need_all_invited_info": "false"], cookie: cookie)
        let rewards = rewards(from: data)
        guard !rewards.isEmpty else { throw BiliError.badResponse }
        return ProgressSnapshot(rewards: rewards, serverTime: serverTime ?? Date())
    }

    public static func rewards(from data: [String: Any]) -> [Reward] {
        let tasks = data["list"] as? [[String: Any]] ?? []
        var usedIDs = Set<String>()
        return tasks.flatMap { task -> [Reward] in
            guard let parent = string(task["task_id"] ?? task["taskId"] ?? task["taskid"]) else { return [] }
            let indicator = (task["indicators"] as? [[String: Any]])?.first
            let minutes = integer(indicator?["cur_value"] ?? task["cur_value"])
            let statistic = integer(task["statistic_type"] ?? task["statisticType"])
            let taskType = integer(task["task_type"] ?? task["taskType"])
            let regular = (task["check_points"] ?? task["checkpoint_list"] ?? task["checkpoint"]) as? [[String: Any]]
            let accumulated = task["accumulative_check_points"] as? [[String: Any]]
            let embedded = task["checkpoints"] as? [[String: Any]]
            let tiers = [embedded, statistic == 2 ? accumulated : nil, regular]
                .compactMap { $0 }.first { !$0.isEmpty } ?? []
            let rows = tiers.isEmpty || (tiers.count == 1 && taskType == 1 && statistic != 2) ? [task] : tiers
            return rows.enumerated().compactMap { index, tier in
                let id = parent + "/" + (string(tier["sid"] ?? tier["ztasksid"]) ?? String(index))
                guard usedIDs.insert(id).inserted else { return nil }
                let award = tier["reward_info"] as? [String: Any]
                let tierProgress = (tier["list"] as? [[String: Any]])?.first
                let title = string(award?["award_name"] ?? tier["award_name"] ?? tier["awardname"]
                                   ?? tier["alias"] ?? tier["task_name"] ?? tier["taskName"] ?? tier["name"])
                let target = integer(tierProgress?["limit"] ?? tier["limit"] ?? tier["target"]
                                     ?? tier["value"] ?? indicator?["limit"])
                let group = rows.count > 1 || !tiers.isEmpty ? string(task["task_name"] ?? task["taskName"]) : nil
                return Reward(id: id, title: title ?? target.map { "\($0) 分钟奖励" } ?? "观看奖励",
                              minutes: minutes ?? integer(tierProgress?["cur_value"]),
                              target: target, status: integer(tier["status"] ?? tier["task_status"]), group: group)
            }
        }
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        return (value as? NSNumber)?.stringValue
    }

    private static func integer(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static func request(_ endpoint: String, query: [String: String] = [:], cookie: String = "") async throws -> ([String: Any], Date?) {
        var components = URLComponents(string: endpoint)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BiliError.badResponse }
        if json["code"] as? Int == -101 { throw BiliError.signedOut }
        guard json["code"] as? Int == 0, let payload = json["data"] as? [String: Any] else { throw BiliError.badResponse }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return (payload, response.value(forHTTPHeaderField: "Date").flatMap(formatter.date(from:)))
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

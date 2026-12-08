import Foundation
import os

public struct RoomInfo: Sendable, Equatable {
    public let roomID: Int
    public let title: String
    public let liveStatus: Int
    public let online: Int
    public let anchor: String
    public let anchorUID: Int64
    public let parentAreaID: Int
    public let areaID: Int
    public let message: String
    public let coverURL: URL?
    public let anchorFaceURL: URL?
    public let liveStartedAt: Date?

    public var isLive: Bool { liveStatus == 1 }

    public init(
        roomID: Int,
        title: String = "",
        liveStatus: Int = 0,
        online: Int = 0,
        anchor: String = "",
        anchorUID: Int64 = 0,
        parentAreaID: Int = 0,
        areaID: Int = 0,
        message: String = "",
        coverURL: URL? = nil,
        anchorFaceURL: URL? = nil,
        liveStartedAt: Date? = nil
    ) {
        self.roomID = roomID
        self.title = title
        self.liveStatus = liveStatus
        self.online = online
        self.anchor = anchor
        self.anchorUID = anchorUID
        self.parentAreaID = parentAreaID
        self.areaID = areaID
        self.message = message
        self.coverURL = coverURL
        self.anchorFaceURL = anchorFaceURL
        self.liveStartedAt = liveStartedAt
    }
}

public struct LoginInfo: Sendable, Equatable {
    public let loggedIn: Bool
    public let uname: String
    public let mid: Int64
    public let message: String

    public init(loggedIn: Bool, uname: String = "", mid: Int64 = 0, message: String = "") {
        self.loggedIn = loggedIn
        self.uname = uname
        self.mid = mid
        self.message = message
    }
}

public struct HeartbeatResponse: Sendable, Equatable {
    public let heartbeatInterval: Int?
    public let timestamp: Int?
    public let secretKey: String?
    public let secretRule: [Int]?

    public init(
        heartbeatInterval: Int? = nil,
        timestamp: Int? = nil,
        secretKey: String? = nil,
        secretRule: [Int]? = nil
    ) {
        self.heartbeatInterval = heartbeatInterval
        self.timestamp = timestamp
        self.secretKey = secretKey
        self.secretRule = secretRule
    }
}

public enum BilibiliAPIError: LocalizedError, Sendable, Equatable {
    case notLoggedIn(String)
    case missingCSRF
    case rateLimited(String)
    case alreadyClaimed(String)
    case httpStatus(Int, String)
    case apiError(Int, String)
    case invalidResponse(String)

    public var isRateLimited: Bool {
        if case .rateLimited = self { return true }
        let text = rawText
        return text.contains("请求频率过高") || text.contains("频率") || text.contains("稍后再试") || text.contains("操作太快")
    }

    public var isAlreadyClaimed: Bool {
        if case .alreadyClaimed = self { return true }
        let text = rawText
        return text.contains("已经领取") || text.contains("重复领取")
    }

    public var isTerminalClaimError: Bool {
        switch self {
        case .missingCSRF, .notLoggedIn:
            return true
        case .httpStatus(let code, _):
            return code == 412 || code == 429
        default:
            let lower = rawText.lowercased()
            return lower.contains("csrf") || isRateLimited
        }
    }

    public var friendlyDescription: String {
        switch self {
        case .missingCSRF:
            return "登录凭据不完整，请重新扫码登录"
        case .notLoggedIn:
            return "登录状态已失效，请重新登录"
        case .rateLimited:
            return "B 站请求过快，稍后会自动重试"
        case .alreadyClaimed:
            return "奖励已经领取"
        case .httpStatus(let code, let detail):
            let safe = BilibiliSigning.redactSecrets(detail)
            return safe.isEmpty ? "网络请求返回异常（\(code)）" : "请求失败（\(code)）：\(safe)"
        case .apiError(_, let message):
            if message.lowercased().contains("csrf") || message.contains("bili_jct") {
                return "登录凭据不完整，请重新扫码登录"
            }
            if isRateLimited { return "B 站请求过快，稍后会自动重试" }
            if message.contains("未登录") || message.contains("登录") {
                return "登录状态已失效，请重新登录"
            }
            let safe = BilibiliSigning.redactSecrets(message)
            return safe.isEmpty ? "B 站暂时未返回可用数据" : safe
        case .invalidResponse(let detail):
            let safe = BilibiliSigning.redactSecrets(detail)
            return safe.isEmpty ? "B 站返回数据异常，稍后重试" : safe
        }
    }

    public var errorDescription: String? { friendlyDescription }

    private var rawText: String {
        switch self {
        case .notLoggedIn(let msg), .rateLimited(let msg), .alreadyClaimed(let msg),
             .httpStatus(_, let msg), .apiError(_, let msg), .invalidResponse(let msg):
            return msg
        case .missingCSRF:
            return "csrf missing"
        }
    }
}

public enum BilibiliNetworkRetry: Sendable {
    public static let defaultDelays: [TimeInterval] = [0.4, 1.2]

    public static func isTransientTransportError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: nsError.code) {
        case .secureConnectionFailed,
             .timedOut,
             .networkConnectionLost,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .resourceUnavailable,
             .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    public static func run<T: Sendable>(
        delays: [TimeInterval] = defaultDelays,
        sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                guard attempt < delays.count,
                      !Task.isCancelled,
                      isTransientTransportError(error) else {
                    throw error
                }
                let delay = delays[attempt]
                attempt += 1
                try await sleep(delay)
                if Task.isCancelled { throw CancellationError() }
            }
        }
    }
}

public protocol BilibiliWatchClient: Sendable {
    func checkLogin() async throws -> LoginInfo
    func getRoomInfo(roomID: String) async throws -> RoomInfo
    func roomEntryAction(room: RoomInfo) async throws
    func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse
    func inRoomHeartbeat(
        room: RoomInfo,
        sequence: Int,
        interval: Int,
        ets: Int,
        secretKey: String,
        secretRule: [Int]
    ) async throws -> HeartbeatResponse
    func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult
    func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?)
    func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode]
    func claimActivityMissionReward(taskID: String) async throws
    func claimUserTaskRewards(upID: Int64, taskID: String?) async throws
    func close() async
}

actor SharedWBIKeyStore {
    private var cached: LiveBilibiliClient.CachedWBIKeys?
    private var inFlight: Task<LiveBilibiliClient.CachedWBIKeys, any Error>?
    private var generation: UInt64 = 0

    func getKeys(
        forceRefresh: Bool,
        now: Date,
        ttl: TimeInterval,
        fetch: @escaping @Sendable () async throws -> LiveBilibiliClient.CachedWBIKeys
    ) async throws -> LiveBilibiliClient.CachedWBIKeys {
        if !forceRefresh, let cached, cached.isValid(at: now, ttl: ttl) {
            return cached
        }
        if forceRefresh {
            cached = nil
        }
        if let existing = inFlight {
            try Task.checkCancellation()
            return try await existing.value
        }
        generation &+= 1
        let gen = generation
        let task = Task {
            try await fetch()
        }
        inFlight = task
        do {
            let fresh = try await task.value
            if generation == gen {
                cached = fresh
                inFlight = nil
            }
            return fresh
        } catch {
            if generation == gen {
                inFlight = nil
            }
            throw error
        }
    }

    func invalidate(matching failedKeys: LiveBilibiliClient.CachedWBIKeys? = nil) {
        if let failedKeys {
            guard cached == failedKeys else { return }
        }
        cached = nil
        if failedKeys == nil {
            generation &+= 1
            inFlight = nil
        }
    }
}

/// Bounded per-account `URLSession` & WBI-key pool preventing 200–1000 route sessions and redundant `/nav` bursts.
public final class BilibiliSessionPool: Sendable {
    public static let defaultMaxRouteSessions = 12

    private struct State: @unchecked Sendable {
        var baseConfiguration: URLSessionConfiguration?
        var controlSession: URLSession?
        var routeSessions: [URLSession] = []
        var nextRouteIndex: Int = 0
    }

    public let maxRouteSessions: Int
    private let state: OSAllocatedUnfairLock<State>
    let wbiKeyStore = SharedWBIKeyStore()
    private let nowProvider: @Sendable () -> Date
    private let customRequestExecutor: LiveBilibiliClient.RequestExecutor?

    public init(
        maxRouteSessions: Int = defaultMaxRouteSessions,
        configuration: URLSessionConfiguration? = nil
    ) {
        self.maxRouteSessions = min(max(maxRouteSessions, 1), 16)
        self.state = OSAllocatedUnfairLock(initialState: State(
            baseConfiguration: configuration?.copy() as? URLSessionConfiguration
        ))
        self.nowProvider = Date.init
        self.customRequestExecutor = nil
    }

    init(
        maxRouteSessions: Int = defaultMaxRouteSessions,
        now: @escaping @Sendable () -> Date = Date.init,
        requestExecutor: @escaping LiveBilibiliClient.RequestExecutor
    ) {
        self.maxRouteSessions = min(max(maxRouteSessions, 1), 16)
        self.state = OSAllocatedUnfairLock(initialState: State())
        self.nowProvider = now
        self.customRequestExecutor = requestExecutor
    }

    deinit {
        invalidateAll()
    }

    public var createdRouteSessionCount: Int {
        state.withLock { $0.routeSessions.count }
    }

    public var hasControlSession: Bool {
        state.withLock { $0.controlSession != nil }
    }

    func acquireControlSession() -> URLSession {
        state.withLock { state in
            if let existing = state.controlSession {
                return existing
            }
            let created = Self.makeSession(
                baseConfiguration: state.baseConfiguration,
                maxConnectionsPerHost: 4
            )
            state.controlSession = created
            return created
        }
    }

    func acquireRouteSession() -> URLSession {
        state.withLock { state in
            if state.routeSessions.count < maxRouteSessions {
                let created = Self.makeSession(
                    baseConfiguration: state.baseConfiguration,
                    maxConnectionsPerHost: 6
                )
                state.routeSessions.append(created)
                return created
            }
            let index = state.nextRouteIndex % state.routeSessions.count
            state.nextRouteIndex &+= 1
            return state.routeSessions[index]
        }
    }

    public func makeClient(
        cookieHeader: String,
        isWatchRoute: Bool,
        sessionBuvid: String = BilibiliSigning.makeSessionBuvid(),
        sessionDeviceUUID: String = BilibiliSigning.makeSessionDeviceUUID()
    ) -> LiveBilibiliClient {
        if let customRequestExecutor {
            return LiveBilibiliClient(
                cookieHeader: cookieHeader,
                sessionBuvid: sessionBuvid,
                sessionDeviceUUID: sessionDeviceUUID,
                now: nowProvider,
                wbiKeyStore: wbiKeyStore,
                requestExecutor: customRequestExecutor
            )
        }
        return LiveBilibiliClient(
            cookieHeader: cookieHeader,
            sessionBuvid: sessionBuvid,
            sessionDeviceUUID: sessionDeviceUUID,
            sessionPool: self,
            isWatchRoute: isWatchRoute
        )
    }

    public func invalidateRouteSessions() {
        let toInvalidate: [URLSession] = state.withLock { state in
            let sessions = state.routeSessions
            state.routeSessions.removeAll()
            state.nextRouteIndex = 0
            return sessions
        }
        for session in toInvalidate {
            session.invalidateAndCancel()
        }
    }

    public func invalidateAll() {
        let toInvalidate: [URLSession] = state.withLock { state in
            var sessions = state.routeSessions
            if let control = state.controlSession {
                sessions.append(control)
                state.controlSession = nil
            }
            state.routeSessions.removeAll()
            state.nextRouteIndex = 0
            return sessions
        }
        for session in toInvalidate {
            session.invalidateAndCancel()
        }
    }

    static func makeSession(
        baseConfiguration: URLSessionConfiguration?,
        maxConnectionsPerHost: Int
    ) -> URLSession {
        let config: URLSessionConfiguration
        if let copied = baseConfiguration?.copy() as? URLSessionConfiguration {
            config = copied
        } else {
            config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.httpMaximumConnectionsPerHost = maxConnectionsPerHost
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
        }
        return URLSession(configuration: config, delegate: BilibiliRedirectGuard(), delegateQueue: nil)
    }
}

public actor LiveBilibiliClient: BilibiliWatchClient {
    public static let desktopUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    static let wbiKeyTTL: TimeInterval = 4 * 3600

    typealias RequestExecutor = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    struct CachedWBIKeys: Sendable, Equatable {
        let imgKey: String
        let subKey: String
        let fetchedAt: Date
        let bilibiliDay: Date

        func isValid(at now: Date, ttl: TimeInterval) -> Bool {
            let age = now.timeIntervalSince(fetchedAt)
            return age >= 0 && age < ttl && ActivityParser.bilibiliDay(containing: now) == bilibiliDay
        }
    }

    private let cookieHeader: String
    private let cookieMap: [String: String]
    private let sessionBuvid: String
    private let sessionDeviceUUID: String
    private let session: URLSession?
    private let ownsSession: Bool
    private let sessionPool: BilibiliSessionPool?
    private let requestExecutor: RequestExecutor
    private let controlRequestExecutor: RequestExecutor
    private let nowProvider: @Sendable () -> Date
    private let wbiKeyStore: SharedWBIKeyStore
    private let closedState = OSAllocatedUnfairLock<Bool>(initialState: false)

    public init(
        cookieHeader: String,
        sessionBuvid: String = BilibiliSigning.makeSessionBuvid(),
        sessionDeviceUUID: String = BilibiliSigning.makeSessionDeviceUUID(),
        configuration: URLSessionConfiguration? = nil,
        sessionPool: BilibiliSessionPool? = nil,
        isWatchRoute: Bool = false
    ) {
        let normalized = BilibiliSigning.normalizedCookieHeader(cookieHeader)
        self.cookieHeader = normalized.header
        self.cookieMap = normalized.map
        self.sessionBuvid = sessionBuvid
        self.sessionDeviceUUID = sessionDeviceUUID
        self.sessionPool = sessionPool
        self.nowProvider = Date.init

        if let sessionPool {
            let borrowed = isWatchRoute
                ? sessionPool.acquireRouteSession()
                : sessionPool.acquireControlSession()
            self.session = borrowed
            self.ownsSession = false
            self.wbiKeyStore = sessionPool.wbiKeyStore
            self.requestExecutor = { [borrowed] request in
                try await borrowed.data(for: request)
            }
            self.controlRequestExecutor = { [sessionPool] request in
                let control = sessionPool.acquireControlSession()
                return try await control.data(for: request)
            }
        } else {
            let createdSession = BilibiliSessionPool.makeSession(
                baseConfiguration: configuration,
                maxConnectionsPerHost: 1
            )
            self.session = createdSession
            self.ownsSession = true
            self.wbiKeyStore = SharedWBIKeyStore()
            let exec: RequestExecutor = { [createdSession] request in
                try await createdSession.data(for: request)
            }
            self.requestExecutor = exec
            self.controlRequestExecutor = exec
        }
    }

    init(
        cookieHeader: String,
        sessionBuvid: String = BilibiliSigning.makeSessionBuvid(),
        sessionDeviceUUID: String = BilibiliSigning.makeSessionDeviceUUID(),
        configuration: URLSessionConfiguration,
        now: @escaping @Sendable () -> Date
    ) {
        let normalized = BilibiliSigning.normalizedCookieHeader(cookieHeader)
        self.cookieHeader = normalized.header
        self.cookieMap = normalized.map
        self.sessionBuvid = sessionBuvid
        self.sessionDeviceUUID = sessionDeviceUUID
        self.sessionPool = nil
        self.nowProvider = now
        let createdSession = BilibiliSessionPool.makeSession(
            baseConfiguration: configuration,
            maxConnectionsPerHost: 1
        )
        self.session = createdSession
        self.ownsSession = true
        self.wbiKeyStore = SharedWBIKeyStore()
        let exec: RequestExecutor = { [createdSession] request in
            try await createdSession.data(for: request)
        }
        self.requestExecutor = exec
        self.controlRequestExecutor = exec
    }

    init(
        cookieHeader: String,
        sessionBuvid: String = BilibiliSigning.makeSessionBuvid(),
        sessionDeviceUUID: String = BilibiliSigning.makeSessionDeviceUUID(),
        now: @escaping @Sendable () -> Date = Date.init,
        wbiKeyStore: SharedWBIKeyStore = SharedWBIKeyStore(),
        requestExecutor: @escaping RequestExecutor
    ) {
        let normalized = BilibiliSigning.normalizedCookieHeader(cookieHeader)
        self.cookieHeader = normalized.header
        self.cookieMap = normalized.map
        self.sessionBuvid = sessionBuvid
        self.sessionDeviceUUID = sessionDeviceUUID
        self.session = nil
        self.ownsSession = false
        self.sessionPool = nil
        self.requestExecutor = requestExecutor
        self.controlRequestExecutor = requestExecutor
        self.nowProvider = now
        self.wbiKeyStore = wbiKeyStore
    }

    deinit {
        let alreadyClosed = closedState.withLock { $0 }
        if ownsSession && !alreadyClosed {
            session?.invalidateAndCancel()
        }
    }

    public var csrf: String {
        cookieMap["bili_jct"] ?? ""
    }

    public func close() async {
        let shouldInvalidate = closedState.withLock { closed -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        if shouldInvalidate && ownsSession {
            session?.invalidateAndCancel()
        }
    }

    // MARK: - Login & Room

    public func checkLogin() async throws -> LoginInfo {
        let (payload, _) = try await getJSON(url: URL(string: "https://api.bilibili.com/x/web-interface/nav")!)
        let code = payload["code"]?.intValue ?? -1
        if code == -101 {
            return LoginInfo(loggedIn: false, message: "登录状态已过期，请重新登录")
        }
        if code != 0 {
            throw BilibiliAPIError.apiError(code, payload["message"]?.stringValue ?? "登录状态检查失败")
        }
        guard let data = payload["data"] else {
            return LoginInfo(loggedIn: false, message: "登录状态已过期，请重新登录")
        }
        guard data["isLogin"]?.boolValue == true else {
            return LoginInfo(loggedIn: false, message: "登录状态已过期，请重新登录")
        }
        return LoginInfo(
            loggedIn: true,
            uname: data["uname"]?.stringValue ?? "",
            mid: data["mid"]?.int64Value ?? 0,
            message: "已登录"
        )
    }

    public func getRoomInfo(roomID: String) async throws -> RoomInfo {
        guard let normalized = Bilibili.roomID(roomID) else {
            return RoomInfo(roomID: 0, message: "直播间号格式不正确，请填写纯数字房间号或 live.bilibili.com 链接")
        }
        let roomNum = Int(normalized) ?? 0
        var finalPayload: JSONValue = .object([:])
        var finalServerDate: Date?

        for signAttempt in 0..<2 {
            let (signed, usedKeys) = try await wbiSignedURLWithKeys(
                base: "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom",
                params: [("room_id", normalized), ("web_location", "444.8")]
            )
            let (payload, serverDate) = try await getJSON(url: signed, headers: liveHeaders(roomID: roomNum))
            let code = payload["code"]?.intValue ?? -1
            if Self.isWBIRejectionCode(code) {
                await wbiKeyStore.invalidate(matching: usedKeys)
                if signAttempt == 0 {
                    continue
                }
            }
            finalPayload = payload
            finalServerDate = serverDate
            break
        }

        let code = finalPayload["code"]?.intValue ?? -1
        guard code == 0 else {
            return RoomInfo(roomID: 0, message: finalPayload["message"]?.stringValue ?? "房间状态检查失败")
        }
        let data = finalPayload["data"] ?? .object([:])
        let room = data["room_info"] ?? data
        let anchorBase = data["anchor_info"]?["base_info"]
        let liveStatus = room["live_status"]?.intValue ?? 0
        let coverRaw = (room["cover"] ?? room["user_cover"] ?? room["keyframe"])?.stringValue
        let faceRaw = anchorBase?["face"]?.stringValue
        return RoomInfo(
            roomID: room["room_id"]?.intValue ?? 0,
            title: room["title"]?.stringValue ?? "",
            liveStatus: liveStatus,
            online: room["online"]?.intValue ?? 0,
            anchor: anchorBase?["uname"]?.stringValue ?? "",
            anchorUID: room["uid"]?.int64Value ?? anchorBase?["uid"]?.int64Value ?? 0,
            parentAreaID: room["parent_area_id"]?.intValue ?? 0,
            areaID: room["area_id"]?.intValue ?? 0,
            message: liveStatus == 1 ? "直播中" : "未开播",
            coverURL: BilibiliSigning.httpsMediaURL(coverRaw),
            anchorFaceURL: BilibiliSigning.httpsMediaURL(faceRaw),
            liveStartedAt: liveStatus == 1 ? Self.liveStartDate(in: room, now: finalServerDate ?? nowProvider()) : nil
        )
    }

    static func liveStartDate(in room: JSONValue, now: Date) -> Date? {
        if let timestamp = room["live_start_time"]?.int64Value, timestamp > 0 {
            let start = Date(timeIntervalSince1970: TimeInterval(timestamp))
            if start <= now { return start }
        }
        guard let text = room["live_time"]?.stringValue else { return nil }
        guard let start = BilibiliDateParsers.beijingDateTime.date(from: text), start <= now else { return nil }
        return start
    }

    // MARK: - x25Kn Watch Session Protocol

    public func roomEntryAction(room: RoomInfo) async throws {
        guard !csrf.isEmpty else { throw BilibiliAPIError.missingCSRF }
        let body = try JSONSerialization.data(withJSONObject: ["room_id": room.roomID, "platform": "pc"])
        var headers = liveHeaders(roomID: room.roomID)
        headers["Content-Type"] = "application/json"
        for signAttempt in 0..<2 {
            let (url, usedKeys) = try await wbiSignedURLWithKeys(
                base: "https://api.live.bilibili.com/xlive/web-room/v1/index/roomEntryAction",
                params: [("csrf", csrf)]
            )
            // Write API: do NOT retry on transport errors/timeouts; ONLY retry once on explicit WBI signature rejection (-352/-403).
            let (payload, _) = try await performJSONRequest(url: url, method: "POST", headers: headers, body: body)
            let code = payload["code"]?.intValue ?? -1
            if Self.isWBIRejectionCode(code) {
                await wbiKeyStore.invalidate(matching: usedKeys)
                if signAttempt == 0 {
                    continue
                }
            }
            _ = try extractData(from: payload)
            return
        }
    }

    public func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let params: [(String, String)] = [
            ("id", "[\(room.parentAreaID),\(room.areaID),0,\(room.roomID)]"),
            ("device", "[\"\(BilibiliSigning.jsonEscaped(sessionBuvid))\",\"\(BilibiliSigning.jsonEscaped(sessionDeviceUUID))\"]"),
            ("ruid", String(room.anchorUID)),
            ("ts", String(nowMs)),
            ("is_patch", "0"),
            ("heart_beat", "[]"),
            ("ua", Self.desktopUserAgent),
            ("web_location", "444.8"),
            ("csrf", csrf),
        ]
        let data = try await postWBIQueryWithRetry(
            base: "https://live-trace.bilibili.com/xlive/data-interface/v1/x25Kn/E",
            roomID: room.roomID,
            params: params,
            lite: true
        )
        return parseHeartbeatResponse(data)
    }

    public func inRoomHeartbeat(
        room: RoomInfo,
        sequence: Int,
        interval: Int,
        ets: Int,
        secretKey: String,
        secretRule: [Int]
    ) async throws -> HeartbeatResponse {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sign = BilibiliSigning.calcHeartbeatSign(
            parentID: room.parentAreaID,
            areaID: room.areaID,
            seqID: sequence,
            roomID: room.roomID,
            buvid: sessionBuvid,
            uuid: sessionDeviceUUID,
            ets: ets,
            time: interval,
            ts: nowMs,
            secretKey: secretKey,
            secretRule: secretRule
        )
        let params: [(String, String)] = [
            ("s", sign),
            ("id", "[\(room.parentAreaID),\(room.areaID),\(sequence),\(room.roomID)]"),
            ("device", "[\"\(BilibiliSigning.jsonEscaped(sessionBuvid))\",\"\(BilibiliSigning.jsonEscaped(sessionDeviceUUID))\"]"),
            ("ruid", String(room.anchorUID)),
            ("ets", String(ets)),
            ("benchmark", secretKey),
            ("time", String(interval)),
            ("ts", String(nowMs)),
            ("trackid", "-99998"),
            ("ua", Self.desktopUserAgent),
            ("web_location", "444.8"),
            ("csrf", csrf),
        ]
        let data = try await postWBIQueryWithRetry(
            base: "https://live-trace.bilibili.com/xlive/data-interface/v1/x25Kn/X",
            roomID: room.roomID,
            params: params,
            lite: true
        )
        return parseHeartbeatResponse(data)
    }

    // MARK: - Activity Discovery & Progress

    public func discoverLiveActivityTasks(roomID: String, activityURL: URL? = nil) async throws -> ActivityDiscoveryResult {
        guard let normalized = Bilibili.roomID(roomID) else {
            throw BilibiliAPIError.invalidResponse("直播间号格式不正确，无法自动获取任务 ID")
        }
        let targetURL: URL
        if let activityURL {
            guard let officialURL = Bilibili.officialURL(activityURL.absoluteString) else {
                throw BilibiliAPIError.invalidResponse("活动页须使用 HTTPS 的 B 站链接")
            }
            targetURL = officialURL
        } else {
            targetURL = Bilibili.roomURL(normalized)
        }
        var request = URLRequest(url: targetURL, timeoutInterval: 15)
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        // Do NOT send auth Cookie header when scraping public *.bilibili.com activity HTML pages.
        let (data, response) = try await BilibiliNetworkRetry.run { [controlRequestExecutor, request] in
            try await controlRequestExecutor(request)
        }
        guard let http = response as? HTTPURLResponse else {
            throw BilibiliAPIError.invalidResponse("活动页未返回有效响应")
        }
        guard (200..<300).contains(http.statusCode), let html = String(data: data, encoding: .utf8) else {
            if http.statusCode == 404 {
                throw BilibiliAPIError.httpStatus(
                    404,
                    activityURL == nil
                        ? "直播间 \(normalized) 不存在，请检查房间号是否正确"
                        : "活动页不存在，请检查链接是否正确"
                )
            }
            throw BilibiliAPIError.httpStatus(http.statusCode, "直播页请求失败")
        }
        let serverTime = Self.parseServerDate(from: http)?.timeIntervalSince1970
        guard let result = ActivityParser.discoverActivityTasks(in: html, serverTime: serverTime) else {
            throw BilibiliAPIError.invalidResponse("未在该页面发现掉落活动，可在设置中填写官方活动页或任务 ID")
        }
        return result
    }

    public func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
        let cleaned = taskIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return ([], [], nil) }
        var comps = URLComponents(string: "https://api.bilibili.com/x/task/totalv2")!
        comps.queryItems = [
            URLQueryItem(name: "task_ids", value: cleaned.joined(separator: ",")),
            URLQueryItem(name: "need_all_invited_info", value: "false"),
        ]
        let (payload, serverDate) = try await getJSON(url: comps.url!)
        let data = try extractData(from: payload)
        let normalized = ActivityParser.normalizeTotalV2Progress(data, queriedTaskIDs: cleaned)
        return (normalized.nodes, normalized.trackingIDs, serverDate?.timeIntervalSince1970)
    }

    public func getUserTaskProgress(upID: Int64, taskID: String? = nil) async throws -> [ActivityTaskNode] {
        var comps = URLComponents(string: "https://api.live.bilibili.com/xlive/app-ucenter/v1/userTask/GetUserTaskProgress")!
        var items = [URLQueryItem(name: "target_id", value: String(upID))]
        if let taskID, !taskID.isEmpty {
            items.append(URLQueryItem(name: "task_id", value: taskID))
        }
        comps.queryItems = items
        let (payload, _) = try await getJSON(url: comps.url!)
        let data = try extractData(from: payload)
        return ActivityParser.parseUserTaskProgress(data)
    }

    // MARK: - Claiming

    private func getActivityMissionInfo(taskID: String) async throws -> JSONValue {
        for signAttempt in 0..<2 {
            let (infoURL, usedKeys) = try await wbiSignedURLWithKeys(
                base: "https://api.bilibili.com/x/activity_components/mission/info",
                params: [("task_id", taskID)]
            )
            let (infoPayload, _) = try await getJSON(url: infoURL)
            let code = infoPayload["code"]?.intValue ?? -1
            if Self.isWBIRejectionCode(code) {
                await wbiKeyStore.invalidate(matching: usedKeys)
                if signAttempt == 0 {
                    continue
                }
            }
            return try extractData(from: infoPayload)
        }
        throw BilibiliAPIError.invalidResponse("获取活动任务信息失败，请稍后重试")
    }

    public func claimActivityMissionReward(taskID: String) async throws {
        guard !csrf.isEmpty else { throw BilibiliAPIError.missingCSRF }
        let info = try await getActivityMissionInfo(taskID: taskID)
        let reward = info["reward_info"]

        let formPairs: [(String, String)] = [
            ("task_id", taskID),
            ("activity_id", info["act_id"]?.stringValue ?? ""),
            ("activity_name", info["act_name"]?.stringValue ?? ""),
            ("task_name", info["task_name"]?.stringValue ?? ""),
            ("reward_name", reward?["award_name"]?.stringValue ?? ""),
            ("gaia_vtoken", info["gaia_vtoken"]?.stringValue ?? info["vtoken"]?.stringValue ?? ""),
            ("receive_from", "missionPage"),
            ("csrf", csrf),
            ("csrf_token", csrf),
        ]
        for signAttempt in 0..<2 {
            let (receiveURL, usedKeys) = try await wbiSignedURLWithKeys(
                base: "https://api.bilibili.com/x/activity_components/mission/receive",
                params: []
            )
            // Write API: only retry once on explicit WBI signature rejection (-352/-403), never on transport timeouts.
            let (payload, _) = try await postFormRaw(url: receiveURL, roomID: 0, form: formPairs)
            let code = payload["code"]?.intValue ?? -1
            if Self.isWBIRejectionCode(code) {
                await wbiKeyStore.invalidate(matching: usedKeys)
                if signAttempt == 0 {
                    continue
                }
            }
            _ = try extractData(from: payload)
            return
        }
    }

    public func claimUserTaskRewards(upID: Int64, taskID: String? = nil) async throws {
        guard !csrf.isEmpty else { throw BilibiliAPIError.missingCSRF }
        let endpoint = URL(string: "https://api.live.bilibili.com/xlive/app-ucenter/v1/userTask/UserTaskReceiveRewards")!
        var payloads: [[(String, String)]] = []
        if let taskID, !taskID.isEmpty {
            payloads.append([("target_id", String(upID)), ("task_id", taskID), ("csrf", csrf), ("csrf_token", csrf)])
            payloads.append([("up_id", String(upID)), ("task_id", taskID), ("csrf", csrf), ("csrf_token", csrf)])
            payloads.append([("uid", String(upID)), ("task_id", taskID), ("csrf", csrf), ("csrf_token", csrf)])
            payloads.append([("task_id", taskID), ("csrf", csrf), ("csrf_token", csrf)])
        }
        payloads.append([("target_id", String(upID)), ("csrf", csrf), ("csrf_token", csrf)])
        payloads.append([("up_id", String(upID)), ("csrf", csrf), ("csrf_token", csrf)])
        payloads.append([("uid", String(upID)), ("csrf", csrf), ("csrf_token", csrf)])

        var errors: [String] = []
        for form in payloads {
            do {
                _ = try await postForm(url: endpoint, roomID: 0, form: form)
                return
            } catch let error as BilibiliAPIError {
                if error.isAlreadyClaimed || error.isTerminalClaimError {
                    throw error
                }
                errors.append(error.friendlyDescription)
            }
        }
        throw BilibiliAPIError.apiError(-1, errors.joined(separator: "；"))
    }

    // MARK: - Internal Transport & WBI

    private func liveHeaders(roomID: Int, lite: Bool = false) -> [String: String] {
        let referer = lite
            ? "https://live.bilibili.com/blanc/\(roomID)?liteVersion=true"
            : (roomID > 0 ? "https://live.bilibili.com/\(roomID)" : "https://live.bilibili.com/")
        return [
            "Referer": referer,
            "Origin": "https://live.bilibili.com",
            "User-Agent": Self.desktopUserAgent,
            "Cookie": cookieHeader,
        ]
    }

    private func baseHeaders() -> [String: String] {
        [
            "Referer": "https://www.bilibili.com/",
            "Origin": "https://www.bilibili.com",
            "User-Agent": Self.desktopUserAgent,
            "Cookie": cookieHeader,
        ]
    }

    private static func isWBIRejectionCode(_ code: Int) -> Bool {
        code == -352 || code == -403
    }

    private static func shouldSkipWBIRefreshRetry(for error: Error) -> Bool {
        guard let apiError = error as? BilibiliAPIError else {
            return !BilibiliNetworkRetry.isTransientTransportError(error)
        }
        switch apiError {
        case .notLoggedIn, .missingCSRF, .rateLimited, .alreadyClaimed, .invalidResponse:
            return true
        case .httpStatus(let code, _):
            return code == 412 || code == 429 || code == 403 || code == 401
        case .apiError(let code, _):
            return code == -101 || apiError.isRateLimited
        }
    }

    private func getWBIKeys(forceRefresh: Bool = false) async throws -> CachedWBIKeys {
        let now = nowProvider()
        let navURL = URL(string: "https://api.bilibili.com/x/web-interface/nav")!
        let headers = baseHeaders()
        let controlExec = controlRequestExecutor
        let clock = nowProvider
        return try await wbiKeyStore.getKeys(forceRefresh: forceRefresh, now: now, ttl: Self.wbiKeyTTL) {
            let (payload, _) = try await BilibiliNetworkRetry.run {
                try await Self.performJSONRequest(
                    url: navURL,
                    method: "GET",
                    headers: headers,
                    body: nil,
                    executor: controlExec
                )
            }
            let wbiImg = payload["data"]?["wbi_img"]
            let imgKey = BilibiliSigning.extractWbiKey(from: wbiImg?["img_url"]?.stringValue ?? "")
            let subKey = BilibiliSigning.extractWbiKey(from: wbiImg?["sub_url"]?.stringValue ?? "")
            guard !imgKey.isEmpty && !subKey.isEmpty else {
                throw BilibiliAPIError.invalidResponse("获取 B 站接口校验信息失败，请稍后重试")
            }
            let fetchedAt = clock()
            return CachedWBIKeys(
                imgKey: imgKey,
                subKey: subKey,
                fetchedAt: fetchedAt,
                bilibiliDay: ActivityParser.bilibiliDay(containing: fetchedAt)
            )
        }
    }

    private func wbiSignedURLWithKeys(
        base: String,
        params: [(String, String)],
        forceRefreshKeys: Bool = false
    ) async throws -> (URL, CachedWBIKeys) {
        let keys = try await getWBIKeys(forceRefresh: forceRefreshKeys)
        let mixin = BilibiliSigning.mixinKey(imgKey: keys.imgKey, subKey: keys.subKey)
        let encodedQuery = BilibiliSigning.wbiSignedQuery(
            params: params,
            mixinKey: mixin,
            timestamp: Int(nowProvider().timeIntervalSince1970)
        )
        var comps = URLComponents(string: base)!
        comps.percentEncodedQuery = encodedQuery
        guard let url = comps.url else {
            throw BilibiliAPIError.invalidResponse("构造签名请求地址失败")
        }
        return (url, keys)
    }

    private func postWBIQueryWithRetry(
        base: String,
        roomID: Int,
        params: [(String, String)],
        lite: Bool
    ) async throws -> JSONValue {
        var lastError: Error?
        let retryDelaysNs: [UInt64] = [0, 350_000_000, 800_000_000]

        for signAttempt in 0..<2 {
            let (signedURL, usedKeys) = try await wbiSignedURLWithKeys(
                base: base,
                params: params
            )
            var headers = liveHeaders(roomID: roomID, lite: lite)
            headers["Content-Length"] = "0"

            var payload: JSONValue?
            for delayNs in retryDelaysNs {
                if delayNs > 0 {
                    try await Task.sleep(nanoseconds: delayNs)
                }
                do {
                    let (decoded, _) = try await performJSONRequest(
                        url: signedURL,
                        method: "POST",
                        headers: headers,
                        body: nil
                    )
                    payload = decoded
                    break
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                        throw error
                    }
                    lastError = error
                    // Inner loop MUST ONLY retry transient transport errors; never retry HTTP 412/403/429 or non-JSON risk-control responses.
                    guard BilibiliNetworkRetry.isTransientTransportError(error) else {
                        break
                    }
                }
            }

            if let payload {
                let code = payload["code"]?.intValue ?? -1
                if code == 0 {
                    return payload["data"] ?? .object([:])
                }
                let msg = payload["message"]?.stringValue ?? "接口返回异常"
                let apiError = classifyAPIError(code: code, message: msg)
                if Self.shouldSkipWBIRefreshRetry(for: apiError) {
                    throw apiError
                }
                if signAttempt == 0 {
                    await wbiKeyStore.invalidate(matching: usedKeys)
                    lastError = apiError
                    continue
                }
                if Self.isWBIRejectionCode(code) {
                    await wbiKeyStore.invalidate(matching: usedKeys)
                }
                throw apiError
            } else {
                if let lastError, Self.shouldSkipWBIRefreshRetry(for: lastError) {
                    throw lastError
                }
                if signAttempt == 0 {
                    await wbiKeyStore.invalidate(matching: usedKeys)
                }
            }
        }
        throw lastError ?? BilibiliAPIError.invalidResponse("直播间连接超时，稍后重试")
    }

    private func getJSON(url: URL, headers: [String: String]? = nil) async throws -> (JSONValue, Date?) {
        let resolvedHeaders = headers ?? baseHeaders()
        return try await BilibiliNetworkRetry.run {
            try await self.performJSONRequest(url: url, method: "GET", headers: resolvedHeaders, body: nil)
        }
    }

    private func postAndDecodeAPI(url: URL, headers: [String: String], body: Data?) async throws -> JSONValue {
        let (payload, _) = try await performJSONRequest(url: url, method: "POST", headers: headers, body: body)
        return try extractData(from: payload)
    }

    private func postFormRaw(url: URL, roomID: Int, form: [(String, String)]) async throws -> (JSONValue, Date?) {
        let encoded = form
            .map { "\(BilibiliSigning.rfc3986Encode($0.0))=\(BilibiliSigning.rfc3986Encode($0.1))" }
            .joined(separator: "&")
        var headers = liveHeaders(roomID: roomID)
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        return try await performJSONRequest(url: url, method: "POST", headers: headers, body: Data(encoded.utf8))
    }

    private func postForm(url: URL, roomID: Int, form: [(String, String)]) async throws -> JSONValue {
        let (payload, _) = try await postFormRaw(url: url, roomID: roomID, form: form)
        return try extractData(from: payload)
    }

    private func performJSONRequest(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data?
    ) async throws -> (JSONValue, Date?) {
        try await Self.performJSONRequest(
            url: url,
            method: method,
            headers: headers,
            body: body,
            executor: requestExecutor
        )
    }

    private static func performJSONRequest(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data?,
        executor: RequestExecutor
    ) async throws -> (JSONValue, Date?) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = body

        let (data, response) = try await executor(request)
        guard let http = response as? HTTPURLResponse else {
            throw BilibiliAPIError.invalidResponse("网络未返回有效响应，稍后重试")
        }
        if !(200..<300).contains(http.statusCode) {
            let rawPreview = String(data: data.prefix(240), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let preview = BilibiliSigning.redactSecrets(rawPreview)
            throw BilibiliAPIError.httpStatus(http.statusCode, preview)
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if !contentType.isEmpty && !contentType.lowercased().contains("json") {
            throw BilibiliAPIError.invalidResponse("B 站未返回有效数据，可能登录已过期或触发风控")
        }
        let foundation = try JSONSerialization.jsonObject(with: data)
        guard let json = JSONValue.from(foundation), json.objectValue != nil else {
            throw BilibiliAPIError.invalidResponse("B 站返回数据格式异常，稍后重试")
        }
        return (json, parseServerDate(from: http))
    }

    private func extractData(from payload: JSONValue) throws -> JSONValue {
        let code = payload["code"]?.intValue ?? -1
        let msg = payload["message"]?.stringValue ?? "接口返回异常"
        guard code == 0 else {
            throw classifyAPIError(code: code, message: msg)
        }
        return payload["data"] ?? .object([:])
    }

    private func classifyAPIError(code: Int, message: String) -> BilibiliAPIError {
        if code == -101 { return .notLoggedIn(message) }
        if message.contains("已经领取") || message.contains("重复领取") || code == 202031 {
            return .alreadyClaimed(message)
        }
        if message.contains("请求频率过高") || message.contains("频率") || message.contains("稍后再试") || message.contains("操作太快") {
            return .rateLimited(message)
        }
        return .apiError(code, message)
    }

    private func parseHeartbeatResponse(_ data: JSONValue) -> HeartbeatResponse {
        let rule = data["secret_rule"]?.arrayValue?.compactMap(\.intValue)
        return HeartbeatResponse(
            heartbeatInterval: data["heartbeat_interval"]?.intValue,
            timestamp: data["timestamp"]?.intValue,
            secretKey: data["secret_key"]?.stringValue,
            secretRule: rule?.isEmpty == false ? rule : nil
        )
    }

    private static func parseServerDate(from response: HTTPURLResponse) -> Date? {
        guard let header = response.value(forHTTPHeaderField: "Date") else { return nil }
        return BilibiliDateParsers.httpDate.date(from: header)
    }
}

final class LockedDateFormatter: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: DateFormatter

    init(dateFormat: String, timeZone: TimeZone) {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = Calendar(identifier: .gregorian)
        df.timeZone = timeZone
        df.dateFormat = dateFormat
        self.formatter = df
    }

    func date(from string: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return formatter.date(from: string)
    }
}

enum BilibiliDateParsers {
    static let httpDate = LockedDateFormatter(
        dateFormat: "EEE, dd MMM yyyy HH:mm:ss zzz",
        timeZone: TimeZone(secondsFromGMT: 0)!
    )
    static let beijingDateTime = LockedDateFormatter(
        dateFormat: "yyyy-MM-dd HH:mm:ss",
        timeZone: ActivityParser.bilibiliTimeZone
    )
}

private final class BilibiliRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let url = request.url, Bilibili.officialURL(url.absoluteString) != nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

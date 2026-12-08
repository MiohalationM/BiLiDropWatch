@testable import DropsCore
import Foundation
import os
import Testing

private enum MockHTTPOutcome: Sendable {
    case response(statusCode: Int, headers: [String: String], body: Data)
    case redirect(statusCode: Int, location: String, headers: [String: String] = [:], body: Data = Data())
    case failure(any Error)

    static func json(_ object: Any, statusCode: Int = 200, headers: [String: String] = [:]) -> MockHTTPOutcome {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = "application/json; charset=utf-8"
        }
        return .response(statusCode: statusCode, headers: merged, body: data)
    }

    static func html(_ text: String, statusCode: Int = 200, headers: [String: String] = [:]) -> MockHTTPOutcome {
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = "text/html; charset=utf-8"
        }
        return .response(statusCode: statusCode, headers: merged, body: Data(text.utf8))
    }
}

private final class MockHTTPProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> MockHTTPOutcome

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    static func install(_ handler: @escaping Handler) {
        handlerLock.withLock { $0 = handler }
    }

    static func reset() {
        handlerLock.withLock { $0 = nil }
    }

    static func makeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.waitsForConnectivity = false
        config.protocolClasses = [MockHTTPProtocol.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }

        do {
            let outcome = try handler(request)
            switch outcome {
            case let .response(statusCode, headers, body):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !body.isEmpty {
                    client?.urlProtocol(self, didLoad: body)
                }
                client?.urlProtocolDidFinishLoading(self)

            case let .redirect(statusCode, location, headers, body):
                var merged = headers
                merged["Location"] = location
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: merged
                )!
                guard let targetURL = URL(string: location) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                var redirected = URLRequest(url: targetURL)
                redirected.httpMethod = request.httpMethod
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                // If URLSession's delegate approves the redirect, it calls stopLoading() and starts the new request.
                // If the delegate blocks the redirect (completionHandler(nil)), URLSession waits for the original
                // protocol to finish delivering the 3xx response.
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                    guard let self, !self.stopped.withLock({ $0 }) else { return }
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    if !body.isEmpty {
                        self.client?.urlProtocol(self, didLoad: body)
                    }
                    self.client?.urlProtocolDidFinishLoading(self)
                }

            case let .failure(error):
                client?.urlProtocol(self, didFailWithError: error)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}

private final class ProtocolVirtualClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: Date {
        lock.withLock { $0 }
    }

    func set(_ date: Date) {
        lock.withLock { $0 = date }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private func beijingDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
    var comps = DateComponents()
    comps.calendar = Calendar(identifier: .gregorian)
    comps.timeZone = ActivityParser.bilibiliTimeZone
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    return comps.date!
}

private func wbiNavPayload(imgKey: String, subKey: String) -> [String: Any] {
    [
        "code": 0,
        "data": [
            "isLogin": true,
            "uname": "测试号",
            "mid": 1001,
            "wbi_img": [
                "img_url": "https://i0.hdslb.com/bfs/wbi/\(imgKey).png",
                "sub_url": "https://i0.hdslb.com/bfs/wbi/\(subKey).png",
            ],
        ],
    ]
}

@Suite(.serialized)
struct CoreProtocolAndPollingTests {

    @Test func liveBilibiliClientURLProtocolWBIRefreshesAfterTTLAndMidnight() async throws {
        defer { MockHTTPProtocol.reset() }
        let clock = ProtocolVirtualClock(beijingDate(year: 2026, month: 12, day: 2, hour: 10, minute: 0))
        let state = OSAllocatedUnfairLock(initialState: (navCalls: 0, roomCalls: 0))

        MockHTTPProtocol.install { request in
            let path = request.url?.path ?? ""
            if path == "/x/web-interface/nav" {
                let count = state.withLock { s -> Int in
                    s.navCalls += 1
                    return s.navCalls
                }
                return .json(wbiNavPayload(
                    imgKey: String(repeating: "\(count)", count: 32),
                    subKey: String(repeating: "b", count: 32)
                ))
            }
            if path == "/xlive/web-room/v1/index/getInfoByRoom" {
                state.withLock { $0.roomCalls += 1 }
                return .json([
                    "code": 0,
                    "data": [
                        "room_info": [
                            "room_id": 23612045,
                            "uid": 9988,
                            "live_status": 1,
                            "title": "协议单测直播间",
                            "parent_area_id": 2,
                            "area_id": 100,
                        ],
                    ],
                ])
            }
            return .failure(URLError(.unsupportedURL))
        }

        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=tok; bili_jct=csrf123; DedeUserID=1001",
            configuration: MockHTTPProtocol.makeConfiguration(),
            now: { clock.now }
        )
        defer { Task { await client.close() } }

        let first = try await client.getRoomInfo(roomID: "23612045")
        #expect(first.roomID == 23612045)
        #expect(state.withLock { $0.navCalls } == 1)

        // Within 4h TTL and same UTC+8 day: must reuse cached WBI keys.
        clock.advance(by: 3 * 3600 + 30 * 60)
        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(state.withLock { $0.navCalls } == 1)

        // Past 4h TTL on same day: must refresh WBI keys.
        clock.advance(by: 35 * 60)
        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(state.withLock { $0.navCalls } == 2)

        // Move to 23:50 UTC+8 (> 4h after 14:05 -> refresh #3), then cross midnight by 15 minutes (< 4h -> refresh #4).
        clock.set(beijingDate(year: 2026, month: 12, day: 2, hour: 23, minute: 50))
        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(state.withLock { $0.navCalls } == 3)

        clock.set(beijingDate(year: 2026, month: 12, day: 3, hour: 0, minute: 5))
        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(state.withLock { $0.navCalls } == 4)
        #expect(state.withLock { $0.roomCalls } == 5)
    }

    @Test(arguments: [412, 403])
    func liveBilibiliClientURLProtocolDoesNotRetryHTTP412Or403OnWBIHeartbeat(statusCode: Int) async throws {
        defer { MockHTTPProtocol.reset() }
        let counts = OSAllocatedUnfairLock(initialState: (nav: 0, enter: 0))

        MockHTTPProtocol.install { request in
            let path = request.url?.path ?? ""
            if path == "/x/web-interface/nav" {
                counts.withLock { $0.nav += 1 }
                return .json(wbiNavPayload(
                    imgKey: String(repeating: "a", count: 32),
                    subKey: String(repeating: "b", count: 32)
                ))
            }
            if path == "/xlive/data-interface/v1/x25Kn/E" {
                counts.withLock { $0.enter += 1 }
                return .response(
                    statusCode: statusCode,
                    headers: ["Content-Type": "text/plain"],
                    body: Data("blocked by risk control".utf8)
                )
            }
            return .failure(URLError(.unsupportedURL))
        }

        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=tok; bili_jct=csrf123; DedeUserID=1001",
            configuration: MockHTTPProtocol.makeConfiguration()
        )
        defer { Task { await client.close() } }

        let room = RoomInfo(roomID: 23612045, liveStatus: 1, anchorUID: 9988, parentAreaID: 2, areaID: 100)
        do {
            _ = try await client.enterRoomHeartbeat(room: room)
            Issue.record("Expected HTTP \(statusCode) error without retry")
        } catch let error as BilibiliAPIError {
            if case .httpStatus(let code, _) = error {
                #expect(code == statusCode)
            } else {
                Issue.record("Unexpected BilibiliAPIError: \(error)")
            }
        }

        let recorded = counts.withLock { $0 }
        #expect(recorded.nav == 1)
        #expect(recorded.enter == 1)
    }

    @Test func liveBilibiliClientURLProtocolStopsUserClaimOnTerminalErrors() async throws {
        defer { MockHTTPProtocol.reset() }

        enum CaseKind: Sendable {
            case notLoggedIn
            case http412
            case http429
        }

        for kind in [CaseKind.notLoggedIn, .http412, .http429] {
            let postCount = OSAllocatedUnfairLock(initialState: 0)
            MockHTTPProtocol.install { request in
                guard request.url?.path == "/xlive/app-ucenter/v1/userTask/UserTaskReceiveRewards" else {
                    return .failure(URLError(.unsupportedURL))
                }
                postCount.withLock { $0 += 1 }
                switch kind {
                case .notLoggedIn:
                    return .json(["code": -101, "message": "账号未登录"])
                case .http412:
                    return .response(statusCode: 412, headers: ["Content-Type": "text/plain"], body: Data("风控拦截".utf8))
                case .http429:
                    return .response(statusCode: 429, headers: ["Content-Type": "text/plain"], body: Data("请求过快".utf8))
                }
            }

            let client = LiveBilibiliClient(
                cookieHeader: "SESSDATA=tok; bili_jct=csrf123; DedeUserID=1001",
                configuration: MockHTTPProtocol.makeConfiguration()
            )
            defer { Task { await client.close() } }

            do {
                try await client.claimUserTaskRewards(upID: 777, taskID: "task-1")
                Issue.record("Expected terminal error for \(kind)")
            } catch let error as BilibiliAPIError {
                switch (kind, error) {
                case (.notLoggedIn, .notLoggedIn):
                    break
                case (.http412, .httpStatus(412, _)):
                    break
                case (.http429, .httpStatus(429, _)):
                    break
                default:
                    Issue.record("Unexpected error \(error) for \(kind)")
                }
            }
            #expect(postCount.withLock { $0 } == 1)
        }
    }

    @Test func liveBilibiliClientURLProtocolRedirectGuardAllowsOfficialAndBlocksExternal() async throws {
        defer { MockHTTPProtocol.reset() }

        let activityHTML = """
        <html><script>
        window.__BILIACT_EVAPAGEDATA__ = {
            tasklist: [{
                task_id: 'act-parent-1',
                task_name: '观看直播 30 分钟',
                check_points: [{ sid: 'cp-1', task_id: 'act-cp-1', limit: 30, award_name: '限定道具' }]
            }]
        };
        </script></html>
        """

        // 1. Official HTTPS redirect to live.bilibili.com must succeed and never send Cookie header.
        let allowedTrace = OSAllocatedUnfairLock(initialState: (urls: [String](), cookieHeaders: [String?]()))
        MockHTTPProtocol.install { request in
            let urlStr = request.url?.absoluteString ?? ""
            let cookie = request.value(forHTTPHeaderField: "Cookie")
            allowedTrace.withLock {
                $0.urls.append(urlStr)
                $0.cookieHeaders.append(cookie)
            }
            if urlStr == "https://live.bilibili.com/23612045" {
                return .redirect(statusCode: 302, location: "https://live.bilibili.com/blanc/23612045")
            }
            if urlStr == "https://live.bilibili.com/blanc/23612045" {
                return .html(activityHTML)
            }
            return .failure(URLError(.unsupportedURL))
        }

        let clientAllowed = LiveBilibiliClient(
            cookieHeader: "SESSDATA=secret123; bili_jct=csrf456; DedeUserID=1001",
            configuration: MockHTTPProtocol.makeConfiguration()
        )
        defer { Task { await clientAllowed.close() } }

        let discovered = try await clientAllowed.discoverLiveActivityTasks(roomID: "23612045")
        #expect(discovered.trackingTaskIDs.contains("act-parent-1"))
        #expect(discovered.claimTaskIDs.contains("act-cp-1"))
        let allowedLog = allowedTrace.withLock { $0 }
        #expect(allowedLog.urls == ["https://live.bilibili.com/23612045", "https://live.bilibili.com/blanc/23612045"])
        #expect(allowedLog.cookieHeaders.allSatisfy { $0 == nil })

        // 2. Redirect to external host must be blocked by BilibiliRedirectGuard (never hit evil.example.com).
        let blockedHosts = OSAllocatedUnfairLock(initialState: [String]())
        MockHTTPProtocol.install { request in
            let host = request.url?.host ?? ""
            blockedHosts.withLock { $0.append(host) }
            if host == "live.bilibili.com" {
                return .redirect(statusCode: 302, location: "https://evil.example.com/phish")
            }
            return .html("should never be loaded")
        }

        let clientBlocked = LiveBilibiliClient(
            cookieHeader: "SESSDATA=secret123; bili_jct=csrf456; DedeUserID=1001",
            configuration: MockHTTPProtocol.makeConfiguration()
        )
        defer { Task { await clientBlocked.close() } }

        do {
            _ = try await clientBlocked.discoverLiveActivityTasks(roomID: "23612045")
            Issue.record("Expected external redirect to fail with 302 status")
        } catch let error as BilibiliAPIError {
            if case .httpStatus(let code, _) = error {
                #expect(code == 302)
            } else {
                Issue.record("Expected .httpStatus(302, ...), got \(error)")
            }
        }
        let hosts = blockedHosts.withLock { $0 }
        #expect(hosts == ["live.bilibili.com"])
        #expect(!hosts.contains("evil.example.com"))
    }

    @Test func liveBilibiliClientURLProtocolRedactsSecretsAndBilibiliAccountDelegates() async throws {
        defer { MockHTTPProtocol.reset() }

        let leakedBody = "error: Cookie: SESSDATA=topSecretSess99; bili_jct=topSecretCsrf88; csrf=topSecretCsrf88"
        MockHTTPProtocol.install { request in
            if request.url?.path == "/x/web-interface/nav" {
                return .response(statusCode: 500, headers: ["Content-Type": "text/plain"], body: Data(leakedBody.utf8))
            }
            return .failure(URLError(.unsupportedURL))
        }

        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=topSecretSess99; bili_jct=topSecretCsrf88",
            configuration: MockHTTPProtocol.makeConfiguration()
        )
        defer { Task { await client.close() } }

        do {
            _ = try await client.checkLogin()
            Issue.record("Expected HTTP 500 error")
        } catch let error as BilibiliAPIError {
            if case .httpStatus(500, let preview) = error {
                #expect(!preview.contains("topSecretSess99"))
                #expect(!preview.contains("topSecretCsrf88"))
                #expect(preview.contains("[REDACTED]"))
                #expect(!error.friendlyDescription.contains("topSecretSess99"))
                #expect(!error.friendlyDescription.contains("topSecretCsrf88"))
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // Verify Bilibili.account(cookie:configuration:) delegates to LiveBilibiliClient.checkLogin().
        MockHTTPProtocol.install { _ in
            .json([
                "code": 0,
                "data": ["isLogin": true, "mid": 556677, "uname": "测试UP主"],
            ])
        }
        let account = try await Bilibili.account(
            cookie: "SESSDATA=ok; bili_jct=csrf",
            configuration: MockHTTPProtocol.makeConfiguration()
        )
        #expect(account == Account(id: 556677, name: "测试UP主"))

        MockHTTPProtocol.install { _ in
            .json(["code": -101, "message": "账号未登录"])
        }
        await #expect(throws: BiliError.signedOut) {
            _ = try await Bilibili.account(
                cookie: "SESSDATA=expired; bili_jct=csrf",
                configuration: MockHTTPProtocol.makeConfiguration()
            )
        }
    }

    @Test func accountPollingDeduplicatesLimitsConcurrencyAndRespectsCancellation() async throws {
        let tracker = OSAllocatedUnfairLock(initialState: (active: 0, maxActive: 0, fetched: [Int64]()))
        let receivedBox = OSAllocatedUnfairLock(initialState: [Int64: String]())

        await AccountPolling.run(
            accounts: [1, 2, 1, 3, 2, 4, 5, 4],
            limit: 2,
            fetch: { uid in
                tracker.withLock { state in
                    state.active += 1
                    state.maxActive = max(state.maxActive, state.active)
                    state.fetched.append(uid)
                }
                try? await Task.sleep(nanoseconds: 15_000_000)
                tracker.withLock { state in
                    state.active -= 1
                }
                return "ok-\(uid)"
            },
            receive: { uid, value in
                MainActor.assertIsolated()
                receivedBox.withLock { $0[uid] = value }
            }
        )

        let stats = tracker.withLock { $0 }
        #expect(stats.active == 0)
        #expect(stats.maxActive <= 2)
        #expect(stats.fetched.count == 5)
        #expect(Set(stats.fetched) == Set([1, 2, 3, 4, 5]))
        let received = receivedBox.withLock { $0 }
        #expect(received == [1: "ok-1", 2: "ok-2", 3: "ok-3", 4: "ok-4", 5: "ok-5"])

        // Verify cancellation stops scheduling additional accounts cleanly.
        let startedCount = OSAllocatedUnfairLock(initialState: 0)
        let cancelledReceived = OSAllocatedUnfairLock(initialState: [Int64]())
        let pollTask = Task {
            await AccountPolling.run(
                accounts: [10, 20, 30, 40, 50],
                limit: 1,
                fetch: { uid in
                    startedCount.withLock { $0 += 1 }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    return uid
                },
                receive: { uid, _ in
                    cancelledReceived.withLock { $0.append(uid) }
                }
            )
        }
        for _ in 0..<100 {
            if startedCount.withLock({ $0 }) >= 1 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        pollTask.cancel()
        await pollTask.value
        #expect(startedCount.withLock { $0 } == 1)
        #expect(cancelledReceived.withLock { $0 }.isEmpty)
    }

    @Test func parseUserTaskProgressHandlesGenericNoIDSurrogateEmojiAndOversizedFloats() throws {
        let jsSource = """
        {
            list: [
                {
                    task_id: 'explicit-42',
                    task_name: '每日观看任务',
                    cur_value: 20,
                    limit: 60,
                    can_receive: false,
                    receive_status: 0
                },
                {
                    task_name: '观看直播\\uD83C\\uDF89领取\\uD83C\\uDF81',
                    award_name: '专属礼盒\\uD83D\\uDE80',
                    progress: 30,
                    target: 30,
                    can_receive: true,
                    receive_status: 1
                },
                {
                    task_id: 'huge-float-task',
                    task_name: '极端数值测试',
                    cur_value: 1e25,
                    limit: +Infinity,
                    status: -NaN,
                    is_receive: true
                }
            ]
        }
        """

        let parsed = try #require(JSObjectParser.parse(jsSource))
        let nodes = ActivityParser.parseUserTaskProgress(parsed)
        #expect(nodes.count == 3)

        let explicit = nodes[0]
        #expect(explicit.id == "explicit-42")
        #expect(explicit.rawTaskID == "explicit-42")
        #expect(explicit.isActivityTask == false)
        #expect(explicit.current == 20)
        #expect(explicit.target == 60)
        #expect(explicit.isClaimable == false)

        let generic = nodes[1]
        #expect(generic.id == "generic-1")
        #expect(generic.rawTaskID == nil)
        #expect(generic.isActivityTask == false)
        #expect(generic.taskName == "观看直播🎉领取🎁")
        #expect(generic.current == 30)
        #expect(generic.target == 30)
        #expect(generic.isClaimable == true)

        let huge = nodes[2]
        #expect(huge.id == "huge-float-task")
        #expect(huge.rawTaskID == "huge-float-task")
        #expect(huge.isReceived == true)
        // Oversized float 1e25 must never trap when formatted or converted.
        let hugeCurrent = try #require(huge.current)
        #expect(hugeCurrent == 1e25)
        #expect(huge.target == nil)
        #expect(!ActivityParser.formatMinutes(hugeCurrent).isEmpty)
        #expect(parsed["list"]?.arrayValue?[2]["cur_value"]?.intValue == nil)
        #expect(parsed["list"]?.arrayValue?[2]["cur_value"]?.int64Value == nil)
    }

    @Test func claimCompletedTasksAndWaitCompletesForSingleAndMultiAccountWatchers() async {
        final class ClaimStubClient: BilibiliWatchClient, @unchecked Sendable {
            let reward: ActivityTaskNode
            let claimedIDs = OSAllocatedUnfairLock(initialState: [String]())

            init(reward: ActivityTaskNode) {
                self.reward = reward
            }

            func checkLogin() async throws -> LoginInfo {
                LoginInfo(loggedIn: true, uname: "测试号", mid: 1)
            }
            func getRoomInfo(roomID: String) async throws -> RoomInfo {
                RoomInfo(roomID: 23612045, title: "T", liveStatus: 1, anchorUID: 999, parentAreaID: 2, areaID: 100)
            }
            func roomEntryAction(room: RoomInfo) async throws {}
            func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
                HeartbeatResponse(heartbeatInterval: 60, timestamp: 100, secretKey: "k", secretRule: [2])
            }
            func inRoomHeartbeat(room: RoomInfo, sequence: Int, interval: Int, ets: Int, secretKey: String, secretRule: [Int]) async throws -> HeartbeatResponse {
                HeartbeatResponse(heartbeatInterval: 60, timestamp: 160, secretKey: "k", secretRule: [2])
            }
            func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
                ActivityDiscoveryResult(tasks: [reward], trackingTaskIDs: [reward.trackingID], claimTaskIDs: [reward.id], groups: [], serverTime: nil)
            }
            func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
                ([reward], [reward.trackingID], nil)
            }
            func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] { [] }
            func claimActivityMissionReward(taskID: String) async throws {
                try? await Task.sleep(nanoseconds: 15_000_000)
                claimedIDs.withLock { $0.append(taskID) }
            }
            func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {}
            func close() async {}
        }

        let reward = ActivityTaskNode(
            id: "cp-formal-1",
            parentTaskID: "p-formal-1",
            taskName: "观看直播 30 分钟",
            awardName: "测试奖励",
            current: 30,
            target: 30,
            taskStatus: 2
        )
        let fast = WatchTimingConfig(
            watchStartInterval: 0.001,
            reconnectBackoff: 0.005,
            waitingLiveRetry: 0.005,
            claimSubmitDelay: 0,
            claimRateLimitDelay: 0.005
        )

        let singleStub = ClaimStubClient(reward: reward)
        let singleWatcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "单号",
                cookie: "SESSDATA=a; DedeUserID=1; bili_jct=c",
                roomID: "23612045",
                autoClaim: false
            ),
            timing: fast,
            clientFactory: { _, _ in singleStub }
        )

        await singleWatcher.claimCompletedTasksAndWait()
        #expect(singleStub.claimedIDs.withLock { $0 } == ["cp-formal-1"])

        let stubA = ClaimStubClient(reward: reward)
        let stubB = ClaimStubClient(reward: reward)
        let multi = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=a; DedeUserID=1; bili_jct=c", roomID: "23612045", autoClaim: false),
                WatchOptions(accountID: 2, accountName: "B", cookie: "SESSDATA=b; DedeUserID=2; bili_jct=c", roomID: "23612045", autoClaim: false),
            ],
            staggerSeconds: 0,
            timing: fast,
            clientFactory: { cookie, _ in
                cookie.contains("DedeUserID=1") ? stubA : stubB
            }
        )

        await multi.claimCompletedTasksAndWait(accountIDs: [2])
        // Must have completed on the child watcher immediately upon return, without extra polling!
        let claimsA = stubA.claimedIDs.withLock { $0 }
        let claimsB = stubB.claimedIDs.withLock { $0 }
        _ = await multi.stop()
        #expect(claimsA.isEmpty)
        #expect(claimsB == ["cp-formal-1"])
    }
}

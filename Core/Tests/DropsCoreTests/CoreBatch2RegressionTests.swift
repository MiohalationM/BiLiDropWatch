@testable import DropsCore
import Foundation
import os
import Testing

// MARK: - Helpers

private func makeJSONHTTP(url: URL, statusCode: Int = 200, contentType: String = "application/json; charset=utf-8", body: String) -> (Data, URLResponse) {
    let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": contentType]
    )!
    return (Data(body.utf8), response)
}

private actor Batch2Gate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { cont in
            if released {
                cont.resume()
            } else {
                waiters.append(cont)
            }
        }
    }

    func open() {
        guard !released else { return }
        released = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume() }
    }
}

private func waitUntilCondition(
    iterations: Int = 250,
    delayMs: UInt64 = 10,
    _ condition: () async -> Bool
) async throws -> Bool {
    for _ in 0..<iterations {
        if await condition() { return true }
        try await Task.sleep(nanoseconds: delayMs * 1_000_000)
    }
    return await condition()
}

// MARK: - Suite

@Suite("Core Batch 2 Performance, Anti-Risk-Control, Parsing, Privacy & URL/Action Regressions")
struct CoreBatch2RegressionTests {

    // MARK: 1. URLSession Pooling, Single-Flight WBI, External Feed Client Close & ConnectionStartPacer Bulk Cancel

    @Test func sessionPoolBoundsRouteSessionsAndCoalescesConcurrentNavRequests() async throws {
        // 1. Bounded route session pool: 60 route clients must allocate at most `maxRouteSessions` URLSessions
        let pool = BilibiliSessionPool(maxRouteSessions: 8)
        var routeClients: [LiveBilibiliClient] = []
        for _ in 0..<60 {
            routeClients.append(pool.makeClient(cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1", isWatchRoute: true))
        }
        #expect(pool.createdRouteSessionCount == 8)
        // Closing a borrowed route client must NOT tear down the shared pool
        await routeClients[0].close()
        #expect(pool.createdRouteSessionCount == 8)
        pool.invalidateRouteSessions()
        #expect(pool.createdRouteSessionCount == 0)

        // 2. Single-flight WBI key coalescing across 40 concurrent route clients sharing one pool
        actor NavCounter {
            var navCalls = 0
            var roomCalls = 0
            func recordNav() async -> Int {
                navCalls += 1
                try? await Task.sleep(nanoseconds: 15_000_000)
                return navCalls
            }
            func recordRoom() { roomCalls += 1 }
        }
        let counter = NavCounter()
        let mockPool = BilibiliSessionPool(
            maxRouteSessions: 8,
            requestExecutor: { request in
                let url = request.url!
                if url.path.contains("/x/web-interface/nav") {
                    _ = await counter.recordNav()
                    let hex = String(repeating: "a", count: 32)
                    return makeJSONHTTP(
                        url: url,
                        body: #"{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\#(hex).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\#(hex).png"}}}"#
                    )
                }
                await counter.recordRoom()
                return makeJSONHTTP(
                    url: url,
                    body: #"{"code":0,"data":{"room_info":{"room_id":23612045,"title":"Live","live_status":1,"uid":99,"parent_area_id":13,"area_id":561}}}"#
                )
            }
        )

        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<40 {
                let client = mockPool.makeClient(cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1", isWatchRoute: true)
                group.addTask {
                    let info = try await client.getRoomInfo(roomID: "23612045")
                    await client.close()
                    return info.roomID
                }
            }
            for try await roomID in group {
                #expect(roomID == 23_612_045)
            }
        }
        #expect(await counter.navCalls == 1)
        #expect(await counter.roomCalls == 40)
    }

    @Test func liveBilibiliClientAcceptsInjectedConfigurationAndDeinitIsSafe() async {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 7
        var client: LiveBilibiliClient? = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=c",
            configuration: config
        )
        #expect(await client?.csrf == "c")
        // Dropping client without calling close() triggers deinit backstop cleanly
        client = nil
        #expect(client == nil)
    }

    @Test func externalRoomFeedGuardLoopClosesInitialLoginClientBeforeParking() async throws {
        actor CloseTracker {
            var loginClientClosed = false
            var loginChecked = false
            func markLoginChecked() { loginChecked = true }
            func markClosed() { loginClientClosed = true }
        }
        final class TrackingClient: BilibiliWatchClient, @unchecked Sendable {
            let tracker: CloseTracker
            init(tracker: CloseTracker) { self.tracker = tracker }
            func checkLogin() async throws -> LoginInfo {
                await tracker.markLoginChecked()
                return LoginInfo(loggedIn: true, uname: "User", mid: 1)
            }
            func getRoomInfo(roomID: String) async throws -> RoomInfo { RoomInfo(roomID: 23_612_045, liveStatus: 0) }
            func roomEntryAction(room: RoomInfo) async throws {}
            func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse { HeartbeatResponse() }
            func inRoomHeartbeat(room: RoomInfo, sequence: Int, interval: Int, ets: Int, secretKey: String, secretRule: [Int]) async throws -> HeartbeatResponse { HeartbeatResponse() }
            func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult { ActivityDiscoveryResult(tasks: [], trackingTaskIDs: [], claimTaskIDs: [], groups: [], serverTime: nil) }
            func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) { ([], [], nil) }
            func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] { [] }
            func claimActivityMissionReward(taskID: String) async throws {}
            func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {}
            func close() async { await tracker.markClosed() }
        }

        let tracker = CloseTracker()
        let pacer = ConnectionStartPacer(interval: 0.001, now: { 0 }, sleep: { _ in })
        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s", roomID: "23612045"),
            timing: WatchTimingConfig(watchStartInterval: 0.001),
            clientFactory: { _, _ in TrackingClient(tracker: tracker) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) },
            connectionStartPacer: pacer,
            usesExternalRoomFeed: true
        )

        await watcher.start()
        let closedWhileRunning = try await waitUntilCondition {
            let checked = await tracker.loginChecked
            let closed = await tracker.loginClientClosed
            return checked && closed
        }
        #expect(closedWhileRunning)
        #expect(await watcher.snapshot(includeWorkers: false).running == true)

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func connectionStartPacerCancelAllCancelsAccountWaitersRespectsGenerationAndStopsDrainTask() async throws {
        let gate = Batch2Gate()
        let sleepStarted = Batch2Gate()
        let pacer = ConnectionStartPacer(
            interval: 10.0,
            now: { 100.0 },
            sleep: { _ in
                await sleepStarted.open()
                await gate.wait()
                try Task.checkCancellation()
            }
        )

        // First call succeeds immediately and sets lastStart = 100.0
        try await pacer.waitForTurn(accountID: 1, generation: 1)

        // Enqueue 3 waiters: account 1 gen 1, account 1 gen 2, account 2 gen 1
        let t1Gen1 = Task { try await pacer.waitForTurn(accountID: 1, generation: 1) }
        let t1Gen2 = Task { try await pacer.waitForTurn(accountID: 1, generation: 2) }
        let t2Gen1 = Task { try await pacer.waitForTurn(accountID: 2, generation: 1) }

        await sleepStarted.wait()
        let allQueued = try await waitUntilCondition {
            await pacer.totalPendingWaiters == 3
        }
        #expect(allQueued)
        #expect(await pacer.hasActiveDrainTask == true)

        // Cancel only account 1 upToGeneration: 1 -> cancels t1Gen1, keeps t1Gen2 and t2Gen1
        await pacer.cancelAll(accountID: 1, upToGeneration: 1)
        do {
            try await t1Gen1.value
            Issue.record("Expected t1Gen1 to be cancelled")
        } catch is CancellationError {
            // expected
        }
        #expect(await pacer.totalPendingWaiters == 2)
        #expect(await pacer.hasActiveDrainTask == true)

        // Cancel remaining waiters -> drainTask must be cancelled and cleared!
        await pacer.cancelAll(accountID: 1)
        await pacer.cancelAll(accountID: 2)
        do {
            try await t1Gen2.value
            Issue.record("Expected t1Gen2 to be cancelled")
        } catch is CancellationError {}
        do {
            try await t2Gen1.value
            Issue.record("Expected t2Gen1 to be cancelled")
        } catch is CancellationError {}

        #expect(await pacer.totalPendingWaiters == 0)
        #expect(await pacer.hasActiveDrainTask == false)
        await gate.open()
    }

    // MARK: 2. Anti-Risk-Control Retries, Privacy & Parsing Edges

    @Test func postWBIQueryWithRetryNeverRetriesRiskControlHTTPOrAuthOrRateLimitErrors() async throws {
        enum Scenario: Sendable {
            case http412
            case http429
            case http403
            case nonJSON
            case notLoggedIn
            case rateLimited
            case wbi352ThenSuccess
        }

        actor Harness {
            var scenario: Scenario = .http412
            var navCalls = 0
            var postCalls = 0

            func reset(to s: Scenario) {
                scenario = s
                postCalls = 0
            }

            func handle(_ request: URLRequest) -> (Data, URLResponse) {
                let url = request.url!
                if url.path.contains("/x/web-interface/nav") {
                    navCalls += 1
                    let key = String(format: "%032x", navCalls)
                    return makeJSONHTTP(
                        url: url,
                        body: #"{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\#(key).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\#(key).png"}}}"#
                    )
                }
                postCalls += 1
                switch scenario {
                case .http412:
                    return makeJSONHTTP(url: url, statusCode: 412, body: "Precondition Failed")
                case .http429:
                    return makeJSONHTTP(url: url, statusCode: 429, body: "Too Many Requests")
                case .http403:
                    return makeJSONHTTP(url: url, statusCode: 403, body: "Forbidden")
                case .nonJSON:
                    return makeJSONHTTP(url: url, statusCode: 200, contentType: "text/html", body: "<html>waf</html>")
                case .notLoggedIn:
                    return makeJSONHTTP(url: url, body: #"{"code":-101,"message":"账号未登录"}"#)
                case .rateLimited:
                    return makeJSONHTTP(url: url, body: #"{"code":-509,"message":"请求频率过高"}"#)
                case .wbi352ThenSuccess:
                    if postCalls == 1 {
                        return makeJSONHTTP(url: url, body: #"{"code":-352,"message":"风控校验失败"}"#)
                    }
                    return makeJSONHTTP(
                        url: url,
                        body: #"{"code":0,"data":{"heartbeat_interval":60,"timestamp":123,"secret_key":"sk","secret_rule":[0]}}"#
                    )
                }
            }
        }

        let harness = Harness()
        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1",
            requestExecutor: { req in await harness.handle(req) }
        )
        let room = RoomInfo(roomID: 23_612_045, liveStatus: 1, anchorUID: 99, parentAreaID: 13, areaID: 561)

        // All anti-risk-control & auth failures must execute EXACTLY 1 POST and NEVER refresh WBI keys
        let noRetryCases: [Scenario] = [.http412, .http429, .http403, .nonJSON, .notLoggedIn, .rateLimited]
        for scenario in noRetryCases {
            await harness.reset(to: scenario)
            do {
                _ = try await client.enterRoomHeartbeat(room: room)
                Issue.record("Expected error for scenario \(scenario)")
            } catch {
                // expected
            }
            #expect(await harness.postCalls == 1)
            #expect(await harness.navCalls == 1)
        }

        // Explicit WBI rejection (-352) refreshes WBI keys once and succeeds on retry
        await harness.reset(to: .wbi352ThenSuccess)
        let hb = try await client.enterRoomHeartbeat(room: room)
        #expect(hb.secretKey == "sk")
        #expect(await harness.postCalls == 2)
        #expect(await harness.navCalls == 2)
    }

    @Test func terminalClaimErrorsStopUserClaimFallbackImmediately() async throws {
        #expect(BilibiliAPIError.notLoggedIn("expired").isTerminalClaimError == true)
        #expect(BilibiliAPIError.httpStatus(412, "waf").isTerminalClaimError == true)
        #expect(BilibiliAPIError.httpStatus(429, "limit").isTerminalClaimError == true)
        #expect(BilibiliAPIError.missingCSRF.isTerminalClaimError == true)
        #expect(BilibiliAPIError.httpStatus(500, "err").isTerminalClaimError == false)

        actor CallCount {
            var count = 0
            func bump() -> Int { count += 1; return count }
        }
        let counter = CallCount()
        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1",
            requestExecutor: { req in
                _ = await counter.bump()
                return makeJSONHTTP(url: req.url!, statusCode: 412, body: "blocked")
            }
        )
        do {
            try await client.claimUserTaskRewards(upID: 99, taskID: "t1")
            Issue.record("Expected HTTP 412 to throw")
        } catch let err as BilibiliAPIError {
            #expect(err == .httpStatus(412, "blocked"))
        }
        #expect(await counter.count == 1)
    }

    @Test func discoverLiveActivityTasksOmitsAuthCookieHeaderAndSecretsAreRedacted() async throws {
        actor HeaderCapture {
            var cookieSent: String?
            func set(_ val: String?) { cookieSent = val }
        }
        let capture = HeaderCapture()
        let html = """
        <script>window.__BILIACT_EVAPAGEDATA__ = {
          EraTasklistPc: [{ tasklist: [{ taskId: 'p1', taskName: '观看直播', checkpoints: [{ ztasksid: 'cp1', alias: '观看30分钟', list: [{ limit: 30 }] }] }] }]
        };</script>
        """
        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=secret_sess_123; bili_jct=secret_jct_456; ac_time_value=secret_rt_789; DedeUserID=1",
            requestExecutor: { req in
                await capture.set(req.value(forHTTPHeaderField: "Cookie"))
                return makeJSONHTTP(url: req.url!, contentType: "text/html; charset=utf-8", body: html)
            }
        )
        let discovered = try await client.discoverLiveActivityTasks(roomID: "23612045")
        #expect(discovered.claimTaskIDs == ["cp1"])
        #expect(await capture.cookieSent == nil)

        // Secret redaction helper covers Cookie headers, query/form params, JSON fields, and non-2xx error bodies
        let raw = #"Cookie: SESSDATA=secret1; bili_jct=secret2\nurl?csrf=mycsrf&csrf_token=mytok&ac_time_value=myrt {"SESSDATA":"sval","bili_jct":"jval"}"#
        let redacted = BilibiliSigning.redactSecrets(raw)
        #expect(!redacted.contains("secret1"))
        #expect(!redacted.contains("secret2"))
        #expect(!redacted.contains("mycsrf"))
        #expect(!redacted.contains("mytok"))
        #expect(!redacted.contains("myrt"))
        #expect(!redacted.contains("sval"))
        #expect(!redacted.contains("jval"))
        #expect(redacted.contains("[REDACTED]"))

        let httpErr = BilibiliAPIError.httpStatus(403, "Cookie: SESSDATA=leaked_tok; csrf=leaked_csrf")
        #expect(!httpErr.friendlyDescription.contains("leaked_tok"))
        #expect(!httpErr.friendlyDescription.contains("leaked_csrf"))
    }

    @Test func hostMediaURLAndRoomIDValidationTightened() {
        // isBilibiliHost: strip at most one trailing dot, reject leading/double dots
        #expect(Bilibili.isBilibiliHost("bilibili.com") == true)
        #expect(Bilibili.isBilibiliHost("bilibili.com.") == true)
        #expect(Bilibili.isBilibiliHost("live.bilibili.com.") == true)
        #expect(Bilibili.isBilibiliHost("..bilibili.com") == false)
        #expect(Bilibili.isBilibiliHost(".bilibili.com") == false)
        #expect(Bilibili.isBilibiliHost("bilibili.com..") == false)
        #expect(Bilibili.isBilibiliHost("a..bilibili.com") == false)

        // httpsMediaURL: reject userinfo and malformed dots
        #expect(BilibiliSigning.httpsMediaURL("https://i0.hdslb.com./bfs/a.png") != nil)
        #expect(BilibiliSigning.httpsMediaURL("https://user@i0.hdslb.com/bfs/a.png") == nil)
        #expect(BilibiliSigning.httpsMediaURL("https://user:pass@i0.hdslb.com/bfs/a.png") == nil)
        #expect(BilibiliSigning.httpsMediaURL("https://..hdslb.com/bfs/a.png") == nil)
        #expect(BilibiliSigning.httpsMediaURL("https://i0.hdslb.com../bfs/a.png") == nil)
        #expect(BilibiliSigning.httpsMediaURL("https://a..hdslb.com/bfs/a.png") == nil)

        // Bilibili.roomID: accept scheme-less URLs while rejecting invalid/userinfo/non-Bilibili URLs
        #expect(Bilibili.roomID("live.bilibili.com/23612045") == "23612045")
        #expect(Bilibili.roomID("live.bilibili.com/h5/23612045?foo=1") == "23612045")
        #expect(Bilibili.roomID("live.bilibili.com/blanc/23612045?liteVersion=true") == "23612045")
        #expect(Bilibili.roomID("//live.bilibili.com/23612045") == "23612045")
        #expect(Bilibili.roomID("//live.bilibili.com/h5/23612045?a=1") == "23612045")
        #expect(Bilibili.roomID("live.bilibili.com.evil.com/23612045") == nil)
        #expect(Bilibili.roomID("https://user@live.bilibili.com/23612045") == nil)
        #expect(Bilibili.roomID("ftp://live.bilibili.com/23612045") == nil)
        #expect(Bilibili.roomID("live.bilibili.com/abc") == nil)
        #expect(Bilibili.roomID("live.bilibili.com/23612045/extra") == nil)
        #expect(Bilibili.roomID("..live.bilibili.com/23612045") == nil)
    }

    @Test func activityParserSupportsFullWidthTildeAndMixedCalendarDayLabels() throws {
        // Full-width tilde ～ in parseActivityPeriod
        let period = try #require(ActivityParser.parseActivityPeriod("有效统计时间：2026年12月2日 10:00 ～ 2026年12月3日 00:00"))
        #expect(period.end - period.start == 14 * 3600)

        // calendarStageWindows filters non-DAY labels and tolerates spaces + ~/～
        let html = """
        <script>window.__BILIACT_EVAPAGEDATA__ = {
          children: [
            { name: "EvaText", props: { content: "本次活动时间为12月02日-12月06日" } },
            { name: "EvaTabs.Panel", props: { tabItem: { tabItemProps: { textContent: { content: "DAY 1~2" } } } },
              children: [{ name: "EraTasklistPc", props: { tasklist: [{ taskId: "p1", taskName: "观看直播", checkpoints: [{ ztasksid: "r1", alias: "30m", list: [{ limit: 30 }] }] }] } }] },
            { name: "EvaTabs.Panel", props: { tabItem: { tabItemProps: { textContent: { content: "DAY 3" } } } },
              children: [{ name: "EraTasklistPc", props: { tasklist: [{ taskId: "p2", taskName: "观看直播", checkpoints: [{ ztasksid: "r2", alias: "30m", list: [{ limit: 30 }] }] }] } }] },
            { name: "EvaTabs.Panel", props: { tabItem: { tabItemProps: { textContent: { content: "DAY 4～5" } } } },
              children: [{ name: "EraTasklistPc", props: { tasklist: [{ taskId: "p3", taskName: "观看直播", checkpoints: [{ ztasksid: "r3", alias: "30m", list: [{ limit: 30 }] }] }] } }] },
            { name: "EvaTabs.Panel", props: { tabItem: { tabItemProps: { textContent: { content: "额外奖励" } } } },
              children: [{ name: "EraTasklistPc", props: { tasklist: [{ taskId: "p4", taskName: "额外观看", checkpoints: [{ ztasksid: "r4", alias: "15m", list: [{ limit: 15 }] }] }] } }] }
          ]
        };</script>
        """
        let iso = ISO8601DateFormatter()
        let day3Start = try #require(iso.date(from: "2026-12-04T00:00:00+08:00")).timeIntervalSince1970
        let discovery = try #require(ActivityParser.discoverActivityTasks(in: html, serverTime: day3Start))

        let r1 = try #require(discovery.tasks.first { $0.id == "r1" })
        let r2 = try #require(discovery.tasks.first { $0.id == "r2" })
        let r3 = try #require(discovery.tasks.first { $0.id == "r3" })
        let r4 = try #require(discovery.tasks.first { $0.id == "r4" })
        #expect(r1.activeStart != nil && r1.activeEnd != nil)
        #expect(r2.activeStart == day3Start)
        #expect(r3.activeStart != nil && r3.activeEnd != nil)
        #expect(r4.activeStart == nil)
    }

    @Test func startHeartbeatSessionUpdatesRoomMetadataForSubsequentInRoomHeartbeats() async throws {
        actor RoomCapture {
            var getRoomCount = 0
            var xRooms: [RoomInfo] = []
            func nextRoom(isRoute: Bool) -> RoomInfo {
                getRoomCount += 1
                if isRoute {
                    // Route getInfoByRoom returns updated areaID/parentAreaID/anchorUID
                    return RoomInfo(roomID: 23_612_045, title: "Live", liveStatus: 1, anchorUID: 999, parentAreaID: 13, areaID: 561)
                }
                return RoomInfo(roomID: 23_612_045, title: "Live", liveStatus: 1, anchorUID: 100, parentAreaID: 1, areaID: 2)
            }
            func recordXRoom(_ room: RoomInfo) { xRooms.append(room) }
        }
        final class TraceRoomClient: BilibiliWatchClient, @unchecked Sendable {
            let capture: RoomCapture
            let isRoute: Bool
            init(capture: RoomCapture, isRoute: Bool) {
                self.capture = capture
                self.isRoute = isRoute
            }
            func checkLogin() async throws -> LoginInfo { LoginInfo(loggedIn: true, uname: "U", mid: 1) }
            func getRoomInfo(roomID: String) async throws -> RoomInfo { await capture.nextRoom(isRoute: isRoute) }
            func roomEntryAction(room: RoomInfo) async throws {}
            func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
                HeartbeatResponse(heartbeatInterval: 10, timestamp: 100, secretKey: "k1", secretRule: [0])
            }
            func inRoomHeartbeat(room: RoomInfo, sequence: Int, interval: Int, ets: Int, secretKey: String, secretRule: [Int]) async throws -> HeartbeatResponse {
                await capture.recordXRoom(room)
                return HeartbeatResponse(heartbeatInterval: 10, timestamp: ets + 10, secretKey: "k2", secretRule: [0])
            }
            func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
                ActivityDiscoveryResult(tasks: [], trackingTaskIDs: [], claimTaskIDs: [], groups: [], serverTime: nil)
            }
            func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) { ([], [], nil) }
            func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] { [] }
            func claimActivityMissionReward(taskID: String) async throws {}
            func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {}
            func close() async {}
        }

        let capture = RoomCapture()
        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s; bili_jct=c", roomID: "23612045", autoClaim: false, watchThreads: 1),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002),
            clientFactory: { _, isRoute in TraceRoomClient(capture: capture, isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let sentX = try await waitUntilCondition {
            await !capture.xRooms.isEmpty
        }
        #expect(sentX)
        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)

        let firstXRoom = try #require(await capture.xRooms.first)
        #expect(firstXRoom.parentAreaID == 13)
        #expect(firstXRoom.areaID == 561)
        #expect(firstXRoom.anchorUID == 999)
    }

    @Test func midDayActivityChangePrunesStaleClaimableTaskIDs() async throws {
        actor SwitchingBackend {
            var phase = 1
            var claimed: [String] = []
            func switchToPhase2() { phase = 2 }
            func recordClaim(_ id: String) { claimed.append(id) }
            func currentNodes() -> [ActivityTaskNode] {
                if phase == 1 {
                    return [ActivityTaskNode(id: "cp-old", parentTaskID: "p-old", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "DAY1")]
                }
                return [ActivityTaskNode(id: "cp-new", parentTaskID: "p-new", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")]
            }
        }
        final class SwitchingClient: BilibiliWatchClient, @unchecked Sendable {
            let backend: SwitchingBackend
            init(backend: SwitchingBackend) { self.backend = backend }
            func checkLogin() async throws -> LoginInfo { LoginInfo(loggedIn: true, uname: "U", mid: 1) }
            func getRoomInfo(roomID: String) async throws -> RoomInfo {
                RoomInfo(roomID: 23_612_045, title: "Live", liveStatus: 1, anchorUID: 99, parentAreaID: 13, areaID: 561)
            }
            func roomEntryAction(room: RoomInfo) async throws {}
            func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
                HeartbeatResponse(heartbeatInterval: 60, timestamp: 100, secretKey: "k1", secretRule: [0])
            }
            func inRoomHeartbeat(room: RoomInfo, sequence: Int, interval: Int, ets: Int, secretKey: String, secretRule: [Int]) async throws -> HeartbeatResponse {
                HeartbeatResponse(heartbeatInterval: 60, timestamp: ets + 60, secretKey: "k2", secretRule: [0])
            }
            func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
                let nodes = await backend.currentNodes()
                let tracking = Array(Set(nodes.compactMap(\.parentTaskID)))
                return ActivityDiscoveryResult(tasks: nodes, trackingTaskIDs: tracking, claimTaskIDs: nodes.map(\.id), groups: ["DAY1"], serverTime: Date().timeIntervalSince1970)
            }
            func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
                let nodes = await backend.currentNodes()
                return (nodes, taskIDs, Date().timeIntervalSince1970)
            }
            func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] { [] }
            func claimActivityMissionReward(taskID: String) async throws { await backend.recordClaim(taskID) }
            func claimUserTaskRewards(upID: Int64, taskID: String?) async throws { await backend.recordClaim(taskID ?? "general") }
            func close() async {}
        }

        let clockState = OSAllocatedUnfairLock<TimeInterval>(initialState: 100)
        let backend = SwitchingBackend()
        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s; bili_jct=c", roomID: "23612045", autoClaim: false, watchThreads: 1),
            timing: WatchTimingConfig(
                watchStartInterval: 0.001,
                reconnectBackoff: 0.002,
                claimSubmitDelay: 0.001,
                claimRateLimitDelay: 0.001,
                discoverySuccessTTL: 300,
                discoveryRetryTTL: 0.001,
                clockOffsetNow: { clockState.withLock { $0 } }
            ),
            clientFactory: { _, _ in SwitchingClient(backend: backend) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        // Phase 1: cp-old is discovered and marked claimable
        await watcher.refreshProgressOnce()
        #expect(await watcher.snapshot(includeWorkers: false).allTasks.map(\.id) == ["cp-old"])

        // Phase 2 (same day, discovery TTL expired): activity changes to cp-new; cp-old must be pruned from claimableTaskIDs!
        await backend.switchToPhase2()
        clockState.withLock { $0 += 305 }
        await watcher.claimCompletedTasks()
        await watcher.awaitClaimForTest()

        #expect(await watcher.snapshot(includeWorkers: false).allTasks.map(\.id) == ["cp-new"])
        #expect(await backend.claimed.isEmpty)
    }

    // MARK: 3. GuardActionResolver Fallthrough Fix

    @Test func guardActionResolverDoesNotFallThroughToStartGuardWhenRemainingParticipatingNeedLogin() {
        // Case 1: Selected account already claimed, remaining participating account needs re-login
        let selectedClaimedOthersExpired = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: false,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: true,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false
        ))
        #expect(selectedClaimedOthersExpired == GuardActionPresentation(primary: .relogin))

        // Case 2: Selected account is non-participating healthy, all participating accounts need re-login
        let selectedHealthyAllParticipatingExpired = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: false,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: true
        ))
        #expect(selectedHealthyAllParticipatingExpired == GuardActionPresentation(primary: .relogin))

        // Case 3: Selected account is non-participating healthy, participating accounts are [claimed, expired]
        let selectedHealthyMixClaimedAndExpired = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 3,
            guarding: false,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false
        ))
        #expect(selectedHealthyMixClaimedAndExpired == GuardActionPresentation(primary: .relogin))

        // Case 4: Same mix, except a ready reward can still be claimed -> offer primary claim instead of .startGuard
        let mixWithClaimable = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 3,
            guarding: false,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 2,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false
        ))
        #expect(mixWithClaimable == GuardActionPresentation(primary: .claimAllPrimary(count: 2, claiming: false)))
    }
}

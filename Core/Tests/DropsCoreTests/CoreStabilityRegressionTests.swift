@testable import DropsCore
import Foundation
import os
import Testing

// MARK: - Helpers

private final class LockedClock: Sendable {
    private let state: OSAllocatedUnfairLock<TimeInterval>

    init(_ initial: TimeInterval) {
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: TimeInterval {
        state.withLock { $0 }
    }

    func advance(by delta: TimeInterval) {
        state.withLock { $0 += delta }
    }

    func set(_ value: TimeInterval) {
        state.withLock { $0 = value }
    }
}

private final class LockedDateClock: Sendable {
    private let state: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) {
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: Date {
        state.withLock { $0 }
    }

    func advance(by delta: TimeInterval) {
        state.withLock { $0 = $0.addingTimeInterval(delta) }
    }

    func set(_ value: Date) {
        state.withLock { $0 = value }
    }
}

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation in
            if opened {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }

    func open() {
        guard !opened else { return }
        opened = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume()
        }
    }
}

private func waitUntil(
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

private func makeHTTPJSONResponse(url: URL, statusCode: Int = 200, body: String) -> (Data, URLResponse) {
    let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json; charset=utf-8"]
    )!
    return (Data(body.utf8), response)
}

// MARK: - Configurable Mock Backend for Watcher Regressions

private actor RegressionMockBackend {
    var loggedIn = true
    var roomIsLive = true
    var activityNodes: [ActivityTaskNode] = []
    var progressServerTime: TimeInterval?
    var userNodesGeneric: [ActivityTaskNode] = []
    var userNodesByManualID: [String: [ActivityTaskNode]] = [:]
    var claimActivityError: BilibiliAPIError?
    var claimUserError: BilibiliAPIError?
    var inRoomHeartbeatError: BilibiliAPIError?
    var progressError: BilibiliAPIError?
    var calls: [String] = []
    var routeClientsCreated = 0
    var routeClientsClosed = 0

    var unCancellableRoomInfoDelay: TimeInterval = 0
    var roomInfoEnteredGate: AsyncGate?
    var firstCheckLoginGate: AsyncGate?
    var firstCheckLoginEnteredGate: AsyncGate?
    var firstCheckLoginResult = true
    var checkLoginCallCount = 0

    func record(_ entry: String) { calls.append(entry) }
    func setActivityNodes(_ nodes: [ActivityTaskNode], serverTime: TimeInterval? = nil) {
        activityNodes = nodes
        if let serverTime { progressServerTime = serverTime }
    }
    func setUserNodesGeneric(_ nodes: [ActivityTaskNode]) { userNodesGeneric = nodes }
    func setUserNodes(_ nodes: [ActivityTaskNode], forManualID id: String) { userNodesByManualID[id] = nodes }
    func setClaimActivityError(_ err: BilibiliAPIError?) { claimActivityError = err }
    func setClaimUserError(_ err: BilibiliAPIError?) { claimUserError = err }
    func setInRoomHeartbeatError(_ err: BilibiliAPIError?) { inRoomHeartbeatError = err }
    func setProgressError(_ err: BilibiliAPIError?) { progressError = err }
    func setUnCancellableRoomInfoDelay(_ seconds: TimeInterval, enteredGate: AsyncGate? = nil) {
        unCancellableRoomInfoDelay = seconds
        roomInfoEnteredGate = enteredGate
    }
    func configureFirstCheckLogin(gate: AsyncGate, enteredGate: AsyncGate, result: Bool) {
        firstCheckLoginGate = gate
        firstCheckLoginEnteredGate = enteredGate
        firstCheckLoginResult = result
    }
    func incrementRouteCreated() { routeClientsCreated += 1 }
    func incrementRouteClosed() { routeClientsClosed += 1 }

    func nextCheckLoginInvocation() -> (index: Int, gate: AsyncGate?, entered: AsyncGate?, result: Bool) {
        checkLoginCallCount += 1
        if checkLoginCallCount == 1 {
            return (1, firstCheckLoginGate, firstCheckLoginEnteredGate, firstCheckLoginResult)
        }
        return (checkLoginCallCount, nil, nil, loggedIn)
    }

    func markActivityClaimed(_ taskID: String) {
        for i in activityNodes.indices where activityNodes[i].id == taskID {
            activityNodes[i].taskStatus = 3
        }
    }

    func markGenericClaimed() {
        for i in userNodesGeneric.indices where userNodesGeneric[i].rawTaskID == nil {
            userNodesGeneric[i].rawClaimable = false
            userNodesGeneric[i].rawReceived = true
        }
    }
}

private final class RegressionMockClient: BilibiliWatchClient, @unchecked Sendable {
    let backend: RegressionMockBackend
    let tag: String
    let isRoute: Bool

    init(backend: RegressionMockBackend, tag: String, isRoute: Bool) {
        self.backend = backend
        self.tag = tag
        self.isRoute = isRoute
    }

    func checkLogin() async throws -> LoginInfo {
        let step = await backend.nextCheckLoginInvocation()
        await backend.record("\(tag):checkLogin:\(step.index)")
        if let entered = step.entered {
            await entered.open()
        }
        if let gate = step.gate {
            await gate.wait()
        }
        return LoginInfo(
            loggedIn: step.result,
            uname: step.result ? "Tester" : "",
            mid: step.result ? 42 : 0,
            message: step.result ? "已登录" : "登录已过期"
        )
    }

    func getRoomInfo(roomID: String) async throws -> RoomInfo {
        let delay = await backend.unCancellableRoomInfoDelay
        if let entered = await backend.roomInfoEnteredGate {
            await entered.open()
        }
        if delay > 0 {
            await withCheckedContinuation { cont in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    cont.resume()
                }
            }
        }
        await backend.record("\(tag):getRoomInfo")
        let live = await backend.roomIsLive
        let id = Int(roomID) ?? 23_612_045
        return RoomInfo(
            roomID: id,
            title: "Room \(id)",
            liveStatus: live ? 1 : 0,
            online: 100,
            anchor: "Anchor",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: live ? "直播中" : "未开播"
        )
    }

    func roomEntryAction(room: RoomInfo) async throws {
        await backend.record("\(tag):roomEntryAction")
    }

    func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
        await backend.record("\(tag):x25Kn/E")
        return HeartbeatResponse(heartbeatInterval: 10, timestamp: 100, secretKey: "k1", secretRule: [0])
    }

    func inRoomHeartbeat(
        room: RoomInfo,
        sequence: Int,
        interval: Int,
        ets: Int,
        secretKey: String,
        secretRule: [Int]
    ) async throws -> HeartbeatResponse {
        await backend.record("\(tag):x25Kn/X:\(sequence)")
        if let err = await backend.inRoomHeartbeatError {
            throw err
        }
        return HeartbeatResponse(heartbeatInterval: 10, timestamp: ets + 10, secretKey: "k\(sequence + 1)", secretRule: [0])
    }

    func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
        let nodes = await backend.activityNodes
        let serverTime = await backend.progressServerTime ?? Date().timeIntervalSince1970
        let tracking = Array(Set(nodes.compactMap(\.parentTaskID)))
        return ActivityDiscoveryResult(
            tasks: nodes,
            trackingTaskIDs: tracking,
            claimTaskIDs: nodes.map(\.id),
            groups: ["DAY1"],
            serverTime: serverTime
        )
    }

    func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
        await backend.record("\(tag):totalv2")
        if let err = await backend.progressError {
            throw err
        }
        let nodes = await backend.activityNodes
        let serverTime = await backend.progressServerTime ?? Date().timeIntervalSince1970
        return (nodes, taskIDs, serverTime)
    }

    func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] {
        await backend.record("\(tag):userTaskProgress:\(taskID ?? "all")")
        if let taskID {
            return await backend.userNodesByManualID[taskID] ?? []
        }
        return await backend.userNodesGeneric
    }

    func claimActivityMissionReward(taskID: String) async throws {
        await backend.record("\(tag):claimActivity:\(taskID)")
        if let err = await backend.claimActivityError {
            throw err
        }
        await backend.markActivityClaimed(taskID)
    }

    func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {
        await backend.record("\(tag):claimUser:\(taskID ?? "nil")")
        if let err = await backend.claimUserError {
            throw err
        }
        if taskID == nil {
            await backend.markGenericClaimed()
        }
    }

    func close() async {
        if isRoute {
            await backend.incrementRouteClosed()
        }
    }
}

// MARK: - Test Suite

@Suite("Core Stability, Concurrency & Parser Safety Regressions")
struct CoreStabilityRegressionTests {

    // MARK: 1. WBI Key TTL & Auto-Refresh

    @Test func wbiKeysReuseWithinTTLAndRefreshAfter4Hours() async throws {
        let iso = ISO8601DateFormatter()
        let start = try #require(iso.date(from: "2026-12-08T10:00:00+08:00"))
        let clock = LockedDateClock(start)

        actor Recorder {
            var navCalls = 0
            var roomQueryURLs: [String] = []
            func nextNav() -> (String, String) {
                navCalls += 1
                if navCalls == 1 {
                    return ("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
                }
                return ("cccccccccccccccccccccccccccccccc", "dddddddddddddddddddddddddddddddd")
            }
            func recordRoomURL(_ url: String) { roomQueryURLs.append(url) }
        }
        let recorder = Recorder()

        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1",
            now: { clock.now },
            requestExecutor: { request in
                let url = request.url!
                if url.path.contains("/x/web-interface/nav") {
                    let (img, sub) = await recorder.nextNav()
                    return makeHTTPJSONResponse(
                        url: url,
                        body: #"{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\#(img).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\#(sub).png"}}}"#
                    )
                }
                await recorder.recordRoomURL(url.absoluteString)
                return makeHTTPJSONResponse(
                    url: url,
                    body: #"{"code":0,"data":{"room_info":{"room_id":23612045,"title":"T","live_status":1,"uid":99,"parent_area_id":13,"area_id":561}}}"#
                )
            }
        )

        let info1 = try await client.getRoomInfo(roomID: "23612045")
        #expect(info1.roomID == 23_612_045)
        #expect(await recorder.navCalls == 1)

        // 3h59m later on same UTC+8 day: still cached
        clock.advance(by: 3 * 3600 + 59 * 60)
        let info2 = try await client.getRoomInfo(roomID: "23612045")
        #expect(info2.roomID == 23_612_045)
        #expect(await recorder.navCalls == 1)

        // +2m (4h01m total): TTL expired, must refresh WBI keys
        clock.advance(by: 2 * 60)
        let info3 = try await client.getRoomInfo(roomID: "23612045")
        #expect(info3.roomID == 23_612_045)
        #expect(await recorder.navCalls == 2)
    }

    @Test func wbiKeysAutoInvalidateAcrossBilibiliMidnight() async throws {
        let iso = ISO8601DateFormatter()
        let beforeMidnight = try #require(iso.date(from: "2026-12-08T23:59:30+08:00"))
        let clock = LockedDateClock(beforeMidnight)

        actor Counter {
            var navCalls = 0
            func bump() -> Int { navCalls += 1; return navCalls }
        }
        let counter = Counter()

        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=c; DedeUserID=1",
            now: { clock.now },
            requestExecutor: { request in
                let url = request.url!
                if url.path.contains("/x/web-interface/nav") {
                    let n = await counter.bump()
                    let hex = String(repeating: n == 1 ? "a" : "f", count: 32)
                    return makeHTTPJSONResponse(
                        url: url,
                        body: #"{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\#(hex).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\#(hex).png"}}}"#
                    )
                }
                return makeHTTPJSONResponse(
                    url: url,
                    body: #"{"code":0,"data":{"room_info":{"room_id":23612045,"title":"T","live_status":1,"uid":99,"parent_area_id":13,"area_id":561}}}"#
                )
            }
        )

        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(await counter.navCalls == 1)

        // Cross UTC+8 midnight (+60s only, far below 4h TTL) -> must still invalidate!
        clock.advance(by: 60)
        _ = try await client.getRoomInfo(roomID: "23612045")
        #expect(await counter.navCalls == 2)
    }

    @Test func wbiSignedEndpointsRetryOnceOnRejectionAndRoomEntryNeverRetriesTimeout() async throws {
        actor MockServer {
            var navCalls = 0
            var roomInfoAttempts = 0
            var roomEntryAttempts = 0
            var missionInfoAttempts = 0
            var missionReceiveAttempts = 0
            var timeoutRoomEntry = false
            var timeoutMissionReceive = false

            func setTimeoutRoomEntry(_ value: Bool) { timeoutRoomEntry = value }
            func setTimeoutMissionReceive(_ value: Bool) { timeoutMissionReceive = value }

            func handle(_ request: URLRequest) throws -> (Data, URLResponse) {
                let url = request.url!
                if url.path.contains("/x/web-interface/nav") {
                    navCalls += 1
                    let key = String(format: "%032x", navCalls)
                    return makeHTTPJSONResponse(
                        url: url,
                        body: #"{"code":0,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/\#(key).png","sub_url":"https://i0.hdslb.com/bfs/wbi/\#(key).png"}}}"#
                    )
                }
                if url.path.contains("getInfoByRoom") {
                    roomInfoAttempts += 1
                    if roomInfoAttempts == 1 {
                        return makeHTTPJSONResponse(url: url, body: #"{"code":-352,"message":"风控校验失败"}"#)
                    }
                    return makeHTTPJSONResponse(
                        url: url,
                        body: #"{"code":0,"data":{"room_info":{"room_id":23612045,"title":"Recovered","live_status":1,"uid":99,"parent_area_id":13,"area_id":561}}}"#
                    )
                }
                if url.path.contains("roomEntryAction") {
                    roomEntryAttempts += 1
                    if timeoutRoomEntry {
                        throw URLError(.timedOut)
                    }
                    if roomEntryAttempts == 1 {
                        return makeHTTPJSONResponse(url: url, body: #"{"code":-403,"message":"访问权限不足"}"#)
                    }
                    return makeHTTPJSONResponse(url: url, body: #"{"code":0,"data":{}}"#)
                }
                if url.path.contains("/mission/info") {
                    missionInfoAttempts += 1
                    if missionInfoAttempts == 1 {
                        return makeHTTPJSONResponse(url: url, body: #"{"code":-352,"message":"wbi rejected"}"#)
                    }
                    return makeHTTPJSONResponse(
                        url: url,
                        body: #"{"code":0,"data":{"act_id":"a1","act_name":"Act","task_name":"Watch","gaia_vtoken":"tok","reward_info":{"award_name":"Drop"}}}"#
                    )
                }
                if url.path.contains("/mission/receive") {
                    missionReceiveAttempts += 1
                    if timeoutMissionReceive {
                        throw URLError(.timedOut)
                    }
                    if missionReceiveAttempts == 1 {
                        return makeHTTPJSONResponse(url: url, body: #"{"code":-403,"message":"wbi expired"}"#)
                    }
                    return makeHTTPJSONResponse(url: url, body: #"{"code":0,"data":{}}"#)
                }
                return makeHTTPJSONResponse(url: url, body: #"{"code":0,"data":{}}"#)
            }
        }

        let server = MockServer()
        let client = LiveBilibiliClient(
            cookieHeader: "SESSDATA=s; bili_jct=csrf123; DedeUserID=1",
            requestExecutor: { req in try await server.handle(req) }
        )

        // 1. getRoomInfo retries once on -352
        let room = try await client.getRoomInfo(roomID: "23612045")
        #expect(room.roomID == 23_612_045)
        #expect(room.title == "Recovered")
        #expect(await server.roomInfoAttempts == 2)
        #expect(await server.navCalls == 2)

        // 2. roomEntryAction retries once on -403
        try await client.roomEntryAction(room: room)
        #expect(await server.roomEntryAttempts == 2)
        #expect(await server.navCalls == 3)

        // 3. claimActivityMissionReward retries mission/info on -352 AND mission/receive on -403
        try await client.claimActivityMissionReward(taskID: "t-1")
        #expect(await server.missionInfoAttempts == 2)
        #expect(await server.missionReceiveAttempts == 2)
        #expect(await server.navCalls == 5)

        // 4. Write API roomEntryAction MUST NEVER retry on network timeout
        await server.setTimeoutRoomEntry(true)
        do {
            try await client.roomEntryAction(room: room)
            Issue.record("Expected timeout error on roomEntryAction")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        #expect(await server.roomEntryAttempts == 3) // +1 only, no retry!

        // 5. Write API mission/receive MUST NEVER retry on network timeout
        await server.setTimeoutMissionReceive(true)
        do {
            try await client.claimActivityMissionReward(taskID: "t-2")
            Issue.record("Expected timeout error on mission/receive")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        }
        #expect(await server.missionReceiveAttempts == 3) // +1 only, no retry!
    }

    // MARK: 2. Auto-Claim Backoff & Mid-Session Login Expiry

    @Test func autoClaimBackoffStopsRetryAndNotificationStormAndManualClaimBypassesIt() async throws {
        let clock = LockedClock(1000)
        let backend = RegressionMockBackend()
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-soldout", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "DAY1")
        ])
        await backend.setClaimActivityError(.apiError(-1, "奖励库存不足"))

        let timing = WatchTimingConfig(
            watchStartInterval: 0.001,
            reconnectBackoff: 0.002,
            waitingLiveRetry: 30.0,
            claimSubmitDelay: 0.001,
            claimRateLimitDelay: 0.001,
            discoverySuccessTTL: 300,
            discoveryRetryTTL: 0.001,
            serverRateWindow: 180,
            taskMonitorFailureThreshold: 2,
            clockOffsetNow: { clock.now },
            autoClaimFailureBackoffs: [60.0, 300.0, 1800.0],
            autoClaimMaxDailyAttempts: 5
        )

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: true,
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: timing,
            clientFactory: { _, isRoute in RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let firstFailed = try await waitUntil {
            let count = await backend.calls.filter { $0 == "main:claimActivity:cp-soldout" }.count
            let summary = await watcher.snapshot(includeWorkers: false).lastClaimSummary
            return count >= 1 && summary != nil
        }
        #expect(firstFailed)
        await watcher.awaitClaimForTest()

        let firstEvents = await watcher.drainEvents()
        let firstFailureNotifs = firstEvents.filter { $0.category == "领奖" && $0.level == "warning" && $0.notify }
        #expect(firstFailureNotifs.count == 1)

        // Let multiple 10s poll cycles pass while virtual clock is still inside 60s backoff (t = 1030)
        clock.advance(by: 30)
        let baselineTotalV2 = await backend.calls.filter { $0 == "main:totalv2" }.count
        let polledMore = try await waitUntil {
            await backend.calls.filter { $0 == "main:totalv2" }.count >= baselineTotalV2 + 4
        }
        #expect(polledMore)
        #expect(await backend.calls.filter { $0 == "main:claimActivity:cp-soldout" }.count == 1)
        let quietEvents = await watcher.drainEvents()
        #expect(quietEvents.filter { $0.category == "领奖" && $0.notify }.isEmpty)

        // Advance past 60s backoff (t = 1065): auto-claim retries ONCE, fails again, enters 300s backoff, notify == false!
        clock.advance(by: 35)
        let secondFailed = try await waitUntil {
            await backend.calls.filter { $0 == "main:claimActivity:cp-soldout" }.count >= 2
        }
        #expect(secondFailed)
        await watcher.awaitClaimForTest()
        let secondEvents = await watcher.drainEvents()
        #expect(secondEvents.filter { $0.category == "领奖" && $0.level == "warning" && $0.notify }.isEmpty)

        // Advance 120s (inside 300s backoff): still skipped by auto-claim
        clock.advance(by: 120)
        let baseline2 = await backend.calls.filter { $0 == "main:totalv2" }.count
        _ = try await waitUntil {
            await backend.calls.filter { $0 == "main:totalv2" }.count >= baseline2 + 3
        }
        #expect(await backend.calls.filter { $0 == "main:claimActivity:cp-soldout" }.count == 2)

        // Manual claim MUST bypass 300s backoff and clear failure state on success!
        await backend.setClaimActivityError(nil)
        await watcher.claimCompletedTasks()
        await watcher.awaitClaimForTest()
        #expect(await backend.calls.filter { $0 == "main:claimActivity:cp-soldout" }.count == 3)
        let manualSnap = await watcher.snapshot(includeWorkers: false)
        #expect(manualSnap.lastClaimSummary == "批量领取完成：新领取 1 个，已领取过 0 个，失败 0 个")

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func autoClaimBackoffResetsOnBilibiliDayChange() async throws {
        let iso = ISO8601DateFormatter()
        let day1 = try #require(iso.date(from: "2026-12-08T23:55:00+08:00")).timeIntervalSince1970
        let day2 = try #require(iso.date(from: "2026-12-09T00:05:00+08:00")).timeIntervalSince1970
        let clock = LockedClock(500)
        let backend = RegressionMockBackend()
        await backend.setActivityNodes(
            [ActivityTaskNode(id: "daily-cp", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "DAY1")],
            serverTime: day1
        )
        await backend.setClaimActivityError(.apiError(-1, "今日库存已空"))

        let timing = WatchTimingConfig(
            watchStartInterval: 0.001,
            reconnectBackoff: 0.002,
            waitingLiveRetry: 30.0,
            claimSubmitDelay: 0.001,
            claimRateLimitDelay: 0.001,
            discoverySuccessTTL: 300,
            discoveryRetryTTL: 0.001,
            serverRateWindow: 180,
            taskMonitorFailureThreshold: 2,
            clockOffsetNow: { clock.now },
            autoClaimFailureBackoffs: [1800.0],
            autoClaimMaxDailyAttempts: 5
        )
        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: true,
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: timing,
            clientFactory: { _, isRoute in RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let failedOnDay1 = try await waitUntil {
            let count = await backend.calls.filter { $0 == "main:claimActivity:daily-cp" }.count
            let summary = await watcher.snapshot(includeWorkers: false).lastClaimSummary
            return count == 1 && summary != nil
        }
        #expect(failedOnDay1)
        await watcher.awaitClaimForTest()

        // Cross UTC+8 midnight while monotonic clock barely moved (still inside old 1800s backoff)
        clock.advance(by: 5)
        await backend.setClaimActivityError(nil)
        await backend.setActivityNodes(
            [ActivityTaskNode(id: "daily-cp", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "DAY2")],
            serverTime: day2
        )

        let claimedOnDay2 = try await waitUntil {
            await backend.calls.filter { $0 == "main:claimActivity:daily-cp" }.count == 2
        }
        #expect(claimedOnDay2)
        await watcher.awaitClaimForTest()
        #expect(await watcher.snapshot(includeWorkers: false).lastClaimSummary == "批量领取完成：新领取 1 个，已领取过 0 个，失败 0 个")

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func midSessionLoginExpiryInWatchWorkerTearsDownTasksAndNotifiesOnce() async throws {
        let backend = RegressionMockBackend()
        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 3
            ),
            timing: WatchTimingConfig(
                watchStartInterval: 0.001,
                reconnectBackoff: 0.002,
                waitingLiveRetry: 30.0,
                claimSubmitDelay: 0.001,
                claimRateLimitDelay: 0.001,
                discoverySuccessTTL: 300,
                discoveryRetryTTL: 0.001,
                serverRateWindow: 180,
                taskMonitorFailureThreshold: 2
            ),
            clientFactory: { _, isRoute in
                if isRoute { Task { await backend.incrementRouteCreated() } }
                return RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let online = try await waitUntil {
            await watcher.snapshot(includeWorkers: false).acceptedCount == 3
        }
        #expect(online)
        _ = await watcher.drainEvents()

        // Mid-session heartbeat receives -101 notLoggedIn across all 3 workers
        await backend.setInRoomHeartbeatError(.notLoggedIn("账号未登录"))

        let expired = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            let activeTasks = await watcher.activeWatchTaskCount
            return snap.loginExpired && !snap.running && activeTasks == 0
        }
        #expect(expired)
        let closedAll = try await waitUntil {
            await backend.routeClientsClosed >= 3
        }
        #expect(closedAll)

        let events = await watcher.drainEvents()
        let expiryNotifs = events.filter { $0.category == "账号" && $0.notify }
        #expect(expiryNotifs.count == 1)
        #expect(expiryNotifs.first?.level == "warning")

        // Ensure zero reconnect loops after expiry
        let callsAfterExpiry = await backend.calls.count
        try await Task.sleep(nanoseconds: 40_000_000)
        #expect(await backend.calls.count == callsAfterExpiry)
    }

    @Test func midSessionLoginExpiryInTaskMonitorAndClaimMissingCSRFTearsDownWatcher() async throws {
        // Case A: taskMonitor hits -101 notLoggedIn
        let backendA = RegressionMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 30, taskStatus: 1, groupLabel: "DAY1")
        ])
        let watcherA = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 2
            ),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, claimSubmitDelay: 0.001, claimRateLimitDelay: 0.001, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backendA, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await watcherA.start()
        let syncedA = try await waitUntil {
            let snap = await watcherA.snapshot(includeWorkers: false)
            return snap.acceptedCount == 2 && snap.lastTaskSync != nil
        }
        #expect(syncedA)
        _ = await watcherA.drainEvents()

        await backendA.setProgressError(.notLoggedIn("登录已过期"))
        let expiredA = try await waitUntil {
            let snap = await watcherA.snapshot(includeWorkers: false)
            let activeTasks = await watcherA.activeWatchTaskCount
            return snap.loginExpired && !snap.running && activeTasks == 0
        }
        #expect(expiredA)
        let eventsA = await watcherA.drainEvents()
        #expect(eventsA.filter { $0.category == "账号" && $0.notify }.count == 1)

        // Case B: claim path catches missingCSRF
        let backendB = RegressionMockBackend()
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-2", parentTaskID: "p2", taskName: "观看直播", current: 30, target: 30, taskStatus: 2, groupLabel: "DAY1")
        ])
        await backendB.setClaimActivityError(.missingCSRF)
        let watcherB = LiveWatcher(
            options: WatchOptions(
                accountID: 2,
                accountName: "B",
                cookie: "DedeUserID=2; SESSDATA=s2",
                roomID: "23612045",
                autoClaim: true,
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, claimSubmitDelay: 0.001, claimRateLimitDelay: 0.001, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backendB, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await watcherB.start()
        let expiredB = try await waitUntil {
            let snap = await watcherB.snapshot(includeWorkers: false)
            let activeTasks = await watcherB.activeWatchTaskCount
            return snap.loginExpired && !snap.running && activeTasks == 0
        }
        #expect(expiredB)
        #expect(await backendB.calls.filter { $0 == "main:claimActivity:cp-2" }.count == 1)
        let eventsB = await watcherB.drainEvents()
        #expect(eventsB.filter { $0.category == "账号" && $0.notify }.count == 1)
    }

    // MARK: 3. MultiAccountWatcher Re-entrancy & Network Epoch

    @Test func networkEpochPreventsOutOfOrderStaleBroadcastOverwrite() async {
        let backend = RegressionMockBackend()
        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s", roomID: "23612045"),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute) }
        )

        // Newer no-op online (epoch 2) arrives BEFORE delayed offline (epoch 1) -> stale epoch 1 must be ignored!
        await watcher.setNetworkAvailable(true, epoch: 2)
        await watcher.setNetworkAvailable(false, epoch: 1)
        #expect(await watcher.snapshot(includeWorkers: false).networkOffline == false)

        // Newer offline (epoch 3) takes effect; older/duplicate epochs 2 and 3 are ignored
        await watcher.setNetworkAvailable(false, epoch: 3)
        #expect(await watcher.snapshot(includeWorkers: false).networkOffline == true)
        await watcher.setNetworkAvailable(true, epoch: 2)
        await watcher.setNetworkAvailable(true, epoch: 3)
        #expect(await watcher.snapshot(includeWorkers: false).networkOffline == true)

        // Epoch 4 restores online
        await watcher.setNetworkAvailable(true, epoch: 4)
        #expect(await watcher.snapshot(includeWorkers: false).networkOffline == false)
    }

    @Test func multiAccountStartAccountsAndAddReplaceStopCleanlyUnderConcurrentInvalidation() async throws {
        let backend = RegressionMockBackend()
        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", watchThreads: 1),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", watchThreads: 1),
                WatchOptions(accountID: 3, accountName: "C", cookie: "DedeUserID=3; SESSDATA=c; bili_jct=c", roomID: "23612045", watchThreads: 1),
            ],
            staggerSeconds: 0.001,
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, claimSubmitDelay: 0.001, claimRateLimitDelay: 0.001, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in
                if isRoute { Task { await backend.incrementRouteCreated() } }
                return RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        // Set offline first so startAccounts hits setNetworkAvailable + start() suspension points
        await coordinator.setNetworkAvailable(false)
        await coordinator.start()

        // Immediately race stopAccount(2), network toggles, addAccount(4), and full stop()
        async let detach2 = coordinator.stopAccount(2)
        async let netOnline: Void = coordinator.setNetworkAvailable(true)
        async let add4 = coordinator.addAccount(
            WatchOptions(accountID: 4, accountName: "D", cookie: "DedeUserID=4; SESSDATA=d; bili_jct=d", roomID: "23612045", watchThreads: 1)
        )
        async let stopAll = coordinator.stop()

        _ = await (detach2, netOnline, add4, stopAll)
        await coordinator.awaitStartForTest()

        let finalSnap = await coordinator.snapshot(includeWorkers: false)
        #expect(finalSnap.running == false)
        #expect(finalSnap.accounts.allSatisfy { !$0.running })
        let allRoutesClosed = try await waitUntil {
            await backend.routeClientsCreated == backend.routeClientsClosed
        }
        #expect(allRoutesClosed)
    }

    // MARK: 4. LiveWatcher.waitForStop Real Timeout & sessionGeneration Guard

    @Test func waitForStopRespectsTimeoutEvenWhenTaskIsUncancellable() async throws {
        let backend = RegressionMockBackend()
        let entered = AsyncGate()
        await backend.setUnCancellableRoomInfoDelay(1.5, enteredGate: entered)

        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s; bili_jct=c", roomID: "23612045", watchThreads: 1),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        await entered.wait()
        await watcher.stop()

        let t0 = Date()
        let stoppedInTime = await watcher.waitForStop(timeout: 0.08)
        let elapsed = Date().timeIntervalSince(t0)

        #expect(stoppedInTime == false)
        #expect(elapsed < 0.5)
    }

    @Test func sessionGenerationPreventsStaleGuardLoopFromCorruptingNewSession() async throws {
        let backend = RegressionMockBackend()
        let firstLoginGate = AsyncGate()
        let firstLoginEntered = AsyncGate()
        // Old session's checkLogin will eventually return loggedIn == false after session restarts!
        await backend.configureFirstCheckLogin(gate: firstLoginGate, enteredGate: firstLoginEntered, result: false)

        let watcher = LiveWatcher(
            options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=s; bili_jct=c", roomID: "23612045", autoClaim: false, watchThreads: 1),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backend, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        // Start session 1 -> blocks inside checkLogin #1
        await watcher.start()
        await firstLoginEntered.wait()

        // Stop session 1 and immediately start session 2 (generation advances) while checkLogin #1 is still suspended
        await watcher.stop()
        await watcher.start()

        let session2Online = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            return snap.running && snap.acceptedCount == 1
        }
        #expect(session2Online)

        // Release old checkLogin #1 (which returns loggedIn == false and then runs runGuardLoop's defer)
        await firstLoginGate.open()
        try await Task.sleep(nanoseconds: 30_000_000)

        // Session 2 MUST remain running and NOT marked loginExpired!
        let snap = await watcher.snapshot(includeWorkers: false)
        #expect(snap.running == true)
        #expect(snap.loginExpired == false)
        #expect(snap.acceptedCount == 1)

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    // MARK: 5. Parser Crash / Surrogate Pairs / Ordered Traversal / Generic Task ID

    @Test func safeFloatToIntConversionsNeverTrapOnExtremeOrNonFiniteValues() {
        let oversized: [JSONValue] = [
            .double(1e25),
            .double(-1e25),
            .double(Double(Int64.max)),
            .double(.nan),
            .double(.infinity),
            .double(-.infinity),
            .string("1e25"),
            .string("999999999999999999999999"),
            .string("NaN"),
            .string("Infinity"),
        ]
        for value in oversized {
            #expect(value.intValue == nil)
            #expect(value.int64Value == nil)
            #expect(value.stringValue != nil)
        }

        // Exact valid boundaries still work
        #expect(JSONValue.double(Double(Int64.min)).int64Value == Int64.min)
        #expect(JSONValue.double(42.0).stringValue == "42")
        #expect(JSONValue.double(42.5).stringValue == "42.5")
        #expect(JSONValue.string("42.0").intValue == 42)

        // ActivityParser.formatMinutes never traps on extreme/non-finite floats
        #expect(ActivityParser.formatMinutes(30.0) == "30")
        #expect(ActivityParser.formatMinutes(30.5) == "30.5")
        #expect(!ActivityParser.formatMinutes(1e25).isEmpty)
        #expect(!ActivityParser.formatMinutes(Double(Int64.max)).isEmpty)
        #expect(!ActivityParser.formatMinutes(.nan).isEmpty)
        #expect(!ActivityParser.formatMinutes(.infinity).isEmpty)
    }

    @Test func jsParserDecodesUTF16SurrogatePairsAndSignedInfinityNaN() throws {
        let src = #"""
        {
            emoji: "\uD83D\uDE00\uD83C\uDF89",
            loneHigh: "\uD83Dabc",
            loneHighBeforePair: "\uD83D\uD83D\uDE00",
            loneLow: "\uDE00x",
            negInf: -Infinity,
            posInf: +Infinity,
            spacedNegInf: - Infinity,
            negNaN: -NaN,
            posNaN: +NaN,
            negInt: -42,
            posFloat: +3.5,
            huge: 1e25
        }
        """#
        let parsed = try #require(JSObjectParser.parse(src))
        #expect(parsed["emoji"]?.stringValue == "😀🎉")
        #expect(parsed["loneHigh"]?.stringValue == "\u{FFFD}abc")
        #expect(parsed["loneHighBeforePair"]?.stringValue == "\u{FFFD}😀")
        #expect(parsed["loneLow"]?.stringValue == "\u{FFFD}x")
        #expect(parsed["negInf"] == .null)
        #expect(parsed["posInf"] == .null)
        #expect(parsed["spacedNegInf"] == .null)
        #expect(parsed["negNaN"] == .null)
        #expect(parsed["posNaN"] == .null)
        #expect(parsed["negInt"] == .int(-42))
        #expect(parsed["posFloat"] == .double(3.5))
        #expect(parsed["huge"]?.int64Value == nil)
    }

    @Test func jsParserAndActivityParserPreserveInsertionOrderAndDeterministicTieBreaking() throws {
        // Insertion order preserved on parsed JS objects while preserving Equatable with .object
        let parsed = try #require(JSObjectParser.parse("{ zeta: 1, alpha: 2, mid: 3, alpha: 4 }"))
        #expect(parsed.orderedObjectEntries?.map(\.key) == ["zeta", "alpha", "mid"])
        #expect(parsed["alpha"] == .int(4))
        #expect(parsed == .object(["zeta": .int(1), "alpha": .int(4), "mid": .int(3)]))

        // Object-keyed panels in HTML must traverse in exact source insertion order
        let html = """
        <script>
        window.__BILIACT_EVAPAGEDATA__ = {
            slot_z: {
                name: 'EvaTabs.Panel',
                props: { tabItem: { tabItemProps: { textContent: { content: 'Z场' } } } },
                children: [{ name: 'EraTasklistPc', props: { tasklist: [{ taskId: 'p-z', taskName: '观看直播', checkpoints: [{ ztasksid: 'cp-z', alias: 'Z档', list: [{ limit: 30 }] }] }] } }]
            },
            slot_a: {
                name: 'EvaTabs.Panel',
                props: { tabItem: { tabItemProps: { textContent: { content: 'A场' } } } },
                children: [{ name: 'EraTasklistPc', props: { tasklist: [{ taskId: 'p-a', taskName: '观看直播', checkpoints: [{ ztasksid: 'cp-a', alias: 'A档', list: [{ limit: 30 }] }] }] } }]
            },
            slot_m: {
                name: 'EvaTabs.Panel',
                props: { tabItem: { tabItemProps: { textContent: { content: 'M场' } } } },
                children: [{ name: 'EraTasklistPc', props: { tasklist: [{ taskId: 'p-m', taskName: '观看直播', checkpoints: [{ ztasksid: 'cp-m', alias: 'M档', list: [{ limit: 30 }] }] }] } }]
            }
        };
        </script>
        """
        for _ in 0..<5 {
            let discovery = try #require(ActivityParser.discoverActivityTasks(in: html))
            #expect(discovery.groups == ["Z场", "A场", "M场"])
            #expect(discovery.trackingTaskIDs == ["p-z", "p-a", "p-m"])
            #expect(discovery.claimTaskIDs == ["cp-z", "cp-a", "cp-m"])
        }

        // Tied active, past, and future periods in focusTaskNodes resolve deterministically
        let nodeA = ActivityTaskNode(id: "t-a", taskName: "观看直播", target: 30, groupLabel: "A场", groupIndex: 0, activeStart: 1000, activeEnd: 2000)
        let nodeB = ActivityTaskNode(id: "t-b", taskName: "观看直播", target: 30, groupLabel: "B场", groupIndex: 1, activeStart: 1000, activeEnd: 2000)

        let active1 = ActivityParser.focusTaskNodes([nodeA, nodeB], nowTimestamp: 1500)
        let active2 = ActivityParser.focusTaskNodes([nodeB, nodeA], nowTimestamp: 1500)
        #expect(active1.groupLabel == "A场")
        #expect(active1.groupLabel == active2.groupLabel)

        let past1 = ActivityParser.focusTaskNodes([nodeA, nodeB], nowTimestamp: 2500)
        let past2 = ActivityParser.focusTaskNodes([nodeB, nodeA], nowTimestamp: 2500)
        #expect(past1.groupLabel == "B场")
        #expect(past1.groupLabel == past2.groupLabel)

        let future1 = ActivityParser.focusTaskNodes([nodeA, nodeB], nowTimestamp: 500)
        let future2 = ActivityParser.focusTaskNodes([nodeB, nodeA], nowTimestamp: 500)
        #expect(future1.groupLabel == "A场")
        #expect(future1.groupLabel == future2.groupLabel)
    }

    @Test func genericUserTaskWithoutExplicitIDRoutesToGeneralClaimAndManualTaskIDFallback() async throws {
        // 1. Parser sets rawTaskID == nil when JSON omits task_id/id, and preserves real rawTaskID when present
        let payload = try #require(JSObjectParser.parse("""
        {
            list: [
                { task_name: "无ID通用任务", progress: 30, target: 30, can_receive: true },
                { task_id: "real-7", task_name: "有ID任务", progress: 30, target: 30, can_receive: true }
            ]
        }
        """))
        let parsedNodes = ActivityParser.parseUserTaskProgress(payload)
        #expect(parsedNodes.count == 2)
        #expect(parsedNodes[0].id == "generic-0")
        #expect(parsedNodes[0].rawTaskID == nil)
        #expect(parsedNodes[1].id == "real-7")
        #expect(parsedNodes[1].rawTaskID == "real-7")

        // 2. Generic task without rawTaskID routes to claimUserTaskRewards(upID:, taskID: nil), NEVER "generic-0"
        let backendGeneral = RegressionMockBackend()
        await backendGeneral.setUserNodesGeneric([parsedNodes[0]])
        let watcherGeneral = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: true,
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, claimSubmitDelay: 0.001, claimRateLimitDelay: 0.001, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backendGeneral, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await watcherGeneral.start()
        let claimedGeneral = try await waitUntil {
            await backendGeneral.calls.contains("main:claimUser:nil")
        }
        #expect(claimedGeneral)
        await watcherGeneral.awaitClaimForTest()
        await watcherGeneral.stop()
        _ = await watcherGeneral.waitForStop(timeout: 1.0)
        #expect(!(await backendGeneral.calls.contains("main:claimUser:generic-0")))

        // 3. Manual taskID falls back to manual taskID when response node has rawTaskID == nil ("generic-0")
        let backendManual = RegressionMockBackend()
        await backendManual.setUserNodes([parsedNodes[0]], forManualID: "manual-888")
        let watcherManual = LiveWatcher(
            options: WatchOptions(
                accountID: 2,
                accountName: "B",
                cookie: "DedeUserID=2; SESSDATA=s2; bili_jct=c2",
                roomID: "23612045",
                autoClaim: true,
                manualTaskIDs: ["manual-888"],
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: WatchTimingConfig(watchStartInterval: 0.001, reconnectBackoff: 0.002, claimSubmitDelay: 0.001, claimRateLimitDelay: 0.001, discoveryRetryTTL: 0.001),
            clientFactory: { _, isRoute in RegressionMockClient(backend: backendManual, tag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )
        await watcherManual.start()
        let claimedManual = try await waitUntil {
            await backendManual.calls.contains("main:claimUser:manual-888")
        }
        #expect(claimedManual)
        await watcherManual.awaitClaimForTest()
        await watcherManual.stop()
        _ = await watcherManual.waitForStop(timeout: 1.0)
        #expect(!(await backendManual.calls.contains("main:claimUser:generic-0")))
    }
}

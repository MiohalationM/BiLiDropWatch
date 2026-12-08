@testable import DropsCore
import Foundation
import Testing

// MARK: - Crypto & Protocol Tests

@Test func activityProgressKeepsZeroAndOneFromNetworkJSON() throws {
    let response = """
    {"code":0,"data":{"list":[{
      "task_id":"today","task_name":"观看直播","task_status":1,
      "indicators":[{"cur_value":0,"limit":30}],
      "check_points":[{"sid":"tier-1","status":1,"list":[{"cur_value":0,"limit":30}]}]
    },{
      "task_id":"other","task_name":"观看直播","task_status":1,
      "indicators":[{"cur_value":1,"limit":60}],
      "check_points":[{"sid":"tier-2","status":1,"list":[{"cur_value":1,"limit":60}]}]
    }]},"enabled":true,"disabled":false}
    """
    let foundation = try JSONSerialization.jsonObject(with: Data(response.utf8))
    let payload = try #require(JSONValue.from(foundation))
    #expect(payload["code"] == .int(0))
    #expect(payload["enabled"] == .bool(true))
    #expect(payload["disabled"] == .bool(false))
    let data = try #require(payload["data"])
    let progress = ActivityParser.normalizeTotalV2Progress(data, queriedTaskIDs: ["today", "other"]).nodes
    #expect(progress.map(\.current) == [0, 1])
    #expect(progress.map(\.taskStatus) == [1, 1])
}

@Test func wbiSigningMatchesPythonReference() {
    let imgKey = "7cd084941338484aae1ad9425b84077c"
    let subKey = "4932caff0ff746eab6f01bf08b70ac45"
    let mixin = BilibiliSigning.mixinKey(imgKey: imgKey, subKey: subKey)
    #expect(mixin == "ea1db124af3c7062474693fa704f4ff8")

    let query = BilibiliSigning.wbiSignedQuery(
        params: [("note", "a!b'()*c"), ("id", "[13,561,0,23612045]")],
        mixinKey: mixin,
        timestamp: 1_700_000_000
    )
    #expect(query == "id=%5B13%2C561%2C0%2C23612045%5D&note=abc&wts=1700000000&w_rid=1c20576bb2775360b170af8d65e73adf")
}

@Test func heartbeatSignMatchesPythonReferenceAcrossAllAlgorithms() {
    let expected: [([Int], String)] = [
        ([0], "2a676ce0254ae7cbb465a70bac231ec7"),
        ([1], "c118828033d1ebac889801ee6d60e2d963696158"),
        ([2], "833112052ef25e79c8c599f8ddd59e7c67f8d37b11aa40def0f054d73511bc2d"),
        ([3], "9798bfcb8618b58f28bc31153b8db32c1fc11e328934865a0d3eed4b"),
        ([4], "123c32f94657a5126f49bcefbf135ab59df317d8a8bb09587a53780d332b77a98025dc2e9c5142638259556196f7e3635f03093e1db616228e193970a5130d6c"),
        ([5], "f7f842d0b771be7e39191e74c963d319d99b0eb7edcb3603e1a8360b23b34e692a4471c48abef254132022717fb38e19"),
        ([2, 5, 1, 4], "1b656ffd5cbffb9256bf42cefd5663f445b25b1a92e1e5d12c40550423cfe7349c9aea16b3a46b8d00e04285a3cebd420969bfe6dfc5bd4b6d8a2655336bc1f7"),
    ]
    for (rules, target) in expected {
        let actual = BilibiliSigning.calcHeartbeatSign(
            parentID: 13,
            areaID: 561,
            seqID: 2,
            roomID: 23_612_045,
            buvid: "AUTO1234567890123456",
            uuid: "12345678-1234-1234-1234-123456789abc",
            ets: 1_700_000_100,
            time: 60,
            ts: 1_700_000_160_000,
            secretKey: "secret-key-abc",
            secretRule: rules
        )
        #expect(actual == target, "Mismatch for rules \(rules)")
    }
}

@Test func cookieNormalizationPreservesOriginalDeviceTokens() {
    let withBuvid = BilibiliSigning.normalizedCookieHeader("SESSDATA=abc; buvid3=orig-b3; buvid4=orig-b4; LIVE_BUVID=orig-live")
    #expect(withBuvid.map["buvid3"] == "orig-b3")
    #expect(withBuvid.map["buvid4"] == "orig-b4")
    #expect(withBuvid.map["LIVE_BUVID"] == "orig-live")

    let withoutBuvid = BilibiliSigning.normalizedCookieHeader("SESSDATA=abc; bili_jct=csrf1")
    #expect(withoutBuvid.map["buvid3"]?.hasSuffix("infoc") == true)

    #expect(BilibiliSigning.accountIdentity(cookie: "DedeUserID=42; SESSDATA=a") == BilibiliSigning.accountIdentity(cookie: "SESSDATA=b; DedeUserID=42"))
    #expect(BilibiliSigning.accountIdentity(cookie: "DedeUserID=41; SESSDATA=a") != BilibiliSigning.accountIdentity(cookie: "DedeUserID=42; SESSDATA=a"))
}

@Test func cookieHealthAndMediaURLValidation() {
    let full = BilibiliSigning.inspectCookieHealth("SESSDATA=s; bili_jct=c; DedeUserID=123")
    #expect(full.isComplete == true)
    #expect(full.missingSummary == nil)

    let missingCSRF = BilibiliSigning.inspectCookieHealth("SESSDATA=s; DedeUserID=123")
    #expect(missingCSRF.isComplete == false)
    #expect(missingCSRF.hasSessdata == true)
    #expect(missingCSRF.hasCSRF == false)
    #expect(missingCSRF.missingSummary == "缺少领奖权限，建议重新扫码")

    let missingSess = BilibiliSigning.inspectCookieHealth("bili_jct=c; DedeUserID=123")
    #expect(missingSess.missingSummary == "登录已失效，请重新扫码")

    let missingUID = BilibiliSigning.inspectCookieHealth("SESSDATA=s; bili_jct=c")
    #expect(missingUID.missingSummary == "缺少账号标识，建议重新扫码")

    #expect(BilibiliSigning.httpsMediaURL("//i0.hdslb.com/bfs/live/cover.jpg")?.absoluteString == "https://i0.hdslb.com/bfs/live/cover.jpg")
    #expect(BilibiliSigning.httpsMediaURL("http://i0.hdslb.com/bfs/face.png")?.absoluteString == "https://i0.hdslb.com/bfs/face.png")
    #expect(BilibiliSigning.httpsMediaURL("https://evil.example.com/a.png") == nil)
    #expect(BilibiliSigning.httpsMediaURL("https://hdslb.com.evil.org/a.png") == nil)
}

// MARK: - JS Parser & Activity Discovery Tests

@Test func jsParserHandlesCompressedBooleansSingleQuotesUnquotedKeysAndTrailingCommas() {
    let html = """
    <script>
    window.__BILIACT_EVAPAGEDATA__ = {
        enabled: !0,
        disabled: !1,
        note: 'contains } brace and \\'quote\\'',
        list: [1, 2, 3,],
    };
    </script>
    """
    let objects = JSObjectParser.extractAssignedObjects(in: html)
    #expect(objects.count == 1)
    #expect(objects[0]["enabled"]?.boolValue == true)
    #expect(objects[0]["disabled"]?.boolValue == false)
    #expect(objects[0]["note"]?.stringValue == "contains } brace and 'quote'")
    #expect(objects[0]["list"]?.arrayValue?.count == 3)
}

@Test func roomStartTimeReadsThePlatformTimestampAndBeijingTime() throws {
    let expected = try #require(ISO8601DateFormatter().date(from: "2026-12-04T11:03:33+08:00"))
    let now = expected.addingTimeInterval(3600)
    let timestamp = JSONValue.object(["live_start_time": .int(Int64(expected.timeIntervalSince1970))])
    let localTime = JSONValue.object(["live_time": .string("2026-12-04 11:03:33")])
    #expect(LiveBilibiliClient.liveStartDate(in: timestamp, now: now) == expected)
    #expect(LiveBilibiliClient.liveStartDate(in: localTime, now: now) == expected)
    #expect(LiveBilibiliClient.liveStartDate(in: localTime, now: expected.addingTimeInterval(-1)) == nil)
    let offline = JSONValue.object(["live_start_time": .int(0), "live_time": .string("0000-00-00 00:00:00")])
    #expect(LiveBilibiliClient.liveStartDate(in: offline, now: now) == nil)
}

@Test func dayLabelsFollowTheActivityCalendarWhenPreviousRewardsAreComplete() throws {
    let labels = ["DAY1-2", "DAY3", "DAY4", "DAY5"]
    let panels = labels.enumerated().map { index, label in
        """
        { "name": "EvaTabs.Panel", "props": { "tabItem": { "tabItemProps": { "textContent": { "content": "\(label)" } } } },
          "children": [{ "name": "EraTasklistPc", "props": { "tasklist": [{
            "taskId": "parent-\(index)", "taskName": "\(label)观看直播",
            "checkpoints": [{ "ztasksid": "reward-\(index)", "alias": "观看直播300分钟",
                "awardname": "电竞补给", "status": 1, "list": [{ "limit": 300 }] }]
          }] } }] }
        """
    }.joined(separator: ",")
    let html = """
    <script>window.__BILIACT_EVAPAGEDATA__ = {
      "children": [
        { "name": "EvaText", "props": { "content": "本次活动时间为12月02日-12月06日 直播时间内" } },
        \(panels)
      ]
    };</script>
    """
    let iso = ISO8601DateFormatter()
    let start = try #require(iso.date(from: "2026-12-04T00:00:00+08:00")).timeIntervalSince1970
    let discovery = try #require(ActivityParser.discoverActivityTasks(in: html, serverTime: start))
    let metadata = Dictionary(uniqueKeysWithValues: discovery.tasks.map { ($0.id, $0) })
    let previous = ActivityTaskNode(id: "reward-0", current: 480, target: 480, taskStatus: 3)
    let today = ActivityTaskNode(id: "reward-1", current: 0, target: 300, taskStatus: 1)
    let merged = ActivityParser.activityProgressNodes([previous, today], metadataByID: metadata)

    #expect(ActivityParser.focusTaskNodes(merged, nowTimestamp: start - 1).groupLabel == "DAY1-2")
    let current = ActivityParser.focusTaskNodes(merged, nowTimestamp: start)
    #expect(current.groupLabel == "DAY3")
    #expect(!current.allReceived)
    #expect(current.nodes.first?.current == 0)
    #expect(current.nodes.first?.target == 300)
    let stages = ActivityParser.stageGroups(from: merged, nowTimestamp: start)
    #expect(stages.first(where: \.isFocused)?.label == "DAY3")

    let partial = ActivityParser.activityProgressNodes([previous], metadataByID: metadata)
    let pending = ActivityParser.focusTaskNodes(partial, nowTimestamp: start)
    #expect(pending.groupLabel == "DAY3")
    #expect(pending.nodes.map(\.id) == ["reward-1"])
    #expect(pending.nodes.first?.current == nil)
    #expect(!pending.allReceived)

    let mismatched = html.replacingOccurrences(of: "12月06日", with: "12月07日")
    let withoutSchedule = try #require(ActivityParser.discoverActivityTasks(in: mismatched, serverTime: start))
    #expect(withoutSchedule.tasks.allSatisfy { $0.activeStart == nil })
    #expect(ActivityParser.focusTaskNodes(withoutSchedule.tasks, nowTimestamp: start, manualStageLabel: "DAY3").groupLabel == "DAY3")
    #expect(ActivityParser.focusTaskNodes(merged, nowTimestamp: start, manualStageLabel: "DAY4").groupLabel == "DAY3")
}

@Test func activityParserFlattensCheckpointsAndFocusesActivePeriod() {
    let html = """
    <script>
    window.__BILIACT_EVAPAGEDATA__ = {
        components: [
            {
                name: 'EvaTabs.Panel',
                props: { tabItem: { tabItemProps: { textContent: { content: '12月1日' } } } },
                children: [
                    { name: 'EvaText', props: { content: '有效统计时间：2026年12月1日 10:00 - 2026年12月2日 00:00' } },
                    {
                        name: 'EraTasklistPc',
                        props: {
                            tasklist: [{
                                taskId: 'parent-day1',
                                taskName: '观看直播领好礼',
                                taskType: 2,
                                statisticType: 2,
                                checkpoints: [
                                    { ztasksid: 'cp-d1-30', alias: '观看 30 分钟', awardname: '喷漆', status: 3, list: [{ limit: 30 }] }
                                ]
                            }]
                        }
                    }
                ]
            },
            {
                name: 'EvaTabs.Panel',
                props: { tabItem: { activatedTabItemProps: { textContent: { content: '12月2日' } } } },
                children: [
                    { name: 'EvaText', props: { content: '有效统计时间：2026年12月2日 10:00 - 2026年12月3日 00:00' } },
                    {
                        name: 'EvaTabs.Panel',
                        props: { tabItem: { tabItemProps: { textContent: { content: '嵌套' } } } },
                        children: [{ name: 'EvaText', props: { content: '有效统计时间：2026年12月9日 10:00 - 2026年12月10日 00:00' } }]
                    },
                    {
                        name: 'EraTasklistPc',
                        props: {
                            tasklist: [
                                {
                                    taskId: 'parent-day2-a',
                                    taskName: '观赛领补给',
                                    checkpoints: [
                                        { ztasksid: 'cp-d2-60', alias: '观赛 60 分钟', awardname: '头像', status: 1, list: [{ limit: 60 }] },
                                        { ztasksid: 'cp-d2-120', alias: '观赛 120 分钟', awardname: '皮肤', status: 1, list: [{ limit: 120 }] }
                                    ]
                                },
                                {
                                    taskId: 'parent-day2-direct',
                                    taskName: '观看直播单档',
                                    task_type: 1,
                                    statistic_type: 1,
                                    checkpoints: [{ ztasksid: 'ignored-cp', list: [{ limit: 15 }] }]
                                }
                            ]
                        }
                    }
                ]
            }
        ]
    };
    </script>
    """
    let discovery = ActivityParser.discoverActivityTasks(in: html)
    #expect(discovery != nil)
    #expect(discovery?.trackingTaskIDs == ["parent-day1", "parent-day2-a", "parent-day2-direct"])
    #expect(discovery?.claimTaskIDs == ["cp-d1-30", "cp-d2-60", "cp-d2-120", "parent-day2-direct"])

    // 2026-12-02 18:00 UTC+8 falls inside day 2 period (not nested 12月9日!)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = ActivityParser.bilibiliTimeZone
    let dec2Evening = cal.date(from: DateComponents(timeZone: ActivityParser.bilibiliTimeZone, year: 2026, month: 12, day: 2, hour: 18, minute: 0))!
    let focused = ActivityParser.focusTaskNodes(discovery!.tasks, nowTimestamp: dec2Evening.timeIntervalSince1970)
    #expect(focused.groupLabel == "12月2日")
    #expect(focused.nodes.map(\.id) == ["parent-day2-direct", "cp-d2-60", "cp-d2-120"])
    #expect(focused.hiddenCount == 1)
    #expect(focused.headerText.contains("B站当前生效"))
}

@Test func watchProgressFilterExcludesNonLiveTasks() {
    let nodes = [
        ActivityTaskNode(id: "follow", parentTaskID: "p1", taskName: "关注主播", current: 1, target: 1, groupLabel: "12月2日"),
        ActivityTaskNode(id: "vod", parentTaskID: "p2", taskName: "观看投稿视频", current: 20, target: 30, groupLabel: "12月2日"),
        ActivityTaskNode(id: "live", parentTaskID: "p3", taskName: "观看直播领掉宝", current: 12, target: 60, groupLabel: "12月2日"),
    ]
    let watchNodes = ActivityParser.watchProgressNodes(from: nodes, trackingTaskIDs: ["p1", "p2", "p3"])
    #expect(watchNodes.map(\.id) == ["live"])
    #expect(ActivityParser.maxWatchProgressMinutes(from: nodes, trackingTaskIDs: ["p1", "p2", "p3"]) == 12)
}

// MARK: - Mock Transport & LiveWatcher / MultiAccountWatcher Tests

private actor MockWatchBackend {
    var calls: [String] = []
    var loggedIn = true
    var failRoomEntry = false
    var roomIsLive = true
    var omitHeartbeatRotation = false
    var activityFailuresRemaining = 0
    var activityNodes: [ActivityTaskNode] = []
    var activityProgressOverride: [ActivityTaskNode]?
    var progressServerTime: TimeInterval?
    var userNodes: [ActivityTaskNode] = []
    var claimErrors: [String: BilibiliAPIError] = [:]
    var claimGate: TestGate?
    var claimedIDs: [String] = []
    var unlockAfterClaim: [ActivityTaskNode]?
    var closedCount = 0

    func record(_ call: String) { calls.append(call) }
    func setLoggedIn(_ v: Bool) { loggedIn = v }
    func setFailRoomEntry(_ v: Bool) { failRoomEntry = v }
    func setRoomIsLive(_ v: Bool) { roomIsLive = v }
    func setOmitHeartbeatRotation(_ v: Bool) { omitHeartbeatRotation = v }
    func setActivityFailures(_ n: Int) { activityFailuresRemaining = n }
    func setActivityNodes(_ nodes: [ActivityTaskNode]) { activityNodes = nodes }
    func setActivityProgress(_ nodes: [ActivityTaskNode], serverTime: TimeInterval? = nil) {
        activityProgressOverride = nodes
        progressServerTime = serverTime
    }
    func getActivityProgress() -> ([ActivityTaskNode], TimeInterval) {
        (activityProgressOverride ?? activityNodes, progressServerTime ?? Date().timeIntervalSince1970)
    }
    func setUserNodes(_ nodes: [ActivityTaskNode]) { userNodes = nodes }
    func setClaimError(_ err: BilibiliAPIError?, for id: String) { claimErrors[id] = err }
    func setClaimGate(_ gate: TestGate) { claimGate = gate }
    func setUnlockAfterClaim(_ nodes: [ActivityTaskNode]?) { unlockAfterClaim = nodes }
    func incrementClosed() { closedCount += 1 }
}

private final class MockBilibiliClient: BilibiliWatchClient, @unchecked Sendable {
    let backend: MockWatchBackend
    let routeTag: String

    init(backend: MockWatchBackend, routeTag: String = "main") {
        self.backend = backend
        self.routeTag = routeTag
    }

    func checkLogin() async throws -> LoginInfo {
        await backend.record("\(routeTag):checkLogin")
        let isLoggedIn = await backend.loggedIn
        return LoginInfo(
            loggedIn: isLoggedIn,
            uname: isLoggedIn ? "Tester" : "",
            mid: isLoggedIn ? 10001 : 0,
            message: isLoggedIn ? "" : "账号未登录"
        )
    }

    func getRoomInfo(roomID: String) async throws -> RoomInfo {
        await backend.record("\(routeTag):getRoomInfo")
        let live = await backend.roomIsLive
        return RoomInfo(
            roomID: Int(roomID) ?? 23_612_045,
            title: "OWCS",
            liveStatus: live ? 1 : 0,
            online: 999,
            anchor: "OW",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: live ? "直播中" : "未开播"
        )
    }

    func roomEntryAction(room: RoomInfo) async throws {
        await backend.record("\(routeTag):roomEntryAction")
        if await backend.failRoomEntry {
            throw BilibiliAPIError.apiError(-1, "entry failed")
        }
    }

    func enterRoomHeartbeat(room: RoomInfo) async throws -> HeartbeatResponse {
        await backend.record("\(routeTag):x25Kn/E")
        return HeartbeatResponse(heartbeatInterval: 60, timestamp: 100, secretKey: "sec-1", secretRule: [0])
    }

    func inRoomHeartbeat(room: RoomInfo, sequence: Int, interval: Int, ets: Int, secretKey: String, secretRule: [Int]) async throws -> HeartbeatResponse {
        await backend.record("\(routeTag):x25Kn/X:seq=\(sequence):ets=\(ets):key=\(secretKey)")
        if await backend.omitHeartbeatRotation {
            return HeartbeatResponse(heartbeatInterval: 60, timestamp: nil, secretKey: nil, secretRule: nil)
        }
        return HeartbeatResponse(heartbeatInterval: 60, timestamp: ets + 60, secretKey: "sec-\(sequence + 1)", secretRule: [0])
    }

    func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
        await backend.record("\(routeTag):discover")
        let failures = await backend.activityFailuresRemaining
        if failures > 0 {
            await backend.setActivityFailures(failures - 1)
            throw BilibiliAPIError.invalidResponse("activity api down")
        }
        let nodes = await backend.activityNodes
        let tracking = Array(Set(nodes.compactMap(\.parentTaskID)))
        return ActivityDiscoveryResult(tasks: nodes, trackingTaskIDs: tracking, claimTaskIDs: nodes.map(\.id), groups: ["12月2日"], serverTime: Date().timeIntervalSince1970)
    }

    func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
        await backend.record("\(routeTag):totalv2")
        let failures = await backend.activityFailuresRemaining
        if failures > 0 {
            await backend.setActivityFailures(failures - 1)
            throw BilibiliAPIError.invalidResponse("totalv2 down")
        }
        let (nodes, serverTime) = await backend.getActivityProgress()
        return (nodes, taskIDs, serverTime)
    }

    func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] {
        await backend.record("\(routeTag):userTaskProgress")
        let failures = await backend.activityFailuresRemaining
        if failures > 0 {
            throw BilibiliAPIError.invalidResponse("userTask down")
        }
        return await backend.userNodes
    }

    func claimActivityMissionReward(taskID: String) async throws {
        await backend.record("\(routeTag):claimActivity:\(taskID)")
        if routeTag == "paused-claim", let gate = await backend.claimGate { await gate.wait() }
        if let err = await backend.claimErrors[taskID] {
            await backend.setClaimError(nil, for: taskID)
            throw err
        }
        await recordClaimed(taskID)
    }

    func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {
        await backend.record("\(routeTag):claimUser:\(taskID ?? "general")")
        if let id = taskID, let err = await backend.claimErrors[id] {
            await backend.setClaimError(nil, for: id)
            throw err
        }
        if let id = taskID { await recordClaimed(id) }
    }

    private func recordClaimed(_ taskID: String) async {
        var current = await backend.activityNodes
        for idx in current.indices where current[idx].id == taskID {
            current[idx].taskStatus = 3
        }
        if let unlocked = await backend.unlockAfterClaim {
            for u in unlocked where !current.contains(where: { $0.id == u.id }) {
                current.append(u)
            }
            await backend.setUnlockAfterClaim(nil)
        }
        await backend.setActivityNodes(current)
    }

    func close() async {
        await backend.incrementClosed()
    }
}

private actor TestGate {
    private var entered = false
    private var released = false
    private var worker: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        observer?.resume()
        observer = nil
        if !released { await withCheckedContinuation { worker = $0 } }
    }

    func waitUntilEntered() async {
        if !entered { await withCheckedContinuation { observer = $0 } }
    }

    func release() {
        released = true
        worker?.resume()
        worker = nil
    }
}

private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: TimeInterval = 100.0
    func advance(by seconds: TimeInterval) {
        lock.lock()
        now += seconds
        lock.unlock()
    }
    func current() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return now
    }
}

private func fastTiming(clock: VirtualClock? = nil) -> WatchTimingConfig {
    let clockNow: @Sendable () -> TimeInterval
    if let clock {
        clockNow = { clock.current() }
    } else {
        clockNow = { ProcessInfo.processInfo.systemUptime }
    }
    return WatchTimingConfig(
        watchStartInterval: 0.001,
        reconnectBackoff: 0.001,
        waitingLiveRetry: 0.001,
        claimSubmitDelay: 0.001,
        claimRateLimitDelay: 0.001,
        discoverySuccessTTL: 300,
        discoveryRetryTTL: 0.001,
        serverRateWindow: 180,
        taskMonitorFailureThreshold: 2,
        clockOffsetNow: clockNow
    )
}

@Test func customThreadsAreCappedAt1000() {
    let clamped = WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1", roomID: "23612045", watchThreads: 1500)
    #expect(clamped.watchThreads == WatchOptions.maxWatchThreads)
    #expect(WatchOptions.maxWatchThreads == 1000)
}

@Test func connectionStartPacerIssues100PermitsOver33Seconds() async throws {
    let clock = VirtualClock()
    let start = clock.current()
    let interval = WatchTimingConfig.standard.watchStartInterval
    let pacer = ConnectionStartPacer(interval: interval, now: { clock.current() }, sleep: { clock.advance(by: $0) })
    try await withThrowingTaskGroup(of: Void.self) { group in
        for route in 0..<100 {
            group.addTask { try await pacer.waitForTurn(accountID: Int64(route % 2)) }
        }
        try await group.waitForAll()
    }
    #expect(abs(clock.current() - start - 33) < 0.001)
}

@Test func accountsShareOnePacerAndCanCancelWhileWaiting() async throws {
    let one = MockWatchBackend()
    let two = MockWatchBackend()
    let clock = VirtualClock()
    let gate = TestGate()
    let waits = LockCounter()
    let interval = 0.5
    let coordinator = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=a; DedeUserID=1", roomID: "1", autoClaim: false),
            WatchOptions(accountID: 2, accountName: "B", cookie: "SESSDATA=b; DedeUserID=2", roomID: "1", autoClaim: false),
        ],
        timing: WatchTimingConfig(watchStartInterval: interval, clockOffsetNow: { clock.current() }),
        clientFactory: { cookie, isRoute in
            MockBilibiliClient(backend: cookie.contains("DedeUserID=1") ? one : two, routeTag: isRoute ? "route" : "main")
        },
        sleep: { seconds in
            if seconds == interval {
                _ = waits.next()
                await gate.wait()
            } else {
                try await Task.sleep(for: .seconds(seconds))
            }
        }
    )
    await coordinator.start()
    for _ in 0..<50 {
        let firstEntered = await one.calls.contains("route:roomEntryAction")
        let secondEntered = await two.calls.contains("route:roomEntryAction")
        if waits.current() > 0 && (firstEntered || secondEntered) { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    let firstStarted = await one.calls.contains("route:roomEntryAction")
    let secondStarted = await two.calls.contains("route:roomEntryAction")
    #expect(firstStarted != secondStarted)
    #expect(waits.current() == 1)
    let pending: Int64 = firstStarted ? 2 : 1
    _ = await coordinator.stopAccount(pending)
    await gate.release()
    _ = await coordinator.stop()
    let cancelled = pending == 1 ? one : two
    #expect(await !cancelled.calls.contains("route:roomEntryAction"))
}

@Test func userFacingSummaryAndBadgesContainNoProtocolJargon() async throws {
    let backend = MockWatchBackend()
    let multi = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "主号", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=x", roomID: "23612045", watchThreads: 2)
        ],
        staggerSeconds: 0.001,
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )
    await multi.start()
    await multi.awaitStartForTest()
    var snap = await multi.snapshot()
    for _ in 0..<200 {
        snap = await multi.snapshot()
        if snap.totalAccepted == 2 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    _ = await multi.stop()
    #expect(snap.totalAccepted == 2)

    let forbidden = ["x25Kn", "心跳", "heartbeat_interval", "secret_rule", "实绩样本"]
    for term in forbidden {
        #expect(!snap.summaryText.contains(term))
        #expect(!snap.networkBadgeText.contains(term))
        for worker in snap.allWorkers {
            #expect(!worker.state.rawValue.contains(term))
            #expect(!worker.message.contains(term))
        }
    }
    #expect(snap.summaryText.contains("路在线"))
}

@Test func liveWatcherEnforcesSessionOrder() async throws {
    let backend = MockWatchBackend()
    await backend.setOmitHeartbeatRotation(true)
    let routeCounter = LockCounter()
    let activeWatcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", checkInterval: 10, autoClaim: false, watchThreads: 2),
        timing: fastTiming(),
        clientFactory: { _, isRoute in
            let tag = isRoute ? "r\(routeCounter.next())" : "main"
            return MockBilibiliClient(backend: backend, routeTag: tag)
        },
        sleep: { _ in
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    )

    await activeWatcher.start()
    for _ in 0..<200 {
        let count = await backend.calls.filter { $0.hasPrefix("r1:") }.count
        if count >= 5 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await activeWatcher.stop()
    _ = await activeWatcher.waitForStop(timeout: 1.0)

    let calls = await backend.calls
    let r1Calls = calls.filter { $0.hasPrefix("r1:") }
    #expect(r1Calls.count >= 5)
    #expect(r1Calls[0] == "r1:roomEntryAction")
    #expect(r1Calls[1] == "r1:getRoomInfo")
    #expect(r1Calls[2] == "r1:x25Kn/E")
    #expect(r1Calls[3].hasPrefix("r1:x25Kn/X:seq=1:ets=100:key=sec-1"))
    // When x25Kn/X omits rotation fields, previous ets and secretKey are preserved
    #expect(r1Calls[4].hasPrefix("r1:x25Kn/X:seq=2:ets=100:key=sec-1"))
}

@Test func roomEntryFailureBlocksX25KnEnter() async throws {
    let backend = MockWatchBackend()
    await backend.setFailRoomEntry(true)
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", watchThreads: 1),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )
    await watcher.start()
    for _ in 0..<200 {
        let entered = await backend.calls.contains("route:roomEntryAction")
        let failed = await watcher.snapshot(includeWorkers: false).failedCount >= 1
        if entered && failed { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)

    let calls = await backend.calls
    #expect(calls.contains("route:roomEntryAction"))
    #expect(!calls.contains("route:x25Kn/E"))
}

@Test func taskMonitorDegradesGracefullyWithoutStoppingWatchWorkers() async throws {
    let backend = MockWatchBackend()
    await backend.setActivityFailures(100)
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", watchThreads: 1),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )

    await watcher.start()
    var degradedSnap = await watcher.snapshot()
    for _ in 0..<200 {
        degradedSnap = await watcher.snapshot()
        if degradedSnap.taskMonitorDegraded && degradedSnap.heartbeatCount > 0 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(degradedSnap.taskMonitorDegraded == true)
    #expect(degradedSnap.heartbeatCount > 0)

    // Recover API and verify degradation clears automatically
    await backend.setActivityFailures(0)
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "12月2日")
    ])
    var recoveredSnap = await watcher.snapshot()
    for _ in 0..<200 {
        recoveredSnap = await watcher.snapshot()
        if !recoveredSnap.taskMonitorDegraded && recoveredSnap.focusedGroup?.nodes.first?.current == 10 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)

    #expect(recoveredSnap.taskMonitorDegraded == false)
    #expect(recoveredSnap.focusedGroup?.nodes.first?.current == 10)
}

@Test func serverCreditRateHandlesMonotonicProgressAndTransientZeroDips() async throws {
    let clock = VirtualClock()
    let backend = MockWatchBackend()
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "12月2日")
    ])

    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", autoClaim: false, watchThreads: 5),
        timing: fastTiming(clock: clock),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )

    await watcher.start()
    for _ in 0..<200 {
        let initial = await watcher.snapshot(includeWorkers: false)
        if initial.lastTaskSync != nil && initial.focusedGroup?.nodes.first?.current == 10 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    // Advance virtual clock by 60s and increase progress from 10 -> 15 (5.0x)
    clock.advance(by: 60)
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 15, target: 60, taskStatus: 1, groupLabel: "12月2日")
    ])
    var snap1 = await watcher.snapshot()
    for _ in 0..<200 {
        snap1 = await watcher.snapshot()
        if snap1.serverCreditRate != nil && snap1.focusedGroup?.nodes.first?.current == 15 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(snap1.serverCreditRate != nil)
    if let rate = snap1.serverCreditRate {
        #expect(abs(rate - 5.0) < 0.05)
    }

    // Transient 0 dip must NOT drop confirmed progress or pollute rate
    let syncsBeforeDip = await backend.calls.filter { $0 == "main:totalv2" }.count
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 0, target: 60, taskStatus: 1, groupLabel: "12月2日")
    ])
    clock.advance(by: 30)
    var snap2 = await watcher.snapshot()
    for _ in 0..<200 {
        let syncsNow = await backend.calls.filter { $0 == "main:totalv2" }.count
        snap2 = await watcher.snapshot()
        if syncsNow > syncsBeforeDip, let rate = snap2.serverCreditRate, abs(rate - (5.0 / 1.5)) < 0.1 {
            break
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)
    #expect(snap2.focusedGroup?.nodes.first?.current == 15)
    let rateAfterDip = try #require(snap2.serverCreditRate)
    #expect(abs(rateAfterDip - (5.0 / 1.5)) < 0.1)
}

@Test func manualRefreshAndBatchClaimPreserveActivityProgress() async {
    let backend = MockWatchBackend()
    let activity = ActivityTaskNode(id: "activity", parentTaskID: "parent", taskName: "观看直播", current: 45, target: 60, taskStatus: 1)
    await backend.setActivityNodes([activity])
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=fixture", roomID: "1", autoClaim: false),
        timing: fastTiming(), clientFactory: { _, _ in MockBilibiliClient(backend: backend) }
    )

    await watcher.refreshProgressOnce()
    #expect(await watcher.snapshot(includeWorkers: false).allTasks == [activity])
    let generic = ActivityTaskNode(id: "generic", taskName: "观看直播", current: 10, target: 10, taskStatus: 2, isActivityTask: false)
    await backend.setUserNodes([generic])
    await watcher.claimCompletedTasks()
    await watcher.awaitClaimForTest()
    #expect(await watcher.snapshot(includeWorkers: false).allTasks == [activity])
    #expect(await backend.calls.contains("main:claimUser:generic"))
}

@Test func missingCurrentStageProgressDoesNotCountAsASuccessfulSync() async throws {
    let backend = MockWatchBackend()
    let now = Date().timeIntervalSince1970
    let past = ActivityTaskNode(id: "past", parentTaskID: "past-parent", taskName: "观看直播", current: 60, target: 60, taskStatus: 3, groupLabel: "DAY1-2", activeStart: now - 7200, activeEnd: now - 3600)
    let today = ActivityTaskNode(id: "today", parentTaskID: "today-parent", taskName: "观看直播", target: 60, groupLabel: "DAY3", activeStart: now - 1800, activeEnd: now + 1800)
    await backend.setActivityNodes([past, today])
    await backend.setActivityProgress([past])
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=fixture", roomID: "1", autoClaim: false),
        timing: fastTiming(), clientFactory: { _, _ in MockBilibiliClient(backend: backend) }
    )

    await watcher.refreshProgressOnce()
    await watcher.refreshProgressOnce()
    let missing = await watcher.snapshot(includeWorkers: false)
    #expect(missing.focusedGroup?.groupLabel == "DAY3")
    #expect(missing.focusedGroup?.nodes.first?.current == nil)
    #expect(missing.lastTaskSync == nil)
    #expect(missing.taskMonitorDegraded)

    var confirmed = today
    confirmed.current = 0
    await backend.setActivityProgress([past, confirmed])
    await watcher.refreshProgressOnce()
    let recovered = await watcher.snapshot(includeWorkers: false)
    #expect(recovered.focusedGroup?.nodes.first?.current == 0)
    #expect(recovered.lastTaskSync != nil)
    #expect(!recovered.taskMonitorDegraded)
}

@Test func nextBilibiliDayAcceptsZeroEvenWhenTheTaskIDIsReused() async throws {
    let backend = MockWatchBackend()
    let iso = ISO8601DateFormatter()
    let before = try #require(iso.date(from: "2026-12-04T23:59:00+08:00")).timeIntervalSince1970
    var node = ActivityTaskNode(id: "daily-reward", parentTaskID: "same-parent", taskName: "观看直播", current: 45, target: 60, taskStatus: 1)
    await backend.setActivityNodes([node])
    await backend.setActivityProgress([node], serverTime: before)
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=fixture", roomID: "1", autoClaim: false),
        timing: fastTiming(), clientFactory: { _, _ in MockBilibiliClient(backend: backend) }
    )
    await watcher.rediscoverTasksOnce()
    #expect(await watcher.snapshot(includeWorkers: false).allTasks.first?.current == 45)

    node.current = 0
    await backend.setActivityProgress([node], serverTime: before + 120)
    await watcher.rediscoverTasksOnce()
    #expect(await watcher.snapshot(includeWorkers: false).allTasks.first?.current == 0)
}

@Test func togglingAutoClaimOnTriggersImmediateClaimWhenAllWatchTasksComplete() async throws {
    let backend = MockWatchBackend()
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-60", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "12月2日")
    ])

    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", autoClaim: false, watchThreads: 1),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )

    await watcher.start()
    for _ in 0..<200 {
        if await watcher.snapshot(includeWorkers: false).lastTaskSync != nil { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    let before = await backend.calls
    #expect(!before.contains("main:claimActivity:cp-60"))

    await watcher.setAutoClaim(true)
    await watcher.awaitClaimForTest()
    let after = await backend.calls
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)
    #expect(after.contains("main:claimActivity:cp-60"))
}

@Test func autoClaimWaitsForPendingWatchTasksAndUnlocksSequentialTiers() async throws {
    let backend = MockWatchBackend()
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-60", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 60, taskStatus: 2, groupLabel: "12月2日"),
        ActivityTaskNode(id: "cp-120", parentTaskID: "p1", taskName: "观看直播", current: 60, target: 120, taskStatus: 1, groupLabel: "12月2日"),
    ])

    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", autoClaim: true, watchThreads: 1),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )

    await watcher.start()
    for _ in 0..<200 {
        if await watcher.snapshot(includeWorkers: false).lastTaskSync != nil { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    // Should NOT claim cp-60 while cp-120 is still pending!
    let callsWhilePending = await backend.calls
    #expect(!callsWhilePending.contains("main:claimActivity:cp-60"))

    // Complete watch progress & simulate rate limit + already-claimed + sequential tier unlock
    await backend.setClaimError(.rateLimited("操作太快"), for: "cp-60")
    await backend.setClaimError(.alreadyClaimed("任务奖励已经领取"), for: "cp-120")
    await backend.setUnlockAfterClaim([
        ActivityTaskNode(id: "cp-180", parentTaskID: "p1", taskName: "观看直播", current: 180, target: 180, taskStatus: 2, groupLabel: "12月2日")
    ])
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-60", parentTaskID: "p1", taskName: "观看直播", current: 120, target: 60, taskStatus: 2, groupLabel: "12月2日"),
        ActivityTaskNode(id: "cp-120", parentTaskID: "p1", taskName: "观看直播", current: 120, target: 120, taskStatus: 2, groupLabel: "12月2日"),
    ])

    for _ in 0..<200 {
        let claimed180 = await backend.calls.contains("main:claimActivity:cp-180")
        let summaryReady = await watcher.snapshot(includeWorkers: false).lastClaimSummary != nil
        if claimed180 && summaryReady { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await watcher.awaitClaimForTest()
    let snap = await watcher.snapshot()
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)

    let allCalls = await backend.calls
    // cp-60 retried after rate limit, cp-120 treated as already claimed, cp-180 unlocked & claimed in same batch!
    #expect(allCalls.filter { $0 == "main:claimActivity:cp-60" }.count == 2)
    #expect(allCalls.contains("main:claimActivity:cp-120"))
    #expect(allCalls.contains("main:claimActivity:cp-180"))
    #expect(snap.lastClaimSummary == "批量领取完成：新领取 2 个，已领取过 1 个，失败 0 个")
}

@Test func multiAccountWatcherDeduplicatesUIDsAndStopsCleanly() async throws {
    let backend = MockWatchBackend()
    let opts = [
        WatchOptions(accountID: 1, accountName: "主号", cookie: "DedeUserID=42; SESSDATA=a; bili_jct=x", roomID: "23612045", watchThreads: 2),
        WatchOptions(accountID: 2, accountName: "别名", cookie: "DedeUserID=42; SESSDATA=b; bili_jct=y", roomID: "23612045", watchThreads: 2),
        WatchOptions(accountID: 3, accountName: "小号", cookie: "DedeUserID=99; SESSDATA=c; bili_jct=z", roomID: "23612045", watchThreads: 3),
    ]
    let multi = MultiAccountWatcher(
        optionsList: opts,
        staggerSeconds: 0.001,
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )
    #expect(await multi.childCount == 2)
    await multi.start()
    await multi.awaitStartForTest()
    var snap = await multi.snapshot()
    for _ in 0..<200 {
        snap = await multi.snapshot()
        if snap.accounts.count == 2 && snap.totalAccepted == 5 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(snap.accounts.count == 2)
    #expect(snap.totalConfiguredRoutes == 5)
    #expect(snap.totalAccepted == 5)

    let stopped = await multi.stop()
    #expect(stopped == true)
    let events = await multi.drainEvents()
    #expect(events.contains { $0.event.message.contains("已与 主号 合并") })
}

@Test func activityParserExtractsAndEnrichesAwardImages() {
    let html = """
    <script>
    window.__BILIACT_EVAPAGEDATA__ = {
        EraTasklistPc: [{
            tasklist: [{
                taskId: 'p-img',
                taskName: '观看直播',
                checkpoints: [{
                    ztasksid: 'cp-img',
                    alias: '观看 30 分钟',
                    awardname: '补给箱',
                    award_img: '//i0.hdslb.com/bfs/activity-plat/award.png',
                    list: [{ limit: 30 }]
                }]
            }]
        }]
    };
    </script>
    """
    let discovery = ActivityParser.discoverActivityTasks(in: html)
    #expect(discovery?.tasks.first?.awardImageURL?.absoluteString == "https://i0.hdslb.com/bfs/activity-plat/award.png")

    let rawNode = ActivityTaskNode(id: "cp-img", parentTaskID: "p-img", taskName: "观看直播", current: 15, target: 30)
    var meta: [String: ActivityTaskNode] = [:]
    if let first = discovery?.tasks.first { meta[first.id] = first }
    let enriched = ActivityParser.enrichNodes([rawNode], with: meta)
    #expect(enriched.first?.awardImageURL?.absoluteString == "https://i0.hdslb.com/bfs/activity-plat/award.png")
}

@Test func manualTaskIDFallsBackToUserTaskProgressAndUserClaim() async throws {
    let backend = MockWatchBackend()
    await backend.setUserNodes([
        ActivityTaskNode(
            id: "legacy-manual-1",
            parentTaskID: nil,
            taskName: "观看直播老活动",
            current: 30,
            target: 30,
            isActivityTask: false,
            rawClaimable: true,
            rawReceived: false
        )
    ])

    let watcher = LiveWatcher(
        options: WatchOptions(
            accountID: 1,
            accountName: "A",
            cookie: "SESSDATA=1; bili_jct=c",
            roomID: "23612045",
            autoClaim: true,
            manualTaskIDs: ["legacy-manual-1"],
            watchThreads: 1
        ),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
    )

    await watcher.start()
    for _ in 0..<200 {
        if await backend.calls.contains("main:claimUser:legacy-manual-1") { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    await watcher.awaitClaimForTest()
    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)

    let calls = await backend.calls
    #expect(calls.contains("main:userTaskProgress"))
    #expect(calls.contains("main:claimUser:legacy-manual-1"))
}

@Test func filtersDailyUtilityTimerAndSortsMergedStageByDuration() {
    let html = """
    <script>
    window.__BILIACT_EVAPAGEDATA__ = {
        "name": "Root",
        "slots": [
            {
                "name": "EraTasklistPc",
                "props": {
                    "tasklist": [
                        {
                            "taskId": "timer-parent",
                            "taskName": "计时器",
                            "taskDes": "计时器仅用于每日观赛计时  每日00：00刷新",
                            "awardName": "1",
                            "taskType": 1,
                            "statisticType": 1,
                            "checkpoints": [
                                { "ztasksid": "timer-cp", "alias": "计时器", "awardname": "1", "status": 1, "list": [{ "limit": 480 }] }
                            ]
                        }
                    ]
                }
            },
            {
                "name": "EvaTabs.Panel",
                "props": {
                    "tabItem": { "tabItemProps": { "textContent": { "content": "DAY1-2" } } }
                },
                "children": [
                    {
                        "name": "EraTasklistPc",
                        "props": {
                            "tasklist": [
                                {
                                    "taskId": "p-day1-a",
                                    "taskName": "DAY1-2观看直播",
                                    "taskType": 2,
                                    "statisticType": 1,
                                    "checkpoints": [
                                        { "ztasksid": "cp-30-a", "alias": "观看直播30分钟", "awardname": "200助威", "status": 3, "list": [{ "limit": 30 }] },
                                        { "ztasksid": "cp-330-a", "alias": "观看直播330分钟", "awardname": "200助威", "status": 3, "list": [{ "limit": 330 }] }
                                    ]
                                }
                            ]
                        }
                    },
                    {
                        "name": "EraTasklistPc",
                        "props": {
                            "tasklist": [
                                {
                                    "taskId": "p-day1-b",
                                    "taskName": "DAY1-2观看直播",
                                    "taskType": 2,
                                    "statisticType": 1,
                                    "checkpoints": [
                                        { "ztasksid": "cp-30-b", "alias": "观看直播30分钟", "awardname": "火红木棉", "status": 3, "list": [{ "limit": 30 }] },
                                        { "ztasksid": "cp-60-b", "alias": "观看直播60分钟", "awardname": "100竞技点数", "status": 3, "list": [{ "limit": 60 }] },
                                        { "ztasksid": "cp-480-b", "alias": "观看直播480分钟", "awardname": "1份电竞补给", "status": 3, "list": [{ "limit": 480 }] }
                                    ]
                                }
                            ]
                        }
                    }
                ]
            },
            {
                "name": "EvaTabs.Panel",
                "props": {
                    "tabItem": { "tabItemProps": { "textContent": { "content": "DAY3" } } }
                },
                "children": [
                    {
                        "name": "EraTasklistPc",
                        "props": {
                            "tasklist": [
                                {
                                    "taskId": "p-day3",
                                    "taskName": "DAY3观看直播",
                                    "taskType": 2,
                                    "statisticType": 1,
                                    "checkpoints": [
                                        { "ztasksid": "cp-d3-30", "alias": "观看直播30分钟", "awardname": "200助威", "status": 1, "list": [{ "limit": 30 }] }
                                    ]
                                }
                            ]
                        }
                    }
                ]
            }
        ]
    };
    </script>
    """

    let discovery = ActivityParser.discoverActivityTasks(in: html)
    #expect(discovery != nil)
    #expect(discovery?.trackingTaskIDs == ["p-day1-a", "p-day1-b", "p-day3"])
    #expect(discovery?.claimTaskIDs.contains("timer-parent") == false)
    #expect(discovery?.groups == ["DAY1-2", "DAY3"])

    // Simulate runtime where a stale utility timer node somehow arrives in totalv2 with DAY1-2 label
    let contaminated: [ActivityTaskNode] = [
        ActivityTaskNode(
            id: "timer-parent",
            parentTaskID: "timer-parent",
            taskName: "计时器",
            taskDescription: "计时器仅用于每日观赛计时  每日00：00刷新",
            awardName: "1",
            current: 36,
            target: 480,
            taskStatus: 1,
            groupLabel: "DAY1-2",
            groupIndex: 0
        )
    ] + discovery!.tasks.map { node in
        var copy = node
        copy.current = node.groupLabel == "DAY1-2" ? 480 : 0
        return copy
    }

    let focused = ActivityParser.focusTaskNodes(contaminated)
    #expect(focused.groupLabel == "DAY1-2")
    #expect(focused.allReceived == true)
    #expect(focused.nodes.contains(where: { $0.id == "timer-parent" }) == false)
    #expect(focused.nodes.compactMap(\.target) == [30, 30, 60, 330, 480])

    let stages = ActivityParser.stageGroups(from: contaminated)
    #expect(stages.map(\.label) == ["DAY1-2", "DAY3"])
    #expect(stages[0].isFocused == true)
    #expect(stages[0].allReceived == true)
    #expect(stages[1].isFocused == false)
    #expect(stages[1].nodes.count == 1)
}

@Test func multiAccountWatcherExitsCleanlyWhenAllAccountsExpire() async throws {
    let backendA = MockWatchBackend()
    let backendB = MockWatchBackend()
    await backendA.setLoggedIn(false)
    await backendB.setLoggedIn(false)

    let coord = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "ExpiredA", cookie: "SESSDATA=a; DedeUserID=1; bili_jct=c", roomID: "23612045", watchThreads: 1),
            WatchOptions(accountID: 2, accountName: "ExpiredB", cookie: "SESSDATA=b; DedeUserID=2; bili_jct=c", roomID: "23612045", watchThreads: 1),
        ],
        staggerSeconds: 0.001,
        timing: fastTiming(),
        clientFactory: { cookie, isRoute in
            let backend = cookie.contains("SESSDATA=a") ? backendA : backendB
            return MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main")
        },
        sleep: { _ in try await Task.sleep(nanoseconds: 2_000_000) }
    )

    await coord.start()
    await coord.awaitStartForTest()
    var snap = await coord.snapshot(includeWorkers: false)
    for _ in 0..<200 {
        snap = await coord.snapshot(includeWorkers: false)
        if !snap.running && snap.accounts.allSatisfy(\.loginExpired) { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(snap.running == false)
    #expect(snap.accounts.allSatisfy { $0.loginExpired })
    _ = await coord.stop()
}

@Test func multiAccountWatcherStopsSingleAccountWithoutAffectingOthers() async throws {
    let backendA = MockWatchBackend()
    let backendB = MockWatchBackend()

    let coord = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "UserA", cookie: "SESSDATA=a; DedeUserID=1; bili_jct=c", roomID: "23612045", watchThreads: 2),
            WatchOptions(accountID: 2, accountName: "UserB", cookie: "SESSDATA=b; DedeUserID=2; bili_jct=c", roomID: "23612045", watchThreads: 2),
        ],
        staggerSeconds: 0.001,
        timing: fastTiming(),
        clientFactory: { cookie, isRoute in
            let backend = cookie.contains("SESSDATA=a") ? backendA : backendB
            return MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main")
        },
        sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
    )

    await coord.start()
    await coord.awaitStartForTest()
    for _ in 0..<200 {
        let snap = await coord.snapshot(includeWorkers: false)
        if snap.totalAccepted == 4 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    let stillActive = await coord.stopAccount(1)
    #expect(stillActive == true)
    let remainingSnap = await coord.snapshot(includeWorkers: false)
    #expect(remainingSnap.running == true)
    #expect(remainingSnap.accounts.map(\.accountID) == [2])

    let noneLeft = await coord.stopAccount(2)
    #expect(noneLeft == false)
    let emptySnap = await coord.snapshot(includeWorkers: false)
    #expect(emptySnap.running == false)
    #expect(emptySnap.accounts.isEmpty)
}

@Test func multiAccountBatchClaimsOnlyTheGivenAccounts() async throws {
    let backendA = MockWatchBackend()
    let backendB = MockWatchBackend()
    let reward = ActivityTaskNode(id: "reward", parentTaskID: "parent", taskName: "观看直播", current: 30, target: 30, taskStatus: 2)
    await backendA.setActivityNodes([reward])
    await backendB.setActivityNodes([reward])
    let coordinator = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=a; DedeUserID=1", roomID: "1", autoClaim: false),
            WatchOptions(accountID: 2, accountName: "B", cookie: "SESSDATA=b; DedeUserID=2", roomID: "1", autoClaim: false),
        ],
        staggerSeconds: 0,
        timing: fastTiming(),
        clientFactory: { cookie, _ in MockBilibiliClient(backend: cookie.contains("DedeUserID=1") ? backendA : backendB) }
    )
    await coordinator.claimCompletedTasks(accountIDs: [2])
    await coordinator.awaitClaimForTest()
    for _ in 0..<40 {
        if await backendB.calls.contains("main:claimActivity:reward") { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    let claimsOnA = await backendA.calls.filter { $0.contains(":claim") }
    let claimsOnB = await backendB.calls.filter { $0.contains(":claim") }
    _ = await coordinator.stop()
    #expect(claimsOnA.isEmpty)
    #expect(claimsOnB == ["main:claimActivity:reward"])
}

@Test(arguments: [1, 3])
func accountsStartWithoutWaitingForTheBatchClaimInterval(count: Int) async {
    let waits = LockCounter()
    let claimInterval = 1.25
    let coordinator = MultiAccountWatcher(
        optionsList: (1...count).map { id in
            WatchOptions(accountID: Int64(id), accountName: "Account \(id)",
                         cookie: "SESSDATA=s; DedeUserID=\(id)", roomID: "23612045", autoClaim: false)
        },
        staggerSeconds: claimInterval,
        timing: fastTiming(),
        clientFactory: { _, _ in MockBilibiliClient(backend: MockWatchBackend()) },
        sleep: { seconds in
            if seconds == claimInterval { _ = waits.next() }
            else { try await Task.sleep(for: .seconds(20)) }
        }
    )

    await coordinator.start()
    await coordinator.awaitStartForTest()

    let snapshot = await coordinator.snapshot(includeWorkers: false)
    #expect(snapshot.accounts.count == count)
    #expect(snapshot.accounts.allSatisfy { $0.running })
    #expect(waits.current() == 0)
    _ = await coordinator.stop()
}

@Test func guardActionResolverCoversAllStates() {
    // 1. No accounts -> single sign-in action, no claim button
    let emptyState = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 0,
        guarding: false,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: false,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: false,
        unfinishedParticipatingCount: 0,
        claimableCount: 0,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(emptyState == GuardActionPresentation(primary: .signIn))

    // 2. Needs relogin -> single relogin action
    let reloginState = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: false,
        selectedAccountNeedsLogin: true,
        selectedAccountAllClaimed: false,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: false,
        unfinishedParticipatingCount: 1,
        claimableCount: 2,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(reloginState == GuardActionPresentation(primary: .relogin))

    // 3. Guarding with 0 claimables hides claim button
    let guardingQuiet = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: true,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: false,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: false,
        unfinishedParticipatingCount: 1,
        claimableCount: 0,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(guardingQuiet == GuardActionPresentation(primary: .stopGuard, secondaryClaimCount: nil, isClaimingSecondary: false))

    // 4. Guarding with 2 claimables shows orange claim count
    let guardingClaimable = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: true,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: false,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: false,
        unfinishedParticipatingCount: 1,
        claimableCount: 2,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(guardingClaimable == GuardActionPresentation(primary: .stopGuard, secondaryClaimCount: 2, isClaimingSecondary: false))

    // 5. Watch completed + claimables pending -> claim becomes primary action
    let claimPrimary = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: false,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: false,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: true,
        unfinishedParticipatingCount: 1,
        claimableCount: 3,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(claimPrimary == GuardActionPresentation(primary: .claimAllPrimary(count: 3, claiming: false)))

    // 6. All claimed + autoStop ON -> resting completed state with force-start hatch
    let completedResting = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: false,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: true,
        allParticipatingClaimed: true,
        allParticipatingWatchCompleted: true,
        unfinishedParticipatingCount: 0,
        claimableCount: 0,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(completedResting == GuardActionPresentation(
        primary: .completedResting,
        secondaryClaimCount: nil,
        isClaimingSecondary: false,
        showForceStartMenuAction: true,
        showsCompletedBadge: true
    ))

    // 7. All claimed + autoStop OFF -> standby watch mode
    let standby = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 1,
        guarding: false,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: true,
        allParticipatingClaimed: true,
        allParticipatingWatchCompleted: true,
        unfinishedParticipatingCount: 0,
        claimableCount: 0,
        isClaiming: false,
        autoStopWhenCompleted: false
    ))
    #expect(standby == GuardActionPresentation(
        primary: .standbyWatch,
        secondaryClaimCount: nil,
        isClaimingSecondary: false,
        showForceStartMenuAction: false,
        showsCompletedBadge: true
    ))

    // 8. Multi-account: selected account done, 1 participating account still unfinished
    let multiRemaining = GuardActionResolver.resolve(GuardActionInput(
        accountCount: 2,
        guarding: false,
        selectedAccountNeedsLogin: false,
        selectedAccountAllClaimed: true,
        allParticipatingClaimed: false,
        allParticipatingWatchCompleted: false,
        unfinishedParticipatingCount: 1,
        claimableCount: 0,
        isClaiming: false,
        autoStopWhenCompleted: true
    ))
    #expect(multiRemaining == GuardActionPresentation(primary: .startGuard(remainingAccounts: 1)))
}

@Test func nextUpcomingStageSelectsEarliestFutureStageInBilibiliTimeZone() {
    // 2026-12-03 18:00:00 UTC+8
    let now: TimeInterval = 1_796_292_000
    let stages = [
        TaskStageGroup(label: "DAY1-2", sortIndex: 0, nodes: [], isFocused: true, activeStart: now - 3600, activeEnd: now + 3600),
        TaskStageGroup(label: "DAY5", sortIndex: 2, nodes: [], isFocused: false, activeStart: now + 172_800, activeEnd: now + 259_200),
        TaskStageGroup(label: "DAY3", sortIndex: 1, nodes: [], isFocused: false, activeStart: now + 86_400, activeEnd: now + 172_800),
    ]

    let upcoming = GuardActionResolver.nextUpcomingStage(from: stages, now: now)
    #expect(upcoming?.label == "DAY3")
    #expect(upcoming?.formattedStartTime == "12月4日 18:00")
    #expect(GuardActionResolver.nextUpcomingStage(from: stages, now: now + 300_000) == nil)
}

@Test(arguments: [true, false])
func singleAndBatchClaimsShareOneSlotPerAccount(singleFirst: Bool) async {
    let backend = MockWatchBackend()
    let gate = TestGate()
    let clients = LockCounter()
    await backend.setClaimGate(gate)
    await backend.setActivityNodes([
        ActivityTaskNode(id: "tier", parentTaskID: "parent", taskName: "观看直播", awardName: "奖品",
                         current: 60, target: 30, taskStatus: 2, groupLabel: "DAY1")
    ])
    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "Test", cookie: "SESSDATA=s; DedeUserID=1; bili_jct=c",
                              roomID: "23612045", autoClaim: false),
        timing: fastTiming(),
        clientFactory: { _, _ in
            MockBilibiliClient(backend: backend, routeTag: clients.next() == 1 ? "paused-claim" : "overlapping-claim")
        }
    )

    let single: Task<Void, Never>?
    if singleFirst {
        single = Task { await watcher.claimSingleTask(taskID: "tier", isActivityTask: true) }
    } else {
        single = nil
        await watcher.claimCompletedTasks()
    }
    await gate.waitUntilEntered()
    if singleFirst {
        await watcher.claimCompletedTasks()
    } else {
        await watcher.claimSingleTask(taskID: "tier", isActivityTask: true)
    }
    let events = await watcher.drainEvents()
    #expect(events.contains { $0.message == "正在领奖，请稍候" })
    await gate.release()
    await single?.value
    await watcher.awaitClaimForTest()

    let submissions = await backend.calls.filter { $0.hasSuffix(":claimActivity:tier") }
    #expect(submissions == ["paused-claim:claimActivity:tier"])
    #expect(await watcher.snapshot(includeWorkers: false).claiming == false)
}

@Test func oneAccountClaimingDoesNotBlockTheSameRewardForAnotherAccount() async {
    let firstBackend = MockWatchBackend()
    let secondBackend = MockWatchBackend()
    let gate = TestGate()
    await firstBackend.setClaimGate(gate)
    let coordinator = MultiAccountWatcher(
        optionsList: (1...2).map { id in
            WatchOptions(accountID: Int64(id), accountName: "Account \(id)",
                         cookie: "SESSDATA=s; DedeUserID=\(id); bili_jct=c", roomID: "23612045", autoClaim: false)
        },
        clientFactory: { cookie, _ in
            if cookie.contains("DedeUserID=1") {
                return MockBilibiliClient(backend: firstBackend, routeTag: "paused-claim")
            }
            return MockBilibiliClient(backend: secondBackend)
        }
    )

    let first = Task { await coordinator.claimSingleTask(accountID: 1, taskID: "tier", isActivityTask: true) }
    await gate.waitUntilEntered()
    let secondHandled = await coordinator.claimSingleTask(accountID: 2, taskID: "tier", isActivityTask: true)
    #expect(secondHandled)
    #expect(await secondBackend.calls.contains("main:claimActivity:tier"))
    await gate.release()
    #expect(await first.value)
}

@Test func activityDiscoveryRejectsUnofficialURLsBeforeSendingCookies() async {
    let client = LiveBilibiliClient(cookieHeader: "SESSDATA=fixture")
    for address in ["https://example.invalid/activity", "http://www.bilibili.com/activity"] {
        do {
            _ = try await client.discoverLiveActivityTasks(roomID: "23612045", activityURL: URL(string: address))
            Issue.record("Expected the activity URL to be rejected")
        } catch {
            #expect(error as? BilibiliAPIError == .invalidResponse("活动页须使用 HTTPS 的 B 站链接"))
        }
    }
    await client.close()
}

@Test func liveWatcherDefersRouteClientCreationWhileRoomIsOffline() async throws {
    let backend = MockWatchBackend()
    await backend.setRoomIsLive(false)
    let routeFactoryCount = LockCounter()

    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", watchThreads: 20),
        timing: fastTiming(),
        clientFactory: { _, isRoute in
            if isRoute { _ = routeFactoryCount.next() }
            return MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main")
        },
        sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
    )

    await watcher.start()
    var waitingSnap = await watcher.snapshot(includeWorkers: false)
    for _ in 0..<200 {
        waitingSnap = await watcher.snapshot(includeWorkers: false)
        if waitingSnap.isWaitingForLive && waitingSnap.waitingCount == 20 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(waitingSnap.isWaitingForLive == true)
    #expect(waitingSnap.waitingCount == 20)
    // While waiting offline, zero route clients should have been created!
    #expect(routeFactoryCount.current() == 0)

    await backend.setRoomIsLive(true)
    for _ in 0..<100 {
        if routeFactoryCount.current() >= 1 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    // Once room goes live, route clients are allocated lazily.
    #expect(routeFactoryCount.current() >= 1)

    await watcher.stop()
    _ = await watcher.waitForStop(timeout: 1.0)
}

@Test func liveWatcherClaimsOnlyRequestedSingleTask() async throws {
    let backend = MockWatchBackend()
    await backend.setActivityNodes([
        ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播 30 分钟", awardName: "奖励 1", current: 60, target: 30, taskStatus: 2, groupLabel: "DAY1-2"),
        ActivityTaskNode(id: "cp-2", parentTaskID: "p1", taskName: "观看直播 60 分钟", awardName: "奖励 2", current: 60, target: 60, taskStatus: 2, groupLabel: "DAY1-2"),
    ])

    let watcher = LiveWatcher(
        options: WatchOptions(accountID: 1, accountName: "A", cookie: "SESSDATA=1; bili_jct=c", roomID: "23612045", watchThreads: 1),
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
    )

    await watcher.claimSingleTask(taskID: "cp-1", isActivityTask: true)
    let calls = await backend.calls
    let updatedNodes = await backend.activityNodes
    #expect(calls.contains("main:claimActivity:cp-1"))
    #expect(!calls.contains("main:claimActivity:cp-2"))
    #expect(updatedNodes[0].taskStatus == 3)
    #expect(updatedNodes[1].taskStatus == 2)
}

@Test func multiAccountWatcherSummarySnapshotSkipsWorkersUntilFetchedOnDemand() async throws {
    let backend = MockWatchBackend()
    let coord = MultiAccountWatcher(
        optionsList: [
            WatchOptions(accountID: 1, accountName: "UserA", cookie: "SESSDATA=a; DedeUserID=1; bili_jct=c", roomID: "23612045", watchThreads: 8),
        ],
        staggerSeconds: 0.001,
        timing: fastTiming(),
        clientFactory: { _, isRoute in MockBilibiliClient(backend: backend, routeTag: isRoute ? "route" : "main") },
        sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
    )

    await coord.start()
    await coord.awaitStartForTest()
    var lite = await coord.snapshot(includeWorkers: false)
    for _ in 0..<200 {
        lite = await coord.snapshot(includeWorkers: false)
        if lite.totalAccepted == 8 { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(lite.totalAccepted == 8)
    #expect(lite.allWorkers.isEmpty)
    #expect(lite.totalConfiguredRoutes == 8)

    let fullWorkers = await coord.fetchAllWorkers()
    #expect(fullWorkers.count == 8)

    _ = await coord.stop()
}

private final class LockCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

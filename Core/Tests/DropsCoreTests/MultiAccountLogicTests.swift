@testable import DropsCore
import Foundation
import Testing

// MARK: - Local Mock Helpers

private actor LogicMockBackend {
    var loggedIn = true
    var roomIsLive = true
    var failRoomEntry = false
    var roomInfosQueue: [RoomInfo] = []
    var repeatLastQueuedRoom = false
    var lastQueuedRoom: RoomInfo?
    var fixedRoomID: Int = 23_612_045
    var activityNodes: [ActivityTaskNode] = []
    var getRoomInfoDelaySeconds: TimeInterval = 0
    var calls: [String] = []

    func setLoggedIn(_ value: Bool) { loggedIn = value }
    func setRoomIsLive(_ value: Bool) { roomIsLive = value }
    func setFailRoomEntry(_ value: Bool) { failRoomEntry = value }
    func setRoomInfosQueue(_ queue: [RoomInfo], repeatLast: Bool = false) {
        roomInfosQueue = queue
        repeatLastQueuedRoom = repeatLast
        lastQueuedRoom = nil
    }
    func setActivityNodes(_ nodes: [ActivityTaskNode]) { activityNodes = nodes }
    func setGetRoomInfoDelay(_ seconds: TimeInterval) { getRoomInfoDelaySeconds = seconds }

    func record(_ call: String) { calls.append(call) }

    func nextRoomInfo(requestedRoomID: String) -> RoomInfo {
        if !roomInfosQueue.isEmpty {
            let next = roomInfosQueue.removeFirst()
            lastQueuedRoom = next
            return next
        }
        if repeatLastQueuedRoom, let lastQueuedRoom {
            return lastQueuedRoom
        }
        return RoomInfo(
            roomID: Int(requestedRoomID) ?? fixedRoomID,
            title: "Test Room",
            liveStatus: roomIsLive ? 1 : 0,
            online: 1000,
            anchor: "Anchor",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: roomIsLive ? "直播中" : "未开播"
        )
    }
}

private final class LogicMockClient: BilibiliWatchClient, @unchecked Sendable {
    let backend: LogicMockBackend
    let routeTag: String

    init(backend: LogicMockBackend, routeTag: String = "main") {
        self.backend = backend
        self.routeTag = routeTag
    }

    func checkLogin() async throws -> LoginInfo {
        await backend.record("\(routeTag):checkLogin")
        let loggedIn = await backend.loggedIn
        return LoginInfo(
            loggedIn: loggedIn,
            uname: loggedIn ? "User" : "",
            mid: loggedIn ? 10001 : 0,
            message: loggedIn ? "" : "登录已过期"
        )
    }

    func getRoomInfo(roomID: String) async throws -> RoomInfo {
        let delay = await backend.getRoomInfoDelaySeconds
        if delay > 0 {
            await withCheckedContinuation { cont in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    cont.resume()
                }
            }
        }
        await backend.record("\(routeTag):getRoomInfo")
        return await backend.nextRoomInfo(requestedRoomID: roomID)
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

    func inRoomHeartbeat(
        room: RoomInfo,
        sequence: Int,
        interval: Int,
        ets: Int,
        secretKey: String,
        secretRule: [Int]
    ) async throws -> HeartbeatResponse {
        await backend.record("\(routeTag):x25Kn/X:\(sequence)")
        return HeartbeatResponse(heartbeatInterval: 60, timestamp: ets + 60, secretKey: "sec-\(sequence + 1)", secretRule: [0])
    }

    func discoverLiveActivityTasks(roomID: String, activityURL: URL?) async throws -> ActivityDiscoveryResult {
        await backend.record("\(routeTag):discover")
        let nodes = await backend.activityNodes
        let tracking = Array(Set(nodes.compactMap(\.parentTaskID)))
        return ActivityDiscoveryResult(
            tasks: nodes,
            trackingTaskIDs: tracking,
            claimTaskIDs: nodes.map(\.id),
            groups: ["DAY1"],
            serverTime: Date().timeIntervalSince1970
        )
    }

    func getActivityTaskProgress(taskIDs: [String]) async throws -> (nodes: [ActivityTaskNode], trackingIDs: [String], serverTime: TimeInterval?) {
        await backend.record("\(routeTag):totalv2")
        let nodes = await backend.activityNodes
        return (nodes, taskIDs, Date().timeIntervalSince1970)
    }

    func getUserTaskProgress(upID: Int64, taskID: String?) async throws -> [ActivityTaskNode] {
        []
    }

    func claimActivityMissionReward(taskID: String) async throws {}
    func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {}
    func close() async {}
}

private final class LogicVirtualClock: @unchecked Sendable {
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

private func logicFastTiming(clock: LogicVirtualClock? = nil) -> WatchTimingConfig {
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

private func waitForSnapshot(
    _ coordinator: MultiAccountWatcher,
    includeWorkers: Bool = true,
    timeoutIterations: Int = 200,
    until predicate: (MultiAccountWatchSnapshot) -> Bool
) async throws -> MultiAccountWatchSnapshot {
    var last = await coordinator.snapshot(includeWorkers: includeWorkers)
    for _ in 0..<timeoutIterations {
        if predicate(last) {
            return last
        }
        try await Task.sleep(nanoseconds: 10_000_000)
        last = await coordinator.snapshot(includeWorkers: includeWorkers)
    }
    return last
}

// MARK: - R1: Multi-Account Route Count & Speed Presentation

@Suite("Multi-Account Route & Progress Logic")
struct MultiAccountLogicTests {

    @Test func routeCountFormatterIdleClarifiesSingleAndMultiAccountConcurrency() {
        let single100 = RouteCountFormatter.formatIdle(perAccountThreads: 100, accountCount: 1)
        #expect(single100.title == "并发路数")
        #expect(single100.valueText == "100 路")
        #expect(single100.breakdownText == nil)
        #expect(single100.totalRoutes == 100)
        #expect(single100.highConcurrencyWarning == nil)

        let single101 = RouteCountFormatter.formatIdle(perAccountThreads: 101, accountCount: 1)
        #expect(single101.totalRoutes == 101)
        #expect(single101.highConcurrencyWarning != nil)

        let three100 = RouteCountFormatter.formatIdle(perAccountThreads: 100, accountCount: 3)
        #expect(three100.title == "每号并发")
        #expect(three100.valueText == "100 路/号")
        #expect(three100.totalRoutes == 300)
        #expect(three100.breakdownText?.contains("3") == true)
        #expect(three100.breakdownText?.contains("300") == true)
        #expect(three100.highConcurrencyWarning != nil)
        #expect(three100.highConcurrencyWarning?.contains("300") == true)

        let two60 = RouteCountFormatter.formatIdle(perAccountThreads: 60, accountCount: 2)
        #expect(two60.title == "每号并发")
        #expect(two60.valueText == "60 路/号")
        #expect(two60.totalRoutes == 120)
        #expect(two60.highConcurrencyWarning != nil)

        let two40 = RouteCountFormatter.formatIdle(perAccountThreads: 40, accountCount: 2)
        #expect(two40.totalRoutes == 80)
        #expect(two40.highConcurrencyWarning == nil)
    }

    @Test func routeCountFormatterActiveFormatsSingleUniformAndMixedAccounts() {
        let three100 = RouteCountFormatter.formatActive(
            accepted: 300,
            total: 300,
            accountCount: 3,
            perAccountConfigured: 100
        )
        #expect(three100.tileValue == "100 路/号")
        #expect(three100.tileDetail?.contains("300/300") == true)
        #expect(three100.tileDetail?.contains("3") == true)
        #expect(three100.compactText.contains("100"))
        #expect(three100.compactText.contains("300/300"))

        let single100 = RouteCountFormatter.formatActive(
            accepted: 100,
            total: 100,
            accountCount: 1,
            perAccountConfigured: 100
        )
        #expect(single100.tileValue == "100/100")
        #expect(single100.tileDetail == nil)

        let mixed = RouteCountFormatter.formatActive(
            accepted: 5,
            total: 5,
            accountCount: 2,
            perAccountConfigured: nil
        )
        #expect(mixed.tileValue == "5/5")
        #expect(mixed.tileDetail?.contains("2") == true)
    }

    @Test func multiAccountWatcherUniformThreeAccountsReportsPerAccountRoutesAndPerAccountRate() async throws {
        let clock = LogicVirtualClock()
        let backends = (1...3).map { _ in LogicMockBackend() }
        for b in backends {
            await b.setActivityNodes([
                ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
            ])
        }

        let coordinator = MultiAccountWatcher(
            optionsList: (1...3).map { id in
                WatchOptions(
                    accountID: Int64(id),
                    accountName: "号\(id)",
                    cookie: "DedeUserID=\(id); SESSDATA=s\(id); bili_jct=c\(id)",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 4
                )
            },
            staggerSeconds: 0.001,
            timing: logicFastTiming(clock: clock),
            clientFactory: { cookie, isRoute in
                let idx = (1...3).first { cookie.contains("DedeUserID=\($0)") } ?? 1
                return LogicMockClient(backend: backends[idx - 1], routeTag: isRoute ? "route" : "main")
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        _ = try await waitForSnapshot(coordinator, includeWorkers: false) {
            $0.totalAccepted == 12 && $0.accounts.allSatisfy { $0.lastTaskSync != nil }
        }

        // Advance 60s and add +1 minute on every account (1.0x per account, NOT 3.0x)
        clock.advance(by: 60)
        for b in backends {
            await b.setActivityNodes([
                ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 11, target: 60, taskStatus: 1, groupLabel: "DAY1")
            ])
        }
        let snap = try await waitForSnapshot(coordinator) {
            $0.totalAccepted == 12
                && $0.accounts.allSatisfy {
                    $0.serverCreditRate != nil && ($0.focusedGroup?.nodes.first?.current ?? 0) >= 11
                }
        }
        _ = await coordinator.stop()

        #expect(snap.activeAccountCount == 3)
        #expect(snap.expiredAccountCount == 0)
        #expect(snap.perAccountConfiguredRoutes == 4)
        #expect(snap.totalConfiguredRoutes == 12)
        #expect(snap.totalAccepted == 12)
        #expect(snap.summaryText.contains("每号 4 路"))
        #expect(snap.summaryText.contains("12/12"))

        let avgRate = try #require(snap.averageServerCreditRate)
        #expect(abs(avgRate - 1.0) < 0.05)
        let range = try #require(snap.serverCreditRateRange)
        #expect(abs(range.lowerBound - 1.0) < 0.05)
        #expect(abs(range.upperBound - 1.0) < 0.05)
        #expect(snap.networkBadgeText == "约 1.0x")
        #expect(!snap.networkBadgeText.contains("3.0x"))
    }

    @Test func multiAccountWatcherHeterogeneousThreadsAndRatesReportRangeClearly() async throws {
        let clock = LogicVirtualClock()
        let backendA = LogicMockBackend()
        let backendB = LogicMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-a", parentTaskID: "pa", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-b", parentTaskID: "pb", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 3),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(clock: clock),
            clientFactory: { cookie, isRoute in
                let backend = cookie.contains("DedeUserID=1") ? backendA : backendB
                return LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main")
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        _ = try await waitForSnapshot(coordinator, includeWorkers: false) {
            $0.totalAccepted == 5 && $0.accounts.allSatisfy { $0.lastTaskSync != nil }
        }

        clock.advance(by: 60)
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-a", parentTaskID: "pa", taskName: "观看直播", current: 11, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-b", parentTaskID: "pb", taskName: "观看直播", current: 12, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        let snap = try await waitForSnapshot(coordinator) {
            let accA = $0.accounts.first { $0.accountID == 1 }
            let accB = $0.accounts.first { $0.accountID == 2 }
            return $0.totalAccepted == 5
                && accA?.serverCreditRate != nil
                && accB?.serverCreditRate != nil
                && (accA?.focusedGroup?.nodes.first?.current ?? 0) >= 11
                && (accB?.focusedGroup?.nodes.first?.current ?? 0) >= 12
        }
        _ = await coordinator.stop()

        #expect(snap.activeAccountCount == 2)
        #expect(snap.perAccountConfiguredRoutes == nil)
        #expect(snap.totalConfiguredRoutes == 5)
        #expect(snap.totalAccepted == 5)
        #expect(snap.summaryText.contains("共 5/5 路在线"))
        #expect(snap.networkBadgeText == "约 1.0–2.0x")
    }

    @Test func multiAccountWatcherZeroCreditRateReportsNoNewDurationAndRunningBadge() async throws {
        let clock = LogicVirtualClock()
        let backendA = LogicMockBackend()
        let backendB = LogicMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-a", parentTaskID: "pa", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-b", parentTaskID: "pb", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 2),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(clock: clock),
            clientFactory: { cookie, isRoute in
                let backend = cookie.contains("DedeUserID=1") ? backendA : backendB
                return LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main")
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        _ = try await waitForSnapshot(coordinator, includeWorkers: false) {
            $0.totalAccepted == 4 && $0.accounts.allSatisfy { $0.lastTaskSync != nil }
        }

        // Advance >= 60s with zero progress delta -> serverCreditRate == 0.0
        clock.advance(by: 65)
        let snap = try await waitForSnapshot(coordinator, includeWorkers: false) {
            $0.totalAccepted == 4 && $0.accounts.allSatisfy { $0.serverCreditRate != nil }
        }
        _ = await coordinator.stop()

        #expect(snap.averageServerCreditRate == 0.0)
        #expect(snap.summaryText.contains("暂未检测到新增时长"))
        #expect(!snap.summaryText.contains("约 0.0x"))
        #expect(snap.networkBadgeText == "运行中")
    }

    // MARK: - R2: Multi-Account Differing Progress, Scheduling, Day Boundary & Expired Accounts

    @Test func summarizeIdentifiesBottleneckAndMenuBarStatusAcrossDifferingProgress() {
        let accA = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            running: true,
            currentMinutes: 60,
            targetMinutes: 60,
            hasConfirmedProgress: true,
            allWatchCompleted: true,
            allClaimed: true
        )
        let accB = AccountProgressInput(
            accountID: 2,
            accountName: "B",
            synced: true,
            running: true,
            currentMinutes: 15,
            targetMinutes: 60,
            hasConfirmedProgress: true
        )
        let accC = AccountProgressInput(
            accountID: 3,
            accountName: "C",
            synced: true,
            running: true,
            currentMinutes: 30,
            targetMinutes: 60,
            hasConfirmedProgress: true
        )

        let summary = MultiAccountProgressEvaluator.summarize([accA, accB, accC])
        #expect(summary.participatingCount == 3)
        #expect(summary.finishedClaimedCount == 1)
        #expect(summary.unfinishedCount == 2)
        #expect(summary.bottleneckAccount?.accountID == 2)
        #expect(!summary.allParticipatingClaimed)
        #expect(summary.menuBarStatusText(guarding: true, selected: accA) == "15/60m · 2号")
        #expect(summary.menuBarStatusText(guarding: false, selected: accA) == nil)

        // When unfinished accounts do not have confirmed progress yet, do not show selected's 60/60m
        let unconfirmedB = AccountProgressInput(accountID: 2, accountName: "B", running: true, hasConfirmedProgress: false)
        let unconfirmedC = AccountProgressInput(accountID: 3, accountName: "C", running: true, hasConfirmedProgress: false)
        let unconfirmedSummary = MultiAccountProgressEvaluator.summarize([accA, unconfirmedB, unconfirmedC])
        #expect(unconfirmedSummary.unfinishedCount == 2)
        #expect(unconfirmedSummary.menuBarStatusText(guarding: true, selected: accA) == "挂宝中")

        // Claimables take highest menuBarStatusText priority
        let claimableC = AccountProgressInput(
            accountID: 3,
            accountName: "C",
            synced: true,
            running: true,
            currentMinutes: 60,
            targetMinutes: 60,
            hasConfirmedProgress: true,
            claimableCount: 2
        )
        let claimableSummary = MultiAccountProgressEvaluator.summarize([accA, accB, claimableC])
        #expect(claimableSummary.totalClaimableCount == 2)
        #expect(claimableSummary.menuBarStatusText(guarding: true, selected: accA) == "可领 2")

        // When all participating accounts are finished, fall back to selected
        let allDoneSummary = MultiAccountProgressEvaluator.summarize([accA])
        #expect(allDoneSummary.unfinishedCount == 0)
        #expect(allDoneSummary.allParticipatingClaimed)
        #expect(allDoneSummary.menuBarStatusText(guarding: true, selected: accA) == "60/60m")
    }

    @Test func accountsToStartSkipsFreshCompletedAndRespectsDayBoundaryAndFlags() {
        let claimedFresh = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            isSyncFreshForCurrentDay: true,
            allClaimed: true
        )
        let claimedStaleYesterday = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            isSyncFreshForCurrentDay: false,
            allClaimed: true
        )
        let unfinishedB = AccountProgressInput(accountID: 2, accountName: "B", synced: true, currentMinutes: 15, targetMinutes: 60)
        let unfinishedC = AccountProgressInput(accountID: 3, accountName: "C", synced: true, currentMinutes: 30, targetMinutes: 60)

        let normalPlan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedFresh, unfinishedB, unfinishedC],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: false
        )
        #expect(normalPlan == AccountStartPlan(toStart: [2, 3], skippedCompleted: [1]))

        let stalePlan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedStaleYesterday, unfinishedB, unfinishedC],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: false
        )
        #expect(stalePlan == AccountStartPlan(toStart: [1, 2, 3], skippedCompleted: []))

        let forcePlan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedFresh, unfinishedB, unfinishedC],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: true
        )
        #expect(forcePlan == AccountStartPlan(toStart: [1, 2, 3], skippedCompleted: []))

        let disabledPlan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedFresh, unfinishedB, unfinishedC],
            autoStopWhenCompleted: false,
            ignoreAutoStopForSession: false
        )
        #expect(disabledPlan == AccountStartPlan(toStart: [1, 2, 3], skippedCompleted: []))

        // If ALL participating accounts are completed, start all (e.g., user explicitly forces or standby)
        let allClaimedPlan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedFresh],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: false
        )
        #expect(allClaimedPlan == AccountStartPlan(toStart: [1], skippedCompleted: []))
    }

    @Test func evaluateActiveSessionHandlesPartialStopDetachedIgnoreAndExpiry() {
        let claimedA = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            allClaimed: true
        )
        let watchingB = AccountProgressInput(
            accountID: 2,
            accountName: "B",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            currentMinutes: 20,
            targetMinutes: 60,
            hasConfirmedProgress: true
        )

        // A finished while B still watching -> stopCompletedAccounts([1])
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [claimedA, watchingB],
                autoStopWhenCompleted: true,
                ignoreAutoStopForSession: false
            ) == .stopCompletedAccounts([1])
        )

        // Subsequent poll where A has completedAutoStopped = true or running = false -> .none
        let autoStoppedA = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: false,
            allClaimed: true,
            completedAutoStopped: true
        )
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [autoStoppedA, watchingB],
                autoStopWhenCompleted: true,
                ignoreAutoStopForSession: false
            ) == .none
        )

        // A expired while only active B is claimed -> .stopEntireSession
        let expiredA = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            running: false,
            loginExpired: true
        )
        let claimedB = AccountProgressInput(
            accountID: 2,
            accountName: "B",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            allClaimed: true
        )
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [expiredA, claimedB],
                autoStopWhenCompleted: true,
                ignoreAutoStopForSession: false
            ) == .stopEntireSession
        )

        // All accounts expired -> .none
        let expiredB = AccountProgressInput(accountID: 2, accountName: "B", running: false, loginExpired: true)
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [expiredA, expiredB],
                autoStopWhenCompleted: true,
                ignoreAutoStopForSession: false
            ) == .none
        )

        // Disabled autoStop or ignoreAutoStopForSession -> .none
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [claimedA, watchingB],
                autoStopWhenCompleted: false,
                ignoreAutoStopForSession: false
            ) == .none
        )
        #expect(
            MultiAccountProgressEvaluator.evaluateActiveSession(
                [claimedA, watchingB],
                autoStopWhenCompleted: true,
                ignoreAutoStopForSession: true
            ) == .none
        )
    }

    @Test func quickSummaryCoversAllAccountStates() {
        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", loginExpired: true),
            guarding: true
        ) == "登录已过期")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", cookieMissingSummary: "缺少领奖权限，建议重新扫码"),
            guarding: false
        ) == "缺少领奖权限，建议重新扫码")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", completedAutoStopped: true),
            guarding: true
        ) == "已自动停止")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", claimableCount: 3),
            guarding: true
        ) == "3 项可领")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", claiming: true),
            guarding: true
        ) == "正在领奖…")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", synced: true, isSyncFreshForCurrentDay: true, allClaimed: true),
            guarding: false
        ) == "已领完")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", currentMinutes: 15, targetMinutes: 60, hasConfirmedProgress: true),
            guarding: true
        ) == "15/60m")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", syncing: true),
            guarding: false
        ) == "正在同步奖励进度…")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", issue: "网络异常"),
            guarding: false
        ) == "网络异常")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", synced: true),
            guarding: false
        ) == "已同步")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", running: true),
            guarding: true
        ) == "挂宝中")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", participating: true),
            guarding: false
        ) == "待同步")

        #expect(MultiAccountProgressSummary.quickSummary(
            for: AccountProgressInput(accountID: 1, accountName: "A", participating: false),
            guarding: false
        ) == "未加入")
    }

    @Test func multiAccountWatcherIsolatesExpiredAccountAndStopsWhenLastActiveDetaches() async throws {
        let expiredBackend = LogicMockBackend()
        await expiredBackend.setLoggedIn(false)
        let activeBackend = LogicMockBackend()

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "Expired", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 4),
                WatchOptions(accountID: 2, accountName: "Active", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 3),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(),
            clientFactory: { cookie, isRoute in
                let backend = cookie.contains("DedeUserID=1") ? expiredBackend : activeBackend
                return LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main")
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        let snap = try await waitForSnapshot(coordinator, includeWorkers: true) { snap in
            let expiredDone = snap.accounts.first(where: { $0.accountID == 1 })?.loginExpired == true
            return expiredDone && snap.totalAccepted == 3
        }
        let expiredAccountSnap = try #require(snap.accounts.first { $0.accountID == 1 })
        #expect(expiredAccountSnap.loginExpired == true)
        #expect(expiredAccountSnap.workers.count == 4)
        #expect(expiredAccountSnap.workers.allSatisfy { $0.state == .temporaryFailure })

        #expect(snap.activeAccountCount == 1)
        #expect(snap.expiredAccountCount == 1)
        #expect(snap.totalConfiguredRoutes == 3)
        #expect(snap.totalAccepted == 3)
        #expect(snap.networkBadgeText != "登录已过期")

        // Detaching Account 2 leaves only expired Account 1 -> returns false and stops coordinator
        let remainsActive = await coordinator.stopAccount(2)
        #expect(remainsActive == false)
        let afterSnap = await coordinator.snapshot(includeWorkers: false)
        #expect(afterSnap.running == false)
        #expect(afterSnap.networkBadgeText == "登录已过期")
        _ = await coordinator.stop()
    }

    // MARK: - R3: Regressions & Bug Fixes

    @Test func snapshotWithoutWorkersPreservesWaitingAndFailedCounts() async throws {
        // 1. waitingLive state
        let waitingBackend = LogicMockBackend()
        await waitingBackend.setRoomIsLive(false)
        let waitingCoord = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", watchThreads: 2),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(),
            clientFactory: { _, isRoute in LogicMockClient(backend: waitingBackend, routeTag: isRoute ? "route" : "main") },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )
        await waitingCoord.start()
        await waitingCoord.awaitStartForTest()
        let waitingSnap = try await waitForSnapshot(waitingCoord, includeWorkers: false) {
            $0.accounts.count == 2 && $0.accounts.allSatisfy { $0.waitingCount == 2 }
        }
        _ = await waitingCoord.stop()
        #expect(waitingSnap.allWorkers.isEmpty)
        #expect(waitingSnap.accounts.allSatisfy { $0.waitingCount == 2 })
        #expect(waitingSnap.networkBadgeText == "等待开播")
        #expect(waitingSnap.summaryText.contains("4 路等待开播"))

        // 2. temporaryFailure state
        let failingBackend = LogicMockBackend()
        await failingBackend.setFailRoomEntry(true)
        let failingCoord = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", watchThreads: 2),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(),
            clientFactory: { _, isRoute in LogicMockClient(backend: failingBackend, routeTag: isRoute ? "route" : "main") },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )
        await failingCoord.start()
        await failingCoord.awaitStartForTest()
        let failingSnap = try await waitForSnapshot(failingCoord, includeWorkers: false) {
            $0.accounts.count == 2 && $0.accounts.allSatisfy { $0.failedCount == 2 }
        }
        _ = await failingCoord.stop()
        #expect(failingSnap.allWorkers.isEmpty)
        #expect(failingSnap.accounts.allSatisfy { $0.failedCount == 2 })
        #expect(failingSnap.networkBadgeText == "连接异常")
        #expect(failingSnap.summaryText.contains("4 路异常"))
    }

    @Test func multiAccountWatcherStopsAccountsConcurrently() async throws {
        // 5 accounts each with a 0.35s non-cancellable getRoomInfo delay:
        // sequential stop would take >= 1.75s; concurrent stop takes ~0.35s.
        let backends = (1...5).map { _ in LogicMockBackend() }
        for b in backends {
            await b.setGetRoomInfoDelay(0.35)
        }

        let coordinator = MultiAccountWatcher(
            optionsList: (1...5).map { id in
                WatchOptions(
                    accountID: Int64(id),
                    accountName: "Acc\(id)",
                    cookie: "DedeUserID=\(id); SESSDATA=s\(id); bili_jct=c\(id)",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 1
                )
            },
            staggerSeconds: 0.001,
            timing: logicFastTiming(),
            clientFactory: { cookie, isRoute in
                let idx = (1...5).first { cookie.contains("DedeUserID=\($0)") } ?? 1
                return LogicMockClient(backend: backends[idx - 1], routeTag: isRoute ? "route" : "main")
            },
            sleep: { seconds in
                guard seconds > 0 else { return }
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        _ = try await waitForSnapshot(coordinator, includeWorkers: false) {
            $0.accounts.count == 5 && $0.accounts.allSatisfy(\.running)
        }

        let start = Date()
        let stopped = await coordinator.stop()
        let elapsed = Date().timeIntervalSince(start)

        #expect(stopped == true)
        #expect(elapsed < 1.1)
    }

    @Test func liveWatcherPreservesValidRoomWhenSubsequentGetRoomInfoReturnsZero() async throws {
        let backend = LogicMockBackend()
        let validRoom = RoomInfo(
            roomID: 23_612_045,
            title: "Valid Stream",
            liveStatus: 1,
            online: 1000,
            anchor: "Host",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: "直播中"
        )
        let failedRoom = RoomInfo(roomID: 0, message: "房间状态检查失败")
        await backend.setRoomInfosQueue([validRoom, validRoom, failedRoom], repeatLast: true)

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a",
                roomID: "23612045",
                checkInterval: 10,
                autoClaim: false,
                watchThreads: 1
            ),
            timing: logicFastTiming(),
            clientFactory: { _, isRoute in LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main") },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await watcher.start()
        for _ in 0..<200 {
            let count = await backend.calls.filter { $0 == "main:getRoomInfo" }.count
            if count >= 3 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let snap = await watcher.snapshot(includeWorkers: false)
        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)

        let mainRoomCalls = await backend.calls.filter { $0 == "main:getRoomInfo" }.count
        #expect(mainRoomCalls >= 3)
        #expect(snap.room?.roomID == 23_612_045)
        #expect(snap.room?.title == "Valid Stream")
    }

    @Test func cachedDateParsersAreAccurateUnderConcurrentAccess() async throws {
        let expectedHTTP = try #require(ISO8601DateFormatter().date(from: "2026-12-04T12:34:56Z"))
        let expectedBeijing = try #require(ISO8601DateFormatter().date(from: "2026-12-04T20:34:56+08:00"))
        #expect(expectedHTTP == expectedBeijing)

        let now = expectedBeijing.addingTimeInterval(600)
        let roomJSON = JSONValue.object(["live_time": .string("2026-12-04 20:34:56")])

        try await withThrowingTaskGroup(of: (Date?, Date?, Date?).self) { group in
            for _ in 0..<40 {
                group.addTask {
                    let h = BilibiliDateParsers.httpDate.date(from: "Fri, 04 Dec 2026 12:34:56 GMT")
                    let b = BilibiliDateParsers.beijingDateTime.date(from: "2026-12-04 20:34:56")
                    let s = LiveBilibiliClient.liveStartDate(in: roomJSON, now: now)
                    return (h, b, s)
                }
            }
            for try await (h, b, s) in group {
                #expect(h == expectedHTTP)
                #expect(b == expectedBeijing)
                #expect(s == expectedBeijing)
            }
        }
    }

    // MARK: - Additional Boundary & Concurrency Regression Checks

    @Test func routeCountFormatterHandlesZeroMaxAccountAndAllExpiredBoundaries() {
        let zeroZero = RouteCountFormatter.formatIdle(perAccountThreads: 0, accountCount: 0)
        #expect(zeroZero.title == "并发路数")
        #expect(zeroZero.valueText == "1 路")
        #expect(zeroZero.totalRoutes == 1)
        #expect(zeroZero.highConcurrencyWarning == nil)

        let fiveTwenty = RouteCountFormatter.formatIdle(perAccountThreads: 20, accountCount: 5)
        #expect(fiveTwenty.totalRoutes == 100)
        #expect(fiveTwenty.highConcurrencyWarning == nil)

        let fiveTwentyOne = RouteCountFormatter.formatIdle(perAccountThreads: 21, accountCount: 5)
        #expect(fiveTwentyOne.totalRoutes == 105)
        #expect(fiveTwentyOne.highConcurrencyWarning != nil)

        let maxFive = RouteCountFormatter.formatIdle(perAccountThreads: 1000, accountCount: 5)
        #expect(maxFive.valueText == "1000 路/号")
        #expect(maxFive.totalRoutes == 5000)
        #expect(maxFive.highConcurrencyWarning?.contains("5000") == true)

        let zeroOf300 = RouteCountFormatter.formatActive(accepted: 0, total: 300, accountCount: 3, perAccountConfigured: 100)
        #expect(zeroOf300.tileValue == "100 路/号")
        #expect(zeroOf300.tileDetail == "总在线 0/300（3号）")

        let partialOf300 = RouteCountFormatter.formatActive(accepted: 100, total: 300, accountCount: 3, perAccountConfigured: 100)
        #expect(partialOf300.tileDetail == "总在线 100/300（3号）")

        let allExpired = RouteCountFormatter.formatActive(accepted: 0, total: 0, accountCount: 0, perAccountConfigured: nil)
        #expect(allExpired.tileValue == "0/0")
        #expect(allExpired.tileDetail == nil)
    }

    @Test func multiAccountWatcherHandlesZeroAccountsAndCloseOrWideCreditRates() async throws {
        let empty = MultiAccountWatcher(optionsList: [])
        let emptySnap = await empty.snapshot(includeWorkers: false)
        #expect(emptySnap.running == false)
        #expect(emptySnap.activeAccountCount == 0)
        #expect(emptySnap.totalConfiguredRoutes == 0)
        #expect(emptySnap.networkBadgeText == "准备中")

        let clock = LogicVirtualClock()
        let backendA = LogicMockBackend()
        let backendB = LogicMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-a", parentTaskID: "pa", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-b", parentTaskID: "pb", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        let coord = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 2),
            ],
            staggerSeconds: 0.001,
            timing: logicFastTiming(clock: clock),
            clientFactory: { cookie, isRoute in
                let backend = cookie.contains("DedeUserID=1") ? backendA : backendB
                return LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main")
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coord.start()
        await coord.awaitStartForTest()
        _ = try await waitForSnapshot(coord, includeWorkers: false) {
            $0.totalAccepted == 4 && $0.accounts.allSatisfy { $0.lastTaskSync != nil }
        }

        // 1.0x vs 1.02x (diff < 0.05 -> collapses to single average "约 1.0x")
        clock.advance(by: 120) // 2 minutes (within 180s serverRateWindow so initial sample is never evicted)
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-a", parentTaskID: "pa", taskName: "观看直播", current: 12.0, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-b", parentTaskID: "pb", taskName: "观看直播", current: 12.04, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        let closeSnap = try await waitForSnapshot(coord, includeWorkers: false) {
            let accA = $0.accounts.first { $0.accountID == 1 }
            let accB = $0.accounts.first { $0.accountID == 2 }
            return (accA?.focusedGroup?.nodes.first?.current ?? 0) >= 12.0
                && (accB?.focusedGroup?.nodes.first?.current ?? 0) >= 12.04
                && $0.accounts.allSatisfy { ($0.serverCreditRate ?? 0) > 0 }
        }
        #expect(closeSnap.networkBadgeText == "约 1.0x")
        _ = await coord.stop()
    }

    @Test func multiAccountMixedClaimedExpiredAndWatchingHandledConsistently() {
        let claimedA = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            allWatchCompleted: true,
            allClaimed: true
        )
        let expiredB = AccountProgressInput(
            accountID: 2,
            accountName: "B",
            synced: false,
            running: false,
            loginExpired: true,
            needsLogin: true
        )
        let watchingC = AccountProgressInput(
            accountID: 3,
            accountName: "C",
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            currentMinutes: 20,
            targetMinutes: 60,
            hasConfirmedProgress: true
        )

        let plan = MultiAccountProgressEvaluator.accountsToStart(
            [claimedA, expiredB, watchingC],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: false
        )
        #expect(plan == AccountStartPlan(toStart: [2, 3], skippedCompleted: [1]))

        let summary = MultiAccountProgressEvaluator.summarize([claimedA, expiredB, watchingC])
        #expect(summary.finishedClaimedCount == 1)
        #expect(summary.expiredCount == 1)
        #expect(summary.unfinishedCount == 1)
        #expect(summary.bottleneckAccount?.accountID == 3)
        #expect(summary.menuBarStatusText(guarding: true, selected: claimedA) == "20/60m")

        let action = MultiAccountProgressEvaluator.evaluateActiveSession(
            [claimedA, expiredB, watchingC],
            autoStopWhenCompleted: true,
            ignoreAutoStopForSession: false
        )
        #expect(action == .stopCompletedAccounts([1]))
    }

    @Test func multiAccountWatcherConcurrentStartSnapshotStopAccountAndStopIsSafe() async throws {
        for iter in 0..<5 {
            let backendA = LogicMockBackend()
            let backendB = LogicMockBackend()
            if iter % 2 == 0 {
                await backendA.setLoggedIn(false)
            }
            let coord = MultiAccountWatcher(
                optionsList: [
                    WatchOptions(accountID: 1, accountName: "A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 2),
                    WatchOptions(accountID: 2, accountName: "B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 2),
                ],
                staggerSeconds: 0.001,
                timing: logicFastTiming(),
                clientFactory: { cookie, isRoute in
                    let backend = cookie.contains("DedeUserID=1") ? backendA : backendB
                    return LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main")
                },
                sleep: { _ in try await Task.sleep(nanoseconds: 2_000_000) }
            )

            await coord.start()
            async let snap1 = coord.snapshot(includeWorkers: true)
            async let snap2 = coord.snapshot(includeWorkers: false)
            async let detached = coord.stopAccount(2)
            _ = await (snap1, snap2, detached)

            let stopped = await coord.stop()
            let finalSnap = await coord.snapshot(includeWorkers: false)
            #expect(stopped == true)
            #expect(finalSnap.running == false)
        }
    }

    @Test func liveWatcherDefersWorkersOnInitialRoomZeroAndRecoversWhenRoomBecomesValid() async throws {
        let backend = LogicMockBackend()
        let invalidRoom = RoomInfo(roomID: 0, message: "房间状态检查失败")
        let validRoom = RoomInfo(
            roomID: 23_612_045,
            title: "Recovered Room",
            liveStatus: 1,
            online: 1000,
            anchor: "Host",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: "直播中"
        )
        await backend.setRoomInfosQueue([invalidRoom, invalidRoom, validRoom], repeatLast: true)

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a",
                roomID: "23612045",
                checkInterval: 10,
                autoClaim: false,
                watchThreads: 2
            ),
            timing: logicFastTiming(),
            clientFactory: { _, isRoute in LogicMockClient(backend: backend, routeTag: isRoute ? "route" : "main") },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await watcher.start()
        var snap = await watcher.snapshot(includeWorkers: false)
        for _ in 0..<200 {
            snap = await watcher.snapshot(includeWorkers: false)
            if snap.room?.roomID == 23_612_045 && snap.acceptedCount == 2 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)

        #expect(snap.room?.roomID == 23_612_045)
        #expect(snap.acceptedCount == 2)
    }

    @Test func cachedDateParsersHandleInvalidAndUTCInputsSafely() async throws {
        let invalidInputs = ["", "not-a-date", "2026-02-30 25:61:99", "0000-00-00 00:00:00", "Thu, 99 Xyz 2026 99:99:99 GMT"]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    for raw in invalidInputs {
                        #expect(BilibiliDateParsers.httpDate.date(from: raw) == nil)
                        #expect(BilibiliDateParsers.beijingDateTime.date(from: raw) == nil)
                    }
                    let utc = BilibiliDateParsers.httpDate.date(from: "Sat, 05 Dec 2026 01:00:00 UTC")
                    let gmt = BilibiliDateParsers.httpDate.date(from: "Sat, 05 Dec 2026 01:00:00 GMT")
                    let bjt = BilibiliDateParsers.beijingDateTime.date(from: "2026-03-08 02:30:00")
                    #expect(utc != nil)
                    #expect(utc == gmt)
                    #expect(bjt != nil)
                }
            }
            try await group.waitForAll()
        }
    }
}

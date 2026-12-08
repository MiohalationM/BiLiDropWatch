@testable import DropsCore
import Foundation
import Testing

// MARK: - Test Fixtures

private actor LifecycleMockBackend {
    var loggedIn = true
    var roomIsLive = true
    var roomID = 23_612_045
    var activityNodes: [ActivityTaskNode] = []
    var calls: [String] = []
    var routeClientsCreated = 0
    var routeClientsClosed = 0
    var nonCancellableRoomInfoDelay: TimeInterval = 0

    func setLoggedIn(_ value: Bool) { loggedIn = value }
    func setRoomIsLive(_ value: Bool) { roomIsLive = value }
    func setActivityNodes(_ nodes: [ActivityTaskNode]) { activityNodes = nodes }
    func setNonCancellableRoomInfoDelay(_ seconds: TimeInterval) { nonCancellableRoomInfoDelay = seconds }
    func record(_ call: String) { calls.append(call) }
    func incrementRouteCreated() { routeClientsCreated += 1 }
    func incrementRouteClosed() { routeClientsClosed += 1 }

    func callCount(_ exact: String) -> Int {
        calls.filter { $0 == exact }.count
    }

    func markClaimed(_ taskID: String) {
        for idx in activityNodes.indices where activityNodes[idx].id == taskID {
            activityNodes[idx].taskStatus = 3
        }
    }
}

private final class LifecycleMockClient: BilibiliWatchClient, @unchecked Sendable {
    let backend: LifecycleMockBackend
    let routeTag: String
    let isRoute: Bool

    init(backend: LifecycleMockBackend, routeTag: String, isRoute: Bool) {
        self.backend = backend
        self.routeTag = routeTag
        self.isRoute = isRoute
    }

    func checkLogin() async throws -> LoginInfo {
        await backend.record("\(routeTag):checkLogin")
        let ok = await backend.loggedIn
        return LoginInfo(loggedIn: ok, uname: ok ? "Tester" : "", mid: ok ? 10001 : 0, message: ok ? "" : "登录已过期")
    }

    func getRoomInfo(roomID: String) async throws -> RoomInfo {
        let delay = await backend.nonCancellableRoomInfoDelay
        if delay > 0 {
            await withCheckedContinuation { cont in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    cont.resume()
                }
            }
        }
        await backend.record("\(routeTag):getRoomInfo")
        let live = await backend.roomIsLive
        let id = Int(roomID) ?? 23_612_045
        return RoomInfo(
            roomID: id,
            title: "Test Room \(id)",
            liveStatus: live ? 1 : 0,
            online: live ? 1234 : 0,
            anchor: "Host",
            anchorUID: 365_902_357,
            parentAreaID: 13,
            areaID: 561,
            message: live ? "直播中" : "未开播"
        )
    }

    func roomEntryAction(room: RoomInfo) async throws {
        await backend.record("\(routeTag):roomEntryAction")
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

    func claimActivityMissionReward(taskID: String) async throws {
        await backend.record("\(routeTag):claimActivity:\(taskID)")
        await backend.markClaimed(taskID)
    }

    func claimUserTaskRewards(upID: Int64, taskID: String?) async throws {
        await backend.record("\(routeTag):claimUser:\(taskID ?? "general")")
    }

    func close() async {
        if isRoute {
            await backend.incrementRouteClosed()
        }
    }
}

private func lifecycleFastTiming(waitingLiveRetry: TimeInterval = 30.0) -> WatchTimingConfig {
    WatchTimingConfig(
        watchStartInterval: 0.001,
        reconnectBackoff: 0.002,
        waitingLiveRetry: waitingLiveRetry,
        claimSubmitDelay: 0.001,
        claimRateLimitDelay: 0.001,
        discoverySuccessTTL: 300,
        discoveryRetryTTL: 0.001,
        serverRateWindow: 180,
        taskMonitorFailureThreshold: 2
    )
}

private func waitUntil(
    iterations: Int = 200,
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

@Suite("Lifecycle, AutoClaim, Hot Accounts, Network, ETA & Action Resolver")
struct LifecycleAndEnhancementTests {

    // MARK: 1. Two-phase Waiting-for-Live Lifecycle & Shared Room Polling

    @Test func waitingForLiveSpawnsZeroWorkerTasksAndLaunchesImmediatelyOnLive() async throws {
        let backend = LifecycleMockBackend()
        await backend.setRoomIsLive(false)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-30", parentTaskID: "p1", taskName: "观看直播", current: 12, target: 30, taskStatus: 1, groupLabel: "DAY1")
        ])

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 6
            ),
            // Keep realistic 30s waitingLiveRetry to prove launch has zero 30s lag!
            timing: lifecycleFastTiming(waitingLiveRetry: 30.0),
            clientFactory: { _, isRoute in
                if isRoute { Task { await backend.incrementRouteCreated() } }
                return LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let reachedWaiting = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: true)
            return snap.isWaitingForLive && snap.waitingCount == 6 && snap.lastTaskSync != nil
        }
        #expect(reachedWaiting)

        let waitingSnap = await watcher.snapshot(includeWorkers: true)
        #expect(waitingSnap.isWaitingForLive == true)
        #expect(waitingSnap.lastRoomCheckAt != nil)
        #expect(waitingSnap.waitingCount == 6)
        #expect(waitingSnap.workers.count == 6)
        #expect(waitingSnap.workers.allSatisfy { $0.state == .waitingLive })
        // Zero worker Tasks and zero route clients while offline!
        #expect(await watcher.activeWatchTaskCount == 0)
        #expect(await backend.routeClientsCreated == 0)
        // Task monitor still synced existing rewards before stream started
        #expect(waitingSnap.focusedGroup?.nodes.first?.current == 12)

        let waitingEvents = await watcher.drainEvents()
        #expect(waitingEvents.contains { $0.message == "开始等待开播（直播间未开播，开播后自动启动 6 路并发）" })
        #expect(!waitingEvents.contains { $0.message.contains("已开启后台挂宝") })

        // Transition false -> true: workers launch immediately without 30s lag!
        let goLiveStart = Date()
        await backend.setRoomIsLive(true)
        let becameLive = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            return !snap.isWaitingForLive && snap.acceptedCount == 6
        }
        let launchElapsed = Date().timeIntervalSince(goLiveStart)
        #expect(becameLive)
        #expect(launchElapsed < 1.0)
        #expect(await watcher.activeWatchTaskCount == 6)

        let liveEvents = await watcher.drainEvents()
        #expect(liveEvents.contains {
            $0.message == "直播间已开播，已自动启动挂宝（6 路并发）" && $0.notify == true
        })

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func midSessionOfflineTearsDownWorkersPreservesProgressAndRelaunchesOnOnline() async throws {
        let backend = LifecycleMockBackend()
        await backend.setRoomIsLive(true)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-60", parentTaskID: "p1", taskName: "观看直播", current: 25, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 3
            ),
            timing: lifecycleFastTiming(waitingLiveRetry: 30.0),
            clientFactory: { _, isRoute in
                if isRoute { Task { await backend.incrementRouteCreated() } }
                return LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let startedLive = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            return snap.acceptedCount == 3 && snap.lastTaskSync != nil
        }
        #expect(startedLive)
        #expect(await watcher.activeWatchTaskCount == 3)
        _ = await watcher.drainEvents()

        // Mid-session streamer goes offline (true -> false)
        await backend.setRoomIsLive(false)
        let wentOffline = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            let closed = await backend.routeClientsClosed
            return snap.isWaitingForLive && snap.waitingCount == 3 && closed >= 3
        }
        #expect(wentOffline)
        #expect(await watcher.activeWatchTaskCount == 0)

        let offlineSnap = await watcher.snapshot(includeWorkers: false)
        #expect(offlineSnap.isWaitingForLive == true)
        #expect(offlineSnap.acceptedCount == 0)
        // Already-accumulated task progress is preserved!
        #expect(offlineSnap.focusedGroup?.nodes.first?.current == 25)

        let offlineEvents = await watcher.drainEvents()
        #expect(offlineEvents.contains { $0.message == "直播间已下播，已暂停挂机线程并等待重新开播" })

        // Streamer comes back online (false -> true)
        await backend.setRoomIsLive(true)
        let relaunched = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            return !snap.isWaitingForLive && snap.acceptedCount == 3
        }
        #expect(relaunched)
        #expect(await watcher.activeWatchTaskCount == 3)

        let resumeEvents = await watcher.drainEvents()
        #expect(resumeEvents.contains {
            $0.message == "直播间已开播，已自动启动挂宝（3 路并发）" && $0.notify == true
        })

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func multiAccountWatcherDeduplicatesSharedRoomPollingAndCleansUpOnStop() async throws {
        let backends = (1...4).map { _ in LifecycleMockBackend() }
        for b in backends {
            await b.setRoomIsLive(false)
        }

        let coordinator = MultiAccountWatcher(
            optionsList: (1...4).map { id in
                WatchOptions(
                    accountID: Int64(id),
                    accountName: "号\(id)",
                    cookie: "DedeUserID=\(id); SESSDATA=s\(id); bili_jct=c\(id)",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                )
            },
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(waitingLiveRetry: 30.0),
            clientFactory: { cookie, isRoute in
                let idx = (1...4).first { cookie.contains("DedeUserID=\($0)") } ?? 1
                return LifecycleMockClient(backend: backends[idx - 1], routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 12_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()

        // Wait for several shared room poll cycles while all 4 accounts wait for live
        let waitedCycles = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            let polls = await backends[0].callCount("main:getRoomInfo")
            return snap.isWaitingForLive
                && snap.lastRoomCheckAt != nil
                && snap.accounts.allSatisfy(\.isWaitingForLive)
                && polls >= 3
        }
        #expect(waitedCycles)
        #expect(await coordinator.activeRoomPollerCount == 1)

        // Only ONE account's client should have performed shared room polling; accounts 2..4 made ZERO main:getRoomInfo calls!
        var pollingAccounts = 0
        for b in backends {
            if await b.callCount("main:getRoomInfo") > 0 {
                pollingAccounts += 1
            }
        }
        #expect(pollingAccounts == 1)

        // Flip live -> all 4 accounts transition together immediately
        for b in backends {
            await b.setRoomIsLive(true)
        }
        let allLive = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return !snap.isWaitingForLive && snap.totalAccepted == 8
        }
        #expect(allLive)

        let stopped = await coordinator.stop()
        #expect(stopped == true)
        #expect(await coordinator.activeRoomPollerCount == 0)
    }

    // MARK: 2. Configurable Auto-Claim Policy

    @Test func autoClaimPolicyImmediateClaimsReadyTierWhileLaterTiersStillPending() async throws {
        let backend = LifecycleMockBackend()
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-30", parentTaskID: "p1", taskName: "观看直播", current: 30, target: 30, taskStatus: 2, groupLabel: "DAY1"),
            ActivityTaskNode(id: "cp-120", parentTaskID: "p1", taskName: "观看直播", current: 30, target: 120, taskStatus: 1, groupLabel: "DAY1"),
        ])

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: true,
                watchThreads: 1,
                autoClaimPolicy: .immediate
            ),
            timing: lifecycleFastTiming(),
            clientFactory: { _, isRoute in LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await watcher.start()
        let claimed = try await waitUntil {
            await backend.calls.contains("main:claimActivity:cp-30")
        }
        #expect(claimed)
        await watcher.awaitClaimForTest()

        let events = await watcher.drainEvents()
        #expect(events.contains { $0.message.contains("正在立即领取") })
        #expect(await !backend.calls.contains("main:claimActivity:cp-120"))

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    @Test func switchingAutoClaimPolicyLiveFromWhenAllCompletedToImmediateTriggersClaim() async throws {
        let backend = LifecycleMockBackend()
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-30", parentTaskID: "p1", taskName: "观看直播", current: 30, target: 30, taskStatus: 2, groupLabel: "DAY1"),
            ActivityTaskNode(id: "cp-120", parentTaskID: "p1", taskName: "观看直播", current: 30, target: 120, taskStatus: 1, groupLabel: "DAY1"),
        ])

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "A",
                    cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                    roomID: "23612045",
                    autoClaim: true,
                    watchThreads: 1,
                    autoClaimPolicy: .whenAllCompleted
                )
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { _, isRoute in LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()

        let synced = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.accounts.first?.lastTaskSync != nil
        }
        #expect(synced)
        // Under .whenAllCompleted, cp-30 is NOT claimed yet because cp-120 is pending
        try await Task.sleep(nanoseconds: 25_000_000)
        #expect(await !backend.calls.contains("main:claimActivity:cp-30"))

        // Switch policy live to .immediate -> claims cp-30 right away!
        await coordinator.setAutoClaimPolicy(.immediate)
        let claimedAfterSwitch = try await waitUntil {
            await backend.calls.contains("main:claimActivity:cp-30")
        }
        #expect(claimedAfterSwitch)

        _ = await coordinator.stop()
    }

    // MARK: 3. Hot Account Add & Replace

    @Test func hotAddAccountDeduplicatesIdentitySharesRoomStateAndStartsImmediately() async throws {
        let backend1 = LifecycleMockBackend()
        let backend2 = LifecycleMockBackend()

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "主号",
                    cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                )
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { cookie, isRoute in
                let b = cookie.contains("DedeUserID=2") ? backend2 : backend1
                return LifecycleMockClient(backend: b, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        let initialReady = try await waitUntil {
            await coordinator.snapshot(includeWorkers: false).totalAccepted == 2
        }
        #expect(initialReady)

        // Duplicate Bilibili identity (same DedeUserID=1 under different accountID) must be rejected
        let addedDup = await coordinator.addAccount(WatchOptions(
            accountID: 99,
            accountName: "重复号",
            cookie: "DedeUserID=1; SESSDATA=other; bili_jct=other",
            roomID: "23612045",
            autoClaim: false,
            watchThreads: 2
        ))
        #expect(addedDup == false)
        #expect(await coordinator.childCount == 1)

        // Hot-add distinct Account 2 (3 routes) while guarding is active
        let addedTwo = await coordinator.addAccount(WatchOptions(
            accountID: 2,
            accountName: "小号",
            cookie: "DedeUserID=2; SESSDATA=s2; bili_jct=c2",
            roomID: "23612045",
            autoClaim: false,
            watchThreads: 3
        ))
        #expect(addedTwo == true)
        #expect(await coordinator.childCount == 2)

        let bothOnline = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.totalConfiguredRoutes == 5 && snap.totalAccepted == 5
        }
        #expect(bothOnline)

        let events = await coordinator.drainEvents()
        #expect(events.contains { $0.event.message.contains("已与 主号 合并") })
        #expect(events.contains { $0.accountID == 2 && $0.event.message.contains("已实时加入当前挂宝") })

        _ = await coordinator.stop()
    }

    @Test func replaceAccountRecoversExpiredAccountMidSessionWithoutDisruptingOthers() async throws {
        let expiredBackend = LifecycleMockBackend()
        await expiredBackend.setLoggedIn(false)
        let recoveredBackend = LifecycleMockBackend()
        let healthyBackend = LifecycleMockBackend()

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "过期号",
                    cookie: "DedeUserID=1; SESSDATA=old; bili_jct=c1",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                ),
                WatchOptions(
                    accountID: 2,
                    accountName: "正常号",
                    cookie: "DedeUserID=2; SESSDATA=ok; bili_jct=c2",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                ),
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { cookie, isRoute in
                if cookie.contains("SESSDATA=old") {
                    return LifecycleMockClient(backend: expiredBackend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
                }
                if cookie.contains("SESSDATA=fresh") {
                    return LifecycleMockClient(backend: recoveredBackend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
                }
                return LifecycleMockClient(backend: healthyBackend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()

        let sawExpired = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.expiredAccountCount == 1 && snap.activeAccountCount == 1 && snap.totalAccepted == 2
        }
        #expect(sawExpired)

        // Account 1 re-logs in mid-session -> replaceAccount swaps it cleanly while Account 2 stays live
        let replaced = await coordinator.replaceAccount(WatchOptions(
            accountID: 1,
            accountName: "过期号",
            cookie: "DedeUserID=1; SESSDATA=fresh; bili_jct=c1",
            roomID: "23612045",
            autoClaim: false,
            watchThreads: 2
        ))
        #expect(replaced == true)

        let bothRecovered = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.expiredAccountCount == 0 && snap.activeAccountCount == 2 && snap.totalAccepted == 4
        }
        #expect(bothRecovered)
        #expect(await coordinator.childCount == 2)

        _ = await coordinator.stop()
    }

    @Test func replaceAccountWorksWhenReplacingTheOnlyActiveAccount() async throws {
        let oldBackend = LifecycleMockBackend()
        let freshBackend = LifecycleMockBackend()

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "单号",
                    cookie: "DedeUserID=1; SESSDATA=old; bili_jct=c1",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                )
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { cookie, isRoute in
                let b = cookie.contains("SESSDATA=fresh") ? freshBackend : oldBackend
                return LifecycleMockClient(backend: b, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        let initialReady = try await waitUntil {
            await coordinator.snapshot(includeWorkers: false).totalAccepted == 2
        }
        #expect(initialReady)

        let replaced = await coordinator.replaceAccount(WatchOptions(
            accountID: 1,
            accountName: "单号",
            cookie: "DedeUserID=1; SESSDATA=fresh; bili_jct=c1",
            roomID: "23612045",
            autoClaim: false,
            watchThreads: 3
        ))
        #expect(replaced == true)

        let updatedReady = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.running && snap.totalConfiguredRoutes == 3 && snap.totalAccepted == 3
        }
        #expect(updatedReady)
        #expect(await coordinator.childCount == 1)

        _ = await coordinator.stop()
    }

    @Test func concurrentSnapshotDuringSlowReplaceAccountNeverTearsDownSessionOrDuplicatesAccountID() async throws {
        // Case A: Sole active account (plus one expired sibling) with a slow non-cancellable shutdown
        let expiredBackend = LifecycleMockBackend()
        await expiredBackend.setLoggedIn(false)
        let slowOldBackend = LifecycleMockBackend()
        await slowOldBackend.setNonCancellableRoomInfoDelay(0.15)
        let freshBackendA = LifecycleMockBackend()
        let freshBackendB = LifecycleMockBackend()

        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "过期号",
                    cookie: "DedeUserID=1; SESSDATA=expired; bili_jct=c1",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 1
                ),
                WatchOptions(
                    accountID: 2,
                    accountName: "活跃号",
                    cookie: "DedeUserID=2; SESSDATA=slow; bili_jct=c2",
                    roomID: "23612045",
                    autoClaim: false,
                    watchThreads: 2
                ),
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { cookie, isRoute in
                if cookie.contains("SESSDATA=expired") {
                    return LifecycleMockClient(backend: expiredBackend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
                }
                if cookie.contains("SESSDATA=freshA") {
                    return LifecycleMockClient(backend: freshBackendA, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
                }
                if cookie.contains("SESSDATA=freshB") {
                    return LifecycleMockClient(backend: freshBackendB, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
                }
                return LifecycleMockClient(backend: slowOldBackend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()
        let readyBeforeReplace = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.expiredAccountCount == 1 && snap.activeAccountCount == 1 && snap.accounts.first(where: { $0.accountID == 2 })?.running == true
        }
        #expect(readyBeforeReplace)

        // Launch replaceAccount for account 2 while hammering concurrent snapshot() calls AND racing a second replaceAccount
        let replace1 = Task {
            await coordinator.replaceAccount(WatchOptions(
                accountID: 2,
                accountName: "活跃号",
                cookie: "DedeUserID=2; SESSDATA=freshA; bili_jct=c2",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 2
            ))
        }

        // Poll snapshot() repeatedly while replace1 is suspended in waitForStop()
        var observedRunningFalse = false
        for _ in 0..<15 {
            let snap = await coordinator.snapshot(includeWorkers: false)
            if !snap.running {
                observedRunningFalse = true
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        // Race a second replaceAccount for the same accountID with a different cookie
        let replace2 = Task {
            await coordinator.replaceAccount(WatchOptions(
                accountID: 2,
                accountName: "活跃号",
                cookie: "DedeUserID=2; SESSDATA=freshB; bili_jct=c2",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 3
            ))
        }

        _ = await replace1.value
        _ = await replace2.value

        #expect(observedRunningFalse == false)
        // Must have NO duplicate accountID == 2 entries!
        let postReplaceSnap = await coordinator.snapshot(includeWorkers: false)
        #expect(postReplaceSnap.running == true)
        #expect(postReplaceSnap.accounts.filter { $0.accountID == 2 }.count == 1)

        let settled = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.running && snap.totalAccepted == 3 && snap.activeAccountCount == 1
        }
        #expect(settled)

        _ = await coordinator.stop()
    }

    // MARK: 4. Network Offline & System Wake Handling

    @Test func networkOfflinePausesRetriesShowsOfflineBadgeAndRestoresImmediately() async throws {
        let backendA = LifecycleMockBackend()
        let backendB = LifecycleMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "cp-2", parentTaskID: "p2", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        // Use real Task.sleep with long 60s checkInterval so recovery MUST be driven by wake, not polling!
        let coordinator = MultiAccountWatcher(
            optionsList: [
                WatchOptions(
                    accountID: 1,
                    accountName: "A",
                    cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a",
                    roomID: "23612045",
                    checkInterval: 60,
                    autoClaim: false,
                    watchThreads: 2
                ),
                WatchOptions(
                    accountID: 2,
                    accountName: "B",
                    cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b",
                    roomID: "23612045",
                    checkInterval: 60,
                    autoClaim: false,
                    watchThreads: 2
                ),
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(),
            clientFactory: { cookie, isRoute in
                let b = cookie.contains("DedeUserID=1") ? backendA : backendB
                return LifecycleMockClient(backend: b, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            }
        )

        await coordinator.start()
        await coordinator.awaitStartForTest()

        let initiallyOnline = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            return snap.totalAccepted == 4 && snap.accounts.allSatisfy { $0.lastTaskSync != nil }
        }
        #expect(initiallyOnline)

        // Simulate network loss
        await coordinator.setNetworkAvailable(false)
        try await Task.sleep(nanoseconds: 25_000_000)

        let offlineSnap = await coordinator.snapshot(includeWorkers: false)
        #expect(offlineSnap.networkOffline == true)
        #expect(offlineSnap.networkBadgeText == "网络已断开")
        #expect(offlineSnap.summaryText == "网络已断开，等待恢复后自动重连")
        #expect(offlineSnap.accounts.allSatisfy { $0.networkOffline && $0.failedCount == 0 })

        // Verify zero request hammering while offline
        let callsBeforePauseA = await backendA.calls.count
        let callsBeforePauseB = await backendB.calls.count
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(await backendA.calls.count == callsBeforePauseA)
        #expect(await backendB.calls.count == callsBeforePauseB)

        let roomPollsBeforeRestore = (await backendA.callCount("main:getRoomInfo")) + (await backendB.callCount("main:getRoomInfo"))
        let progressPollsBeforeRestoreA = await backendA.callCount("main:totalv2")
        let entersBeforeRestoreA = await backendA.callCount("route:x25Kn/E")

        // Restore network -> immediate room re-check, progress refresh, and worker reconnect despite 60s checkInterval!
        await coordinator.setNetworkAvailable(true)
        let restored = try await waitUntil {
            let snap = await coordinator.snapshot(includeWorkers: false)
            let roomPollsNow = (await backendA.callCount("main:getRoomInfo")) + (await backendB.callCount("main:getRoomInfo"))
            let progressNowA = await backendA.callCount("main:totalv2")
            let entersNowA = await backendA.callCount("route:x25Kn/E")
            return !snap.networkOffline
                && snap.totalAccepted == 4
                && roomPollsNow > roomPollsBeforeRestore
                && progressNowA > progressPollsBeforeRestoreA
                && entersNowA > entersBeforeRestoreA
        }
        #expect(restored)

        _ = await coordinator.stop()
    }

    @Test func systemWakeImmediatelyTriggersRoomRecheckProgressRefreshAndReconnect() async throws {
        let backend = LifecycleMockBackend()
        await backend.setActivityNodes([
            ActivityTaskNode(id: "cp-1", parentTaskID: "p1", taskName: "观看直播", current: 15, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        // Real Task.sleep + 60s checkInterval + 60s heartbeat interval
        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "A",
                cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a",
                roomID: "23612045",
                checkInterval: 60,
                autoClaim: false,
                watchThreads: 1
            ),
            timing: lifecycleFastTiming(),
            clientFactory: { _, isRoute in LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute) }
        )

        await watcher.start()
        let settled = try await waitUntil {
            let snap = await watcher.snapshot(includeWorkers: false)
            return snap.acceptedCount == 1 && snap.lastTaskSync != nil
        }
        #expect(settled)

        let roomBefore = await backend.callCount("main:getRoomInfo")
        let progressBefore = await backend.callCount("main:totalv2")
        let enterBefore = await backend.callCount("route:x25Kn/E")

        await watcher.handleSystemWake()

        let wokeAndResynced = try await waitUntil {
            let roomAfter = await backend.callCount("main:getRoomInfo")
            let progressAfter = await backend.callCount("main:totalv2")
            let enterAfter = await backend.callCount("route:x25Kn/E")
            let snap = await watcher.snapshot(includeWorkers: false)
            return roomAfter > roomBefore
                && progressAfter > progressBefore
                && enterAfter > enterBefore
                && snap.acceptedCount == 1
        }
        #expect(wokeAndResynced)

        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 1.0)
    }

    // MARK: 5. ETA Calculator & Enhanced Menu Bar Status

    @Test func watchETACalculatorValidatesBoundsComputesCompletionAndFormatsText() throws {
        let baseDate = try #require(ISO8601DateFormatter().date(from: "2026-12-05T05:22:00Z"))
        let utc = TimeZone(secondsFromGMT: 0)!

        // Valid 2.0x rate, 36m remaining -> 18 real minutes -> 05:40 UTC
        let eta = try #require(WatchETACalculator.estimate(
            remainingWatchMinutes: 36,
            serverCreditRate: 2.0,
            allowBaselineFallback: false,
            now: baseDate
        ))
        #expect(abs(eta.estimatedRealMinutes - 18.0) < 1e-6)
        #expect(eta.effectiveCreditRate == 2.0)
        #expect(eta.isEstimatedFromBaseline == false)
        #expect(eta.formattedRemainingText == "约 18 分钟")
        #expect(eta.formattedCompletionClock(in: utc) == "05:40")

        // Hour & minute formatting + current/target overload
        let longETA = try #require(WatchETACalculator.estimate(
            currentMinutes: 45,
            targetMinutes: 120,
            serverCreditRate: 1.0,
            now: baseDate
        ))
        #expect(longETA.formattedRemainingText == "约 1 小时 15 分钟")

        let exactHours = try #require(WatchETACalculator.estimate(
            remainingWatchMinutes: 120,
            serverCreditRate: 1.0,
            now: baseDate
        ))
        #expect(exactHours.formattedRemainingText == "约 2 小时")

        let subMinute = try #require(WatchETACalculator.estimate(
            remainingWatchMinutes: 2,
            serverCreditRate: 10.0,
            now: baseDate
        ))
        #expect(subMinute.formattedRemainingText == "不到 1 分钟")

        // Out-of-bounds / invalid rates rejected when fallback disabled
        let invalidRates: [Double?] = [nil, 0, -2.0, 0.05, 500.0, 999.0, .nan, .infinity]
        for bad in invalidRates {
            #expect(WatchETACalculator.estimate(remainingWatchMinutes: 30, serverCreditRate: bad, allowBaselineFallback: false, now: baseDate) == nil)
            let fallback = try #require(WatchETACalculator.estimate(remainingWatchMinutes: 30, serverCreditRate: bad, allowBaselineFallback: true, now: baseDate))
            #expect(fallback.isEstimatedFromBaseline == true)
            #expect(fallback.effectiveCreditRate == 1.0)
            #expect(fallback.estimatedRealMinutes == 30.0)
        }

        // Completed / zero / negative remaining returns nil even with baseline fallback
        #expect(WatchETACalculator.estimate(remainingWatchMinutes: 0, serverCreditRate: 2.0, allowBaselineFallback: true, now: baseDate) == nil)
        #expect(WatchETACalculator.estimate(remainingWatchMinutes: -10, serverCreditRate: 2.0, allowBaselineFallback: true, now: baseDate) == nil)
        #expect(WatchETACalculator.estimate(currentMinutes: 60, targetMinutes: 60, serverCreditRate: 2.0, allowBaselineFallback: true, now: baseDate) == nil)
    }

    @Test func menuBarStatusTextHandlesNetworkOfflineAndWaitingForLive() {
        let acc = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            running: true,
            currentMinutes: 15,
            targetMinutes: 60,
            hasConfirmedProgress: true
        )
        let normalSummary = MultiAccountProgressEvaluator.summarize([acc])
        #expect(normalSummary.menuBarStatusText(guarding: true, selected: acc, isWaitingForLive: false, networkOffline: true) == "网络断开")
        #expect(normalSummary.menuBarStatusText(guarding: true, selected: acc, isWaitingForLive: true, networkOffline: true) == "网络断开")
        #expect(normalSummary.menuBarStatusText(guarding: true, selected: acc, isWaitingForLive: true, networkOffline: false) == "待开播")
        #expect(normalSummary.menuBarStatusText(guarding: false, selected: acc, isWaitingForLive: true, networkOffline: true) == nil)

        // Claimables still take priority over waiting-for-live, while networkOffline overrides everything
        let claimableAcc = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            synced: true,
            running: true,
            currentMinutes: 30,
            targetMinutes: 60,
            hasConfirmedProgress: true,
            claimableCount: 2
        )
        let claimableSummary = MultiAccountProgressEvaluator.summarize([claimableAcc])
        #expect(claimableSummary.menuBarStatusText(guarding: true, selected: claimableAcc, isWaitingForLive: true, networkOffline: false) == "可领 2")
        #expect(claimableSummary.menuBarStatusText(guarding: true, selected: claimableAcc, isWaitingForLive: true, networkOffline: true) == "网络断开")
    }

    // MARK: 6. Non-Blocking Re-login & Offline-Aware Action Resolver

    @Test func guardActionResolverDoesNotBlockHealthyAccountsAndPropagatesRoomIsOffline() {
        // Selected account needs login, BUT 2 other healthy participating accounts are unfinished -> keep .startGuard!
        let nonBlocking = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 3,
            guarding: false,
            selectedAccountNeedsLogin: true,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 2,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false,
            roomIsOffline: true
        ))
        #expect(nonBlocking == GuardActionPresentation(
            primary: .startGuard(remainingAccounts: 2),
            roomIsOffline: true
        ))

        // All participating accounts need login -> .relogin
        let allExpired = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: false,
            selectedAccountNeedsLogin: true,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: true,
            roomIsOffline: false
        ))
        #expect(allExpired == GuardActionPresentation(primary: .relogin))

        // Selected needs login and no other participating accounts remain unfinished -> .relogin
        let othersDone = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: false,
            selectedAccountNeedsLogin: true,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 0,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false,
            roomIsOffline: false
        ))
        #expect(othersDone == GuardActionPresentation(primary: .relogin))

        // Healthy idle start while room is offline propagates roomIsOffline = true
        let offlineIdle = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 1,
            guarding: false,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 1,
            claimableCount: 0,
            isClaiming: false,
            autoStopWhenCompleted: true,
            allParticipatingNeedLogin: false,
            roomIsOffline: true
        ))
        #expect(offlineIdle == GuardActionPresentation(
            primary: .startGuard(remainingAccounts: nil),
            roomIsOffline: true
        ))
    }

    // MARK: 7. Session-Average Credit Rate & Consolidated Live Notifications

    private final class DeterministicClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: TimeInterval

        init(start: TimeInterval = 1000) {
            self.current = start
        }

        func now() -> TimeInterval {
            lock.withLock { current }
        }

        func advance(by seconds: TimeInterval) {
            lock.withLock { current += seconds }
        }
    }

    @Test func sessionAverageCreditRateRetainsFullSessionAndExcludesWaitingAndOfflineTime() async throws {
        let clock = DeterministicClock(start: 1000)
        let backend = LifecycleMockBackend()
        await backend.setRoomIsLive(false)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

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
            clockOffsetNow: { clock.now() }
        )

        let watcher = LiveWatcher(
            options: WatchOptions(
                accountID: 1,
                accountName: "主号",
                cookie: "DedeUserID=1; SESSDATA=s1; bili_jct=c1",
                roomID: "23612045",
                autoClaim: false,
                watchThreads: 2
            ),
            timing: timing,
            clientFactory: { _, isRoute in LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await watcher.start()
        let enteredWait = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return s.isWaitingForLive && s.lastTaskSync != nil
        }
        #expect(enteredWait)

        // Wait 30 minutes offline — must NOT count toward active watch time or session average.
        clock.advance(by: 1800)
        let waitSnap = await watcher.snapshot(includeWorkers: false)
        #expect(waitSnap.activeWatchMinutes == 0)
        #expect(waitSnap.sessionAverageCreditRate == nil)
        #expect(waitSnap.summaryText == "等待开播 · 开播后自动启动 2 路")

        // Stream goes live and workers establish heartbeats at t = 2800.
        await backend.setRoomIsLive(true)
        let becameLive = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return !s.isWaitingForLive && s.acceptedCount == 2
        }
        #expect(becameLive)

        // Minute 1: burst catch-up 10 -> 20 (+10 min in 1 min = 10.0x).
        clock.advance(by: 60)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 20, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        let burstSynced = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return (s.focusedGroup?.nodes.first?.current ?? 0) >= 20 && s.sessionAverageCreditRate != nil
        }
        #expect(burstSynced)

        // Network outage for 10 minutes — must NOT dilute session average.
        await watcher.setNetworkAvailable(false)
        clock.advance(by: 600)
        await watcher.setNetworkAvailable(true)
        let reconnected = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return !s.networkOffline && s.acceptedCount == 2
        }
        #expect(reconnected)

        // Next 4 active minutes (240s, evicting the initial 180s rolling window): 20 -> 24 (+4 min).
        // Whole-session gain = 14 min over 5 active minutes = 2.8x.
        clock.advance(by: 120)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 22, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        _ = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return (s.focusedGroup?.nodes.first?.current ?? 0) >= 22
        }
        clock.advance(by: 120)
        await backend.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 24, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        let steadySynced = try await waitUntil {
            let s = await watcher.snapshot(includeWorkers: false)
            return (s.focusedGroup?.nodes.first?.current ?? 0) >= 24
        }
        #expect(steadySynced)

        let finalSnap = await watcher.snapshot(includeWorkers: false)
        await watcher.stop()
        _ = await watcher.waitForStop(timeout: 2.0)

        let sessionAvg = try #require(finalSnap.sessionAverageCreditRate)
        #expect(abs(sessionAvg - 2.8) < 0.25)
        #expect(finalSnap.summaryText.contains("本轮均"))
    }

    @Test func multiAccountSessionAverageRetainsStoppedCompletedAccounts() async throws {
        let clock = DeterministicClock(start: 2000)
        let backendA = LifecycleMockBackend()
        let backendB = LifecycleMockBackend()
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 10, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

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
            clockOffsetNow: { clock.now() }
        )

        let coord = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "号A", cookie: "DedeUserID=1; SESSDATA=a; bili_jct=a", roomID: "23612045", autoClaim: false, watchThreads: 2),
                WatchOptions(accountID: 2, accountName: "号B", cookie: "DedeUserID=2; SESSDATA=b; bili_jct=b", roomID: "23612045", autoClaim: false, watchThreads: 2),
            ],
            staggerSeconds: 0.001,
            timing: timing,
            clientFactory: { cookie, isRoute in
                let backend = cookie.contains("DedeUserID=1") ? backendA : backendB
                return LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute)
            },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coord.start()
        await coord.awaitStartForTest()
        let syncedInitial = try await waitUntil {
            let s = await coord.snapshot(includeWorkers: false)
            return s.totalAccepted == 4 && s.accounts.allSatisfy { $0.lastTaskSync != nil }
        }
        #expect(syncedInitial)

        // Advance 60s: A gains +6 (6.0x), B gains +2 (2.0x).
        clock.advance(by: 60)
        await backendA.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 16, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])
        await backendB.setActivityNodes([
            ActivityTaskNode(id: "t1", parentTaskID: "p1", taskName: "观看直播", current: 12, target: 60, taskStatus: 1, groupLabel: "DAY1")
        ])

        let bothRated = try await waitUntil {
            let s = await coord.snapshot(includeWorkers: false)
            let accA = s.accounts.first { $0.accountID == 1 }
            let accB = s.accounts.first { $0.accountID == 2 }
            return (accA?.focusedGroup?.nodes.first?.current ?? 0) >= 16
                && (accB?.focusedGroup?.nodes.first?.current ?? 0) >= 12
                && accA?.sessionAverageCreditRate != nil
                && accB?.sessionAverageCreditRate != nil
        }
        #expect(bothRated)

        // Detach A (simulating A finished early and auto-stopped) while B continues.
        let stillRunning = await coord.stopAccount(1)
        #expect(stillRunning)

        let snapAfterStopA = await coord.snapshot(includeWorkers: false)
        _ = await coord.stop()

        let overallAvg = try #require(snapAfterStopA.sessionAverageCreditRate)
        #expect(abs(overallAvg - 4.0) < 0.25)
        let range = try #require(snapAfterStopA.sessionAverageCreditRateRange)
        #expect(abs(range.lowerBound - 2.0) < 0.25)
        #expect(abs(range.upperBound - 6.0) < 0.25)
    }

    @Test func multiAccountOfflineToLiveEmitsSingleConsolidatedNotificationAndCleanWaitingSummary() async throws {
        let backend = LifecycleMockBackend()
        await backend.setRoomIsLive(false)

        let coord = MultiAccountWatcher(
            optionsList: [
                WatchOptions(accountID: 1, accountName: "号1", cookie: "DedeUserID=1; SESSDATA=1; bili_jct=1", roomID: "23612045", autoClaim: false, watchThreads: 4),
                WatchOptions(accountID: 2, accountName: "号2", cookie: "DedeUserID=2; SESSDATA=2; bili_jct=2", roomID: "23612045", autoClaim: false, watchThreads: 4),
                WatchOptions(accountID: 3, accountName: "号3", cookie: "DedeUserID=3; SESSDATA=3; bili_jct=3", roomID: "23612045", autoClaim: false, watchThreads: 4),
            ],
            staggerSeconds: 0.001,
            timing: lifecycleFastTiming(waitingLiveRetry: 30.0),
            clientFactory: { _, isRoute in LifecycleMockClient(backend: backend, routeTag: isRoute ? "route" : "main", isRoute: isRoute) },
            sleep: { _ in try await Task.sleep(nanoseconds: 4_000_000) }
        )

        await coord.start()
        await coord.awaitStartForTest()
        let waitingReady = try await waitUntil {
            let s = await coord.snapshot(includeWorkers: false)
            return s.isWaitingForLive && s.accounts.count == 3 && s.accounts.allSatisfy(\.isWaitingForLive)
        }
        #expect(waitingReady)

        let waitingSnap = await coord.snapshot(includeWorkers: false)
        #expect(waitingSnap.summaryText.contains("等待开播"))
        #expect(waitingSnap.summaryText.contains("12 路等待开播"))
        #expect(!waitingSnap.summaryText.contains("0/12"))
        #expect(!waitingSnap.summaryText.contains("正在统计速度"))
        _ = await coord.drainEvents()

        // Transition room to live: should launch all 3 accounts and emit only ONE consolidated notify event.
        await backend.setRoomIsLive(true)
        let allLive = try await waitUntil {
            let s = await coord.snapshot(includeWorkers: false)
            return !s.isWaitingForLive && s.totalAccepted == 12
        }
        #expect(allLive)

        let events = await coord.drainEvents()
        _ = await coord.stop()

        let liveStartNotifications = events.filter { $0.event.notify && $0.event.message.contains("直播间已开播") }
        #expect(liveStartNotifications.count == 1)
        #expect(liveStartNotifications.first?.event.message.contains("3 个账号") == true)
    }

    // MARK: 7. Idle Multi-Account Refresh Planning

    @Test func idleRefreshPlannerTriggersWhenAnyParticipatingAccountIsUnsyncedEvenIfSelectedIsFresh() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let freshSelected = IdleSyncAccountState(
            syncedInCurrentScope: true,
            isFreshForCurrentDay: true,
            lastSync: now.addingTimeInterval(-2),
            lastAttemptAt: now.addingTimeInterval(-2),
            hasIssue: false,
            needsLogin: false
        )

        // Selected account (1) just synced 2s ago, but participating accounts (2, 3) are unsynced ("待同步").
        let action = IdleRefreshPlanner.decide(
            targetAccountIDs: [1, 2, 3],
            states: [1: freshSelected],
            now: now,
            staleInterval: 10,
            refreshing: false,
            inFlightAccountIDs: [],
            inFlightScopeMatches: false
        )
        #expect(action == .startNow)

        // If a refresh is already running ONLY for [1], must queue a follow-up so [2, 3] get synced!
        let queued = IdleRefreshPlanner.decide(
            targetAccountIDs: [1, 2, 3],
            states: [1: freshSelected],
            now: now,
            staleInterval: 10,
            refreshing: true,
            inFlightAccountIDs: [1],
            inFlightScopeMatches: true
        )
        #expect(queued == .queueFollowUp)

        // If the in-flight refresh ALREADY covers [1, 2, 3] in the same scope, do NOT queue a duplicate!
        let deduped = IdleRefreshPlanner.decide(
            targetAccountIDs: [1, 2, 3],
            states: [1: freshSelected],
            now: now,
            staleInterval: 10,
            refreshing: true,
            inFlightAccountIDs: [1, 2, 3],
            inFlightScopeMatches: true
        )
        #expect(deduped == .none)
    }

    @Test func idleRefreshPlannerRespectsStaleWindowExpiredAccountsAndRecentErrors() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let fresh = IdleSyncAccountState(
            syncedInCurrentScope: true,
            isFreshForCurrentDay: true,
            lastSync: now.addingTimeInterval(-3),
            lastAttemptAt: now.addingTimeInterval(-3),
            hasIssue: false,
            needsLogin: false
        )
        let expired = IdleSyncAccountState(
            syncedInCurrentScope: false,
            isFreshForCurrentDay: false,
            lastSync: nil,
            lastAttemptAt: now.addingTimeInterval(-60),
            hasIssue: true,
            needsLogin: true
        )
        let recentTransientError = IdleSyncAccountState(
            syncedInCurrentScope: false,
            isFreshForCurrentDay: false,
            lastSync: nil,
            lastAttemptAt: now.addingTimeInterval(-4),
            hasIssue: true,
            needsLogin: false
        )

        // Expired account and recent transient error (< 10s) must not trigger a refresh storm.
        let skipped = IdleRefreshPlanner.decide(
            targetAccountIDs: [1, 2, 3],
            states: [1: fresh, 2: expired, 3: recentTransientError],
            now: now,
            staleInterval: 10,
            refreshing: false,
            inFlightAccountIDs: [],
            inFlightScopeMatches: false
        )
        #expect(skipped == .none)

        // Once the transient error ages past staleInterval (>= 10s), retry!
        let olderTransientError = IdleSyncAccountState(
            syncedInCurrentScope: false,
            isFreshForCurrentDay: false,
            lastSync: nil,
            lastAttemptAt: now.addingTimeInterval(-12),
            hasIssue: true,
            needsLogin: false
        )
        let retry = IdleRefreshPlanner.decide(
            targetAccountIDs: [1, 2, 3],
            states: [1: fresh, 2: expired, 3: olderTransientError],
            now: now,
            staleInterval: 10,
            refreshing: false,
            inFlightAccountIDs: [],
            inFlightScopeMatches: false
        )
        #expect(retry == .startNow)

        // Crossed day/stage boundary triggers immediate refresh even if lastSync was 2s ago.
        let staleDay = IdleSyncAccountState(
            syncedInCurrentScope: true,
            isFreshForCurrentDay: false,
            lastSync: now.addingTimeInterval(-2),
            lastAttemptAt: now.addingTimeInterval(-2),
            hasIssue: false,
            needsLogin: false
        )
        let crossedDay = IdleRefreshPlanner.decide(
            targetAccountIDs: [1],
            states: [1: staleDay],
            now: now,
            staleInterval: 10,
            refreshing: false,
            inFlightAccountIDs: [],
            inFlightScopeMatches: false
        )
        #expect(crossedDay == .startNow)

        // Missing roomInfo (e.g. startup getRoomInfo transient failure) triggers refresh even when accounts are fresh.
        let missingRoom = IdleRefreshPlanner.decide(
            targetAccountIDs: [1],
            states: [1: fresh],
            now: now,
            staleInterval: 10,
            refreshing: false,
            inFlightAccountIDs: [],
            inFlightScopeMatches: false,
            roomInfoAvailable: false
        )
        #expect(missingRoom == .startNow)

        let missingRoomInFlight = IdleRefreshPlanner.decide(
            targetAccountIDs: [1],
            states: [1: fresh],
            now: now,
            staleInterval: 10,
            refreshing: true,
            inFlightAccountIDs: [1],
            inFlightScopeMatches: true,
            roomInfoAvailable: false
        )
        #expect(missingRoomInFlight == .none)
    }

    @Test func bilibiliNetworkRetryRecoversFromTransientTLSErrorsAndDoesNotRetryAuthOrCancel() async throws {
        #expect(BilibiliNetworkRetry.isTransientTransportError(URLError(.secureConnectionFailed)))
        #expect(BilibiliNetworkRetry.isTransientTransportError(URLError(.timedOut)))
        #expect(BilibiliNetworkRetry.isTransientTransportError(URLError(.networkConnectionLost)))
        #expect(!BilibiliNetworkRetry.isTransientTransportError(URLError(.cancelled)))
        #expect(!BilibiliNetworkRetry.isTransientTransportError(CancellationError()))
        #expect(!BilibiliNetworkRetry.isTransientTransportError(BilibiliAPIError.notLoggedIn("expired")))

        actor Counter {
            var count = 0
            func next() -> Int {
                count += 1
                return count
            }
        }

        let transientCounter = Counter()
        let recovered = try await BilibiliNetworkRetry.run(
            delays: [0, 0],
            sleep: { _ in },
            operation: {
                let attempt = await transientCounter.next()
                if attempt < 3 {
                    throw URLError(.secureConnectionFailed)
                }
                return "ok"
            }
        )
        #expect(recovered == "ok")
        #expect(await transientCounter.count == 3)

        let authCounter = Counter()
        do {
            _ = try await BilibiliNetworkRetry.run(
                delays: [0, 0],
                sleep: { _ in },
                operation: {
                    _ = await authCounter.next()
                    throw BilibiliAPIError.notLoggedIn("expired")
                }
            )
            Issue.record("Expected notLoggedIn to throw without retry")
        } catch {
            #expect(error as? BilibiliAPIError == .notLoggedIn("expired"))
        }
        #expect(await authCounter.count == 1)
    }

    // MARK: 8. Auto-Start On Live Planner & Flicker-Free Auto-Claim Presentation

    @Test func autoStartMonitorPlannerHandlesAllLiveOfflineCompletedAndPausedStates() {
        let nextBoundary = Date(timeIntervalSince1970: 1_796_572_805)

        // Disabled -> idle
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: false, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary, nextStageLabel: "DAY5"
        )) == .idle)

        // Already guarding or offline -> idle
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: true, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary
        )) == .idle)
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: true,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary
        )) == .idle)

        // App restarted after midnight while today's stage is unfinished and room is offline -> poll lightly for live
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: false,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary
        )) == .pollForLive(interval: 60.0))

        // Room is live AND progress is confirmed unfinished -> start immediately
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary
        )) == .startNow)

        // Room is live on cold launch before progress sync finishes -> wait/poll instead of false-starting on an already-claimed stage
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: false, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary
        )) == .pollForLive(interval: 60.0))

        // Current stage 100% claimed -> zero room polling, sleep cleanly until next boundary
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: false, allParticipatingClaimed: true,
            manuallyPausedCurrentStage: false, nextBoundaryDate: nextBoundary, nextStageLabel: "DAY5"
        )) == .waitForNextBoundary(targetDate: nextBoundary, stageLabel: "DAY5"))

        // User explicitly stopped during current live stage -> respect pause until next boundary
        #expect(AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: true, guarding: false, claiming: false, networkOffline: false,
            hasRoom: true, hasEligibleAccounts: true, roomIsLive: true,
            hasConfirmedUnfinished: true, allParticipatingClaimed: false,
            manuallyPausedCurrentStage: true, nextBoundaryDate: nextBoundary, nextStageLabel: "DAY5"
        )) == .waitForNextBoundary(targetDate: nextBoundary, stageLabel: "DAY5"))
    }

    @Test func autoClaimSuppressesTransientSecondaryClaimButtonAndHighlightsDuringGuarding() {
        let steadyHero = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: true,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 2,
            claimableCount: 1,
            isClaiming: true,
            autoStopWhenCompleted: true,
            suppressSecondaryClaimButton: true
        ))
        #expect(steadyHero.primary == .stopGuard)
        #expect(steadyHero.secondaryClaimCount == nil)

        // When auto-claim is disabled or failed (suppressSecondaryClaimButton == false), surface manual CTA.
        let manualHero = GuardActionResolver.resolve(GuardActionInput(
            accountCount: 2,
            guarding: true,
            selectedAccountNeedsLogin: false,
            selectedAccountAllClaimed: false,
            allParticipatingClaimed: false,
            allParticipatingWatchCompleted: false,
            unfinishedParticipatingCount: 2,
            claimableCount: 1,
            isClaiming: false,
            autoStopWhenCompleted: true,
            suppressSecondaryClaimButton: false
        ))
        #expect(manualHero.primary == .stopGuard)
        #expect(manualHero.secondaryClaimCount == 1)

        // Menu bar and account chip stay steady on watch minutes while auto-claim handles claimable tier silently.
        let acc = AccountProgressInput(
            accountID: 1,
            accountName: "A",
            participating: true,
            synced: true,
            isSyncFreshForCurrentDay: true,
            running: true,
            claiming: true,
            currentMinutes: 60,
            targetMinutes: 240,
            hasConfirmedProgress: true,
            claimableCount: 1
        )
        let summary = MultiAccountProgressEvaluator.summarize([acc])
        #expect(summary.menuBarStatusText(guarding: true, selected: acc, suppressClaimableHighlight: true) == "60/240m")
        #expect(summary.menuBarStatusText(guarding: true, selected: acc, suppressClaimableHighlight: false) == "可领 1")
        #expect(MultiAccountProgressSummary.quickSummary(for: acc, guarding: true, suppressClaimableHighlight: true) == "60/240m")
        #expect(MultiAccountProgressSummary.quickSummary(for: acc, guarding: true, suppressClaimableHighlight: false) == "1 项可领")
    }
}

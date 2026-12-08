import Foundation

public struct MultiAccountWatchSnapshot: Sendable, Equatable {
    public let running: Bool
    public let accounts: [AccountWatchSnapshot]
    public let allWorkers: [WatchWorkerStatus]
    public let totalAccepted: Int
    public let totalConfiguredRoutes: Int
    public let totalHeartbeats: Int
    public let activeAccountCount: Int
    public let expiredAccountCount: Int
    public let perAccountConfiguredRoutes: Int?
    public let averageServerCreditRate: Double?
    public let serverCreditRateRange: ClosedRange<Double>?
    public let sessionAverageCreditRate: Double?
    public let sessionAverageCreditRateRange: ClosedRange<Double>?
    public let maxActiveWatchMinutes: Double
    public let maxLocalElapsedMinutes: Double
    public let summaryText: String
    public let networkBadgeText: String
    public let anyTaskMonitorDegraded: Bool
    public let startedAt: Date?
    public let isWaitingForLive: Bool
    public let lastRoomCheckAt: Date?
    public let networkOffline: Bool

    public init(
        running: Bool,
        accounts: [AccountWatchSnapshot],
        allWorkers: [WatchWorkerStatus],
        totalAccepted: Int,
        totalConfiguredRoutes: Int,
        totalHeartbeats: Int,
        activeAccountCount: Int = 0,
        expiredAccountCount: Int = 0,
        perAccountConfiguredRoutes: Int? = nil,
        averageServerCreditRate: Double? = nil,
        serverCreditRateRange: ClosedRange<Double>? = nil,
        sessionAverageCreditRate: Double? = nil,
        sessionAverageCreditRateRange: ClosedRange<Double>? = nil,
        maxActiveWatchMinutes: Double = 0,
        maxLocalElapsedMinutes: Double,
        summaryText: String,
        networkBadgeText: String,
        anyTaskMonitorDegraded: Bool,
        startedAt: Date?,
        isWaitingForLive: Bool = false,
        lastRoomCheckAt: Date? = nil,
        networkOffline: Bool = false
    ) {
        self.running = running
        self.accounts = accounts
        self.allWorkers = allWorkers
        self.totalAccepted = totalAccepted
        self.totalConfiguredRoutes = totalConfiguredRoutes
        self.totalHeartbeats = totalHeartbeats
        self.activeAccountCount = activeAccountCount
        self.expiredAccountCount = expiredAccountCount
        self.perAccountConfiguredRoutes = perAccountConfiguredRoutes
        self.averageServerCreditRate = averageServerCreditRate
        self.serverCreditRateRange = serverCreditRateRange
        self.sessionAverageCreditRate = sessionAverageCreditRate
        self.sessionAverageCreditRateRange = sessionAverageCreditRateRange
        self.maxActiveWatchMinutes = maxActiveWatchMinutes
        self.maxLocalElapsedMinutes = maxLocalElapsedMinutes
        self.summaryText = summaryText
        self.networkBadgeText = networkBadgeText
        self.anyTaskMonitorDegraded = anyTaskMonitorDegraded
        self.startedAt = startedAt
        self.isWaitingForLive = isWaitingForLive
        self.lastRoomCheckAt = lastRoomCheckAt
        self.networkOffline = networkOffline
    }
}

public struct AccountLogEvent: Sendable, Equatable {
    public let accountID: Int64
    public let accountName: String
    public let event: WatchLogEvent

    public var formattedMessage: String {
        "[\(accountName)] \(event.message)"
    }
}

/// Coordinates multiple `LiveWatcher` instances across deduplicated Bilibili accounts.
public actor MultiAccountWatcher {
    private struct ChildEntry {
        let accountID: Int64
        let accountName: String
        let identity: String
        let roomID: String
        let checkInterval: Int
        let watchThreads: Int
        let cookie: String
        let watcher: LiveWatcher
    }

    private var children: [ChildEntry] = []
    private let timing: WatchTimingConfig
    private let clientFactory: LiveWatcher.ClientFactory?
    private let connectionStartPacer: ConnectionStartPacer
    private let claimStaggerSeconds: TimeInterval
    private let sleepFn: LiveWatcher.Sleeper
    private var stopRequested = false
    private var runningState = false
    private var startCompleted = false
    private var networkOffline = false
    private var networkEpoch: UInt64 = 0
    private var startTask: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?
    private var roomPollerTasks: [String: Task<Void, Never>] = [:]
    private var roomPollerGenerations: [String: UInt64] = [:]
    private var latestRoomByID: [String: (room: RoomInfo, checkedAt: Date)] = [:]
    private var pollerSleepTasks: [UUID: Task<Void, any Error>] = [:]
    private var offlineWaitTasks: [UUID: Task<Void, Never>] = [:]
    private var inFlightReplacements: [UUID: (accountID: Int64, roomID: String)] = [:]
    private var accountReplaceEpoch: [Int64: UInt64] = [:]
    private var completedAccountSessionStats: [Int64: (rate: Double, activeMinutes: Double)] = [:]
    private var coordinatorEvents: [AccountLogEvent] = []

    private var hasInFlightReplacement: Bool { !inFlightReplacements.isEmpty }

    /// `staggerSeconds` is the interval between accounts in a batch claim.
    public init(
        optionsList: [WatchOptions],
        staggerSeconds: TimeInterval = 2.0,
        timing: WatchTimingConfig = .standard,
        clientFactory: LiveWatcher.ClientFactory? = nil,
        sleep: @escaping LiveWatcher.Sleeper = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.claimStaggerSeconds = staggerSeconds
        self.timing = timing
        self.clientFactory = clientFactory
        self.sleepFn = sleep

        let pacer = ConnectionStartPacer(
            interval: timing.watchStartInterval, now: timing.clockOffsetNow, sleep: sleep
        )
        self.connectionStartPacer = pacer

        var identityOwner: [String: String] = [:]
        for opt in optionsList {
            let identity = BilibiliSigning.accountIdentity(cookie: opt.cookie)
            if let keptName = identityOwner[identity] {
                coordinatorEvents.append(AccountLogEvent(
                    accountID: opt.accountID,
                    accountName: opt.accountName,
                    event: WatchLogEvent(category: "账号", message: "检测到同一 B 站账号：\(opt.accountName) 已与 \(keptName) 合并，本次只启动一组")
                ))
                continue
            }
            identityOwner[identity] = opt.accountName
            let watcher = LiveWatcher(
                options: opt,
                timing: timing,
                clientFactory: clientFactory,
                sleep: sleep,
                connectionStartPacer: pacer,
                usesExternalRoomFeed: true
            )
            children.append(ChildEntry(
                accountID: opt.accountID,
                accountName: opt.accountName,
                identity: identity,
                roomID: opt.roomID,
                checkInterval: opt.checkInterval,
                watchThreads: opt.watchThreads,
                cookie: opt.cookie,
                watcher: watcher
            ))
        }
    }

    public var childCount: Int { children.count }
    var activeRoomPollerCount: Int { roomPollerTasks.count }

    public func start() {
        guard !runningState else { return }
        stopRequested = false
        runningState = true
        startCompleted = false
        completedAccountSessionStats.removeAll()
        ensureRoomPollersForAllChildren()
        startTask = Task { [weak self] in
            await self?.startAccounts()
        }
    }

    private func startAccounts() async {
        defer { startCompleted = true }
        let initialIDs = children.map(\.accountID)
        for accountID in initialIDs {
            if stopRequested || Task.isCancelled { return }
            guard let item = children.first(where: { $0.accountID == accountID }) else { continue }
            if networkOffline || networkEpoch > 0 {
                let available = !networkOffline
                let epoch = networkEpoch
                await item.watcher.setNetworkAvailable(available, epoch: epoch, emitLog: false)
            }
            if stopRequested || Task.isCancelled || !children.contains(where: { $0.watcher === item.watcher }) {
                await item.watcher.stop()
                if stopRequested || Task.isCancelled { return }
                continue
            }
            await item.watcher.start()
            if stopRequested || Task.isCancelled || !children.contains(where: { $0.watcher === item.watcher }) {
                await item.watcher.stop()
                if stopRequested || Task.isCancelled { return }
                continue
            }
            if let cached = latestRoomByID[item.roomID] {
                await item.watcher.receiveSharedRoomInfo(cached.room, checkedAt: cached.checkedAt)
                if stopRequested || Task.isCancelled || !children.contains(where: { $0.watcher === item.watcher }) {
                    await item.watcher.stop()
                    if stopRequested || Task.isCancelled { return }
                    continue
                }
            }
        }
    }

    public func awaitStartForTest() async {
        await startTask?.value
    }

    public func stop() async -> Bool {
        stopRequested = true
        runningState = false
        startTask?.cancel()
        claimTask?.cancel()
        cancelAllPollerSleeps()
        cancelAllOfflineWaits()
        let pollers = detachAllRoomPollers()
        let watchers = children.map(\.watcher)
        let allStopped = await withTaskGroup(of: Bool.self) { group in
            for watcher in watchers {
                group.addTask {
                    await watcher.stop()
                    return await watcher.waitForStop(timeout: 2.0)
                }
            }
            for poller in pollers {
                group.addTask {
                    await poller.value
                    return true
                }
            }
            var ok = true
            for await stopped in group {
                if !stopped { ok = false }
            }
            return ok
        }
        await startTask?.value
        await claimTask?.value
        startTask = nil
        claimTask = nil
        return allStopped
    }

    /// Hot-add a new account into the session (deduplicating by Bilibili account identity).
    /// Starts the new watcher immediately if the coordinator is currently running.
    public func addAccount(_ options: WatchOptions) async -> Bool {
        let identity = BilibiliSigning.accountIdentity(cookie: options.cookie)
        if let existing = children.first(where: { $0.identity == identity }) {
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "检测到同一 B 站账号：\(options.accountName) 已与 \(existing.accountName) 合并，未重复加入")
            ))
            return false
        }
        if children.contains(where: { $0.accountID == options.accountID })
            || inFlightReplacements.values.contains(where: { $0.accountID == options.accountID }) {
            return false
        }

        let watcher = LiveWatcher(
            options: options,
            timing: timing,
            clientFactory: clientFactory,
            sleep: sleepFn,
            connectionStartPacer: connectionStartPacer,
            usesExternalRoomFeed: true
        )
        let entry = ChildEntry(
            accountID: options.accountID,
            accountName: options.accountName,
            identity: identity,
            roomID: options.roomID,
            checkInterval: options.checkInterval,
            watchThreads: options.watchThreads,
            cookie: options.cookie,
            watcher: watcher
        )
        children.append(entry)
        completedAccountSessionStats.removeValue(forKey: options.accountID)

        if networkOffline || networkEpoch > 0 {
            let available = !networkOffline
            let epoch = networkEpoch
            await watcher.setNetworkAvailable(available, epoch: epoch, emitLog: false)
        }

        guard children.contains(where: { $0.watcher === watcher }) else {
            await watcher.stop()
            return false
        }

        if runningState && !stopRequested {
            await watcher.start()
            if stopRequested || Task.isCancelled || !children.contains(where: { $0.watcher === watcher }) {
                await watcher.stop()
                return false
            }
            ensureRoomPoller(for: options.roomID)
            if let cached = latestRoomByID[options.roomID] {
                await watcher.receiveSharedRoomInfo(cached.room, checkedAt: cached.checkedAt)
                if stopRequested || Task.isCancelled || !children.contains(where: { $0.watcher === watcher }) {
                    await watcher.stop()
                    return false
                }
            }
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "已实时加入当前挂宝（\(options.watchThreads) 路并发）")
            ))
        } else {
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "已加入账号队列（\(options.watchThreads) 路并发）")
            ))
        }
        return true
    }

    /// Stops and detaches any existing child matching `options.accountID` (if present), then attaches and starts the fresh `WatchOptions`.
    public func replaceAccount(_ options: WatchOptions) async -> Bool {
        let replacementToken = UUID()
        let epoch = (accountReplaceEpoch[options.accountID] ?? 0) &+ 1
        accountReplaceEpoch[options.accountID] = epoch
        inFlightReplacements[replacementToken] = (accountID: options.accountID, roomID: options.roomID)
        defer {
            inFlightReplacements.removeValue(forKey: replacementToken)
            pruneUnusedRoomPollers()
        }

        let shouldStart = runningState && !stopRequested
        while true {
            let removed = children.filter { $0.accountID == options.accountID }
            guard !removed.isEmpty else { break }
            children.removeAll { $0.accountID == options.accountID }

            for item in removed {
                await item.watcher.stop()
                _ = await item.watcher.waitForStop(timeout: 2.0)
                let residual = await item.watcher.drainEvents()
                for ev in residual {
                    coordinatorEvents.append(AccountLogEvent(accountID: item.accountID, accountName: item.accountName, event: ev))
                }
            }

            if (shouldStart && stopRequested) || accountReplaceEpoch[options.accountID] != epoch {
                return false
            }
        }

        if (shouldStart && stopRequested) || accountReplaceEpoch[options.accountID] != epoch {
            return false
        }

        if children.contains(where: { $0.accountID == options.accountID }) {
            return false
        }

        let identity = BilibiliSigning.accountIdentity(cookie: options.cookie)
        if let existing = children.first(where: { $0.identity == identity }) {
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "检测到同一 B 站账号：\(options.accountName) 已与 \(existing.accountName) 合并，未重复加入")
            ))
            return false
        }

        let watcher = LiveWatcher(
            options: options,
            timing: timing,
            clientFactory: clientFactory,
            sleep: sleepFn,
            connectionStartPacer: connectionStartPacer,
            usesExternalRoomFeed: true
        )
        let entry = ChildEntry(
            accountID: options.accountID,
            accountName: options.accountName,
            identity: identity,
            roomID: options.roomID,
            checkInterval: options.checkInterval,
            watchThreads: options.watchThreads,
            cookie: options.cookie,
            watcher: watcher
        )
        children.append(entry)
        completedAccountSessionStats.removeValue(forKey: options.accountID)

        if networkOffline || networkEpoch > 0 {
            let available = !networkOffline
            let epoch = networkEpoch
            await watcher.setNetworkAvailable(available, epoch: epoch, emitLog: false)
        }

        let stillAttached = children.contains(where: { $0.watcher === watcher })
        if shouldStart && !stopRequested && !Task.isCancelled && accountReplaceEpoch[options.accountID] == epoch && stillAttached {
            runningState = true
            await watcher.start()
            if stopRequested || Task.isCancelled || accountReplaceEpoch[options.accountID] != epoch || !children.contains(where: { $0.watcher === watcher }) {
                await watcher.stop()
                if accountReplaceEpoch[options.accountID] != epoch {
                    children.removeAll { $0.watcher === watcher }
                }
                return false
            }
            ensureRoomPoller(for: options.roomID)
            if let cached = latestRoomByID[options.roomID] {
                await watcher.receiveSharedRoomInfo(cached.room, checkedAt: cached.checkedAt)
                if stopRequested || Task.isCancelled || accountReplaceEpoch[options.accountID] != epoch || !children.contains(where: { $0.watcher === watcher }) {
                    await watcher.stop()
                    if accountReplaceEpoch[options.accountID] != epoch {
                        children.removeAll { $0.watcher === watcher }
                    }
                    return false
                }
            }
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "已更新登录凭据并重新加入挂宝（\(options.watchThreads) 路并发）")
            ))
        } else if accountReplaceEpoch[options.accountID] != epoch || !stillAttached || (shouldStart && (stopRequested || Task.isCancelled)) {
            await watcher.stop()
            if accountReplaceEpoch[options.accountID] != epoch {
                children.removeAll { $0.watcher === watcher }
            }
            return false
        } else {
            coordinatorEvents.append(AccountLogEvent(
                accountID: options.accountID,
                accountName: options.accountName,
                event: WatchLogEvent(category: "账号", message: "已更新登录凭据")
            ))
        }
        return true
    }

    /// Stop and detach a single account from the running session; returns `true` if other accounts remain active.
    public func stopAccount(_ accountID: Int64) async -> Bool {
        accountReplaceEpoch[accountID] = (accountReplaceEpoch[accountID] ?? 0) &+ 1
        let removed = children.filter { $0.accountID == accountID }
        children.removeAll { $0.accountID == accountID }
        for item in removed {
            await item.watcher.stop()
            _ = await item.watcher.waitForStop(timeout: 2.0)
            let finalSnap = await item.watcher.snapshot(includeWorkers: false)
            if !finalSnap.loginExpired, let avgRate = finalSnap.sessionAverageCreditRate {
                completedAccountSessionStats[item.accountID] = (rate: avgRate, activeMinutes: finalSnap.activeWatchMinutes)
            }
            let residual = await item.watcher.drainEvents()
            for ev in residual {
                coordinatorEvents.append(AccountLogEvent(accountID: item.accountID, accountName: item.accountName, event: ev))
            }
        }
        pruneUnusedRoomPollers()
        var hasActiveOrRunningChild = false
        for item in children {
            let snap = await item.watcher.snapshot(includeWorkers: false)
            if !snap.loginExpired || snap.running {
                hasActiveOrRunningChild = true
                break
            }
        }
        let hasOtherReplacement = inFlightReplacements.values.contains { $0.accountID != accountID }
        if (children.isEmpty && !hasOtherReplacement) || (!hasActiveOrRunningChild && !hasOtherReplacement) {
            stopRequested = true
            runningState = false
            startTask?.cancel()
            claimTask?.cancel()
            cancelAllPollerSleeps()
            cancelAllOfflineWaits()
            _ = detachAllRoomPollers()
            startTask = nil
            claimTask = nil
            return false
        }
        return runningState
    }

    public func claimSingleTask(accountID: Int64, taskID: String, isActivityTask: Bool? = nil) async -> Bool {
        guard let item = children.first(where: { $0.accountID == accountID }) else {
            return false
        }
        await item.watcher.claimSingleTask(taskID: taskID, isActivityTask: isActivityTask)
        return true
    }

    public func fetchAllWorkers() async -> [WatchWorkerStatus] {
        var result: [WatchWorkerStatus] = []
        for item in children {
            let list = await item.watcher.workerStatusesList()
            result.append(contentsOf: list)
        }
        return result
    }

    public func setAutoClaim(_ enabled: Bool) async {
        for item in children {
            await item.watcher.setAutoClaim(enabled)
        }
    }

    public func setAutoClaimPolicy(_ policy: AutoClaimPolicy) async {
        for item in children {
            await item.watcher.setAutoClaimPolicy(policy)
        }
    }

    public func setNetworkAvailable(_ available: Bool) async {
        let offline = !available
        guard networkOffline != offline else { return }
        networkOffline = offline
        networkEpoch &+= 1
        let epoch = networkEpoch
        if offline {
            cancelAllPollerSleeps()
            if runningState && !stopRequested {
                coordinatorEvents.append(AccountLogEvent(
                    accountID: 0,
                    accountName: "系统",
                    event: WatchLogEvent(category: "网络", message: "网络已断开，已暂停请求与重连，等待网络恢复", level: "warning")
                ))
            }
        } else {
            cancelAllOfflineWaits()
            cancelAllPollerSleeps()
            if runningState && !stopRequested {
                coordinatorEvents.append(AccountLogEvent(
                    accountID: 0,
                    accountName: "系统",
                    event: WatchLogEvent(category: "网络", message: "网络已恢复，正在重新检查直播间并恢复挂宝")
                ))
            }
        }
        let watchers = children.map(\.watcher)
        for watcher in watchers {
            if networkEpoch != epoch { break }
            await watcher.setNetworkAvailable(available, epoch: epoch, emitLog: false)
        }
    }

    public func handleSystemWake() async {
        guard runningState && !stopRequested else { return }
        coordinatorEvents.append(AccountLogEvent(
            accountID: 0,
            accountName: "系统",
            event: WatchLogEvent(category: "网络", message: "检测到系统唤醒，正在重新同步直播间状态并恢复连接")
        ))
        if !networkOffline {
            cancelAllPollerSleeps()
        }
        let watchers = children.map(\.watcher)
        for watcher in watchers {
            await watcher.handleSystemWake(emitLog: false)
        }
    }

    public func claimCompletedTasks(accountIDs: Set<Int64>? = nil) {
        guard claimTask == nil else {
            coordinatorEvents.append(AccountLogEvent(
                accountID: 0,
                accountName: "系统",
                event: WatchLogEvent(category: "领奖", message: "正在领奖，请稍候")
            ))
            return
        }
        claimTask = Task { [weak self] in
            await self?.runStaggeredClaim(accountIDs: accountIDs)
        }
    }

    private func runStaggeredClaim(accountIDs: Set<Int64>?) async {
        defer { claimTask = nil }
        let targets = children.filter { accountIDs?.contains($0.accountID) ?? true }
        for (index, item) in targets.enumerated() {
            if stopRequested || Task.isCancelled { return }
            if index > 0 && claimStaggerSeconds > 0 {
                try? await sleepFn(claimStaggerSeconds)
                if stopRequested || Task.isCancelled { return }
            }
            guard containsAccount(item.accountID) else { continue }
            await item.watcher.claimCompletedTasks()
        }
    }

    public func claimCompletedTasksAndWait(accountIDs: Set<Int64>? = nil) async {
        claimCompletedTasks(accountIDs: accountIDs)
        await claimTask?.value
        let targets = children.filter { accountIDs?.contains($0.accountID) ?? true }
        for item in targets {
            if stopRequested || Task.isCancelled { return }
            await item.watcher.awaitClaimForTest()
        }
    }

    func awaitClaimForTest() async {
        await claimTask?.value
    }

    public func refreshProgressOnce() async {
        await withTaskGroup(of: Void.self) { group in
            for item in children {
                group.addTask { await item.watcher.refreshProgressOnce() }
            }
        }
    }

    public func rediscoverTasksOnce() async {
        await withTaskGroup(of: Void.self) { group in
            for item in children {
                group.addTask { await item.watcher.rediscoverTasksOnce() }
            }
        }
    }

    public func drainEvents() async -> [AccountLogEvent] {
        var collected = coordinatorEvents
        coordinatorEvents.removeAll()
        for item in children {
            let childEvents = await item.watcher.drainEvents()
            for ev in childEvents {
                collected.append(AccountLogEvent(accountID: item.accountID, accountName: item.accountName, event: ev))
            }
        }
        return collected
    }

    public func snapshot(includeWorkers: Bool = true) async -> MultiAccountWatchSnapshot {
        var snapshots: [AccountWatchSnapshot] = []
        snapshots.reserveCapacity(children.count)
        for item in children {
            snapshots.append(await item.watcher.snapshot(includeWorkers: includeWorkers))
        }

        let activeSnapshots = snapshots.filter { !$0.loginExpired }
        let expiredCount = snapshots.count - activeSnapshots.count
        let activeAccountCount = activeSnapshots.count

        let allWorkers = includeWorkers ? snapshots.flatMap(\.workers) : []
        let totalAccepted = activeSnapshots.reduce(0) { $0 + $1.acceptedCount }
        let totalConfiguredRoutes = activeSnapshots.reduce(0) { $0 + $1.configuredThreads }
        let distinctConfigured = Set(activeSnapshots.map(\.configuredThreads))
        let perAccountConfiguredRoutes = distinctConfigured.count == 1 ? distinctConfigured.first : nil

        let totalHeartbeats = activeSnapshots.reduce(0) { $0 + $1.heartbeatCount }
        let rates = activeSnapshots.compactMap(\.serverCreditRate)
        let averageRate = rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count)
        let rateRange: ClosedRange<Double>? = if let minRate = rates.min(), let maxRate = rates.max() {
            minRate...maxRate
        } else {
            nil
        }

        var sessionRatesByAccount: [Int64: Double] = [:]
        var activeMinutesPool: [Double] = []
        for (uid, stat) in completedAccountSessionStats {
            sessionRatesByAccount[uid] = stat.rate
            activeMinutesPool.append(stat.activeMinutes)
        }
        for acc in activeSnapshots {
            activeMinutesPool.append(acc.activeWatchMinutes)
            if let sRate = acc.sessionAverageCreditRate {
                sessionRatesByAccount[acc.accountID] = sRate
            }
        }
        let sessionRates = Array(sessionRatesByAccount.values)
        let sessionAverageRate = sessionRates.isEmpty ? nil : sessionRates.reduce(0, +) / Double(sessionRates.count)
        let sessionRateRange: ClosedRange<Double>? = if let minS = sessionRates.min(), let maxS = sessionRates.max() {
            minS...maxS
        } else {
            nil
        }
        let maxActiveMinutes = activeMinutesPool.max() ?? 0

        let startingCount = activeSnapshots.reduce(0) { $0 + $1.startingCount }
        let reconnectingCount = activeSnapshots.reduce(0) { $0 + $1.reconnectingCount }
        let retryingCount = activeSnapshots.reduce(0) { $0 + $1.retryingCount }
        let waitingCount = activeSnapshots.reduce(0) { $0 + $1.waitingCount }
        let failedCount = activeSnapshots.reduce(0) { $0 + $1.failedCount }

        let maxElapsed = activeSnapshots.map(\.localElapsedMinutes).max() ?? 0
        let startedAt = activeSnapshots.compactMap(\.startedAt).min()
        let anyDegraded = activeSnapshots.contains(where: \.taskMonitorDegraded)

        let anyChildRunning = snapshots.contains(where: \.running)
        let effectiveRunning: Bool
        if stopRequested || !runningState || (children.isEmpty && !hasInFlightReplacement) {
            effectiveRunning = false
        } else if startCompleted && !anyChildRunning && !hasInFlightReplacement {
            runningState = false
            effectiveRunning = false
            cancelAllPollerSleeps()
            cancelAllOfflineWaits()
            _ = detachAllRoomPollers()
        } else {
            effectiveRunning = true
        }

        let effectiveNetworkOffline = networkOffline || (!activeSnapshots.isEmpty && activeSnapshots.allSatisfy(\.networkOffline))
        let isWaitingForLive = effectiveRunning
            && !effectiveNetworkOffline
            && !activeSnapshots.isEmpty
            && totalAccepted == 0
            && failedCount == 0
            && activeSnapshots.contains(where: \.isWaitingForLive)
        let checkDates = activeSnapshots.compactMap(\.lastRoomCheckAt) + latestRoomByID.values.map(\.checkedAt)
        let lastRoomCheckAt = checkDates.max()

        let badge = computeNetworkBadge(
            activeSnapshots: activeSnapshots,
            expiredCount: expiredCount,
            accepted: totalAccepted,
            waitingCount: waitingCount,
            failedCount: failedCount,
            rates: rates,
            averageRate: averageRate,
            rateRange: rateRange,
            isWaitingForLive: isWaitingForLive,
            networkOffline: effectiveNetworkOffline
        )
        let summary = computeSummary(
            activeSnapshots: activeSnapshots,
            expiredCount: expiredCount,
            accepted: totalAccepted,
            totalConfiguredRoutes: totalConfiguredRoutes,
            perAccountConfiguredRoutes: perAccountConfiguredRoutes,
            rates: rates,
            sessionAverageRate: sessionAverageRate,
            startingCount: startingCount,
            reconnectingCount: reconnectingCount,
            retryingCount: retryingCount,
            waitingCount: waitingCount,
            failedCount: failedCount,
            isWaitingForLive: isWaitingForLive,
            networkOffline: effectiveNetworkOffline
        )

        return MultiAccountWatchSnapshot(
            running: effectiveRunning,
            accounts: snapshots,
            allWorkers: allWorkers,
            totalAccepted: totalAccepted,
            totalConfiguredRoutes: totalConfiguredRoutes,
            totalHeartbeats: totalHeartbeats,
            activeAccountCount: activeAccountCount,
            expiredAccountCount: expiredCount,
            perAccountConfiguredRoutes: perAccountConfiguredRoutes,
            averageServerCreditRate: averageRate,
            serverCreditRateRange: rateRange,
            sessionAverageCreditRate: sessionAverageRate,
            sessionAverageCreditRateRange: sessionRateRange,
            maxActiveWatchMinutes: maxActiveMinutes,
            maxLocalElapsedMinutes: maxElapsed,
            summaryText: summary,
            networkBadgeText: badge,
            anyTaskMonitorDegraded: anyDegraded,
            startedAt: startedAt,
            isWaitingForLive: isWaitingForLive,
            lastRoomCheckAt: lastRoomCheckAt,
            networkOffline: effectiveNetworkOffline
        )
    }

    // MARK: - Shared Room Polling

    private func ensureRoomPollersForAllChildren() {
        let uniqueRooms = Set(children.map(\.roomID))
        for roomID in uniqueRooms {
            ensureRoomPoller(for: roomID)
        }
    }

    private func ensureRoomPoller(for roomID: String) {
        guard runningState && !stopRequested && !roomID.isEmpty else { return }
        guard roomPollerTasks[roomID] == nil else { return }
        let gen = (roomPollerGenerations[roomID] ?? 0) &+ 1
        roomPollerGenerations[roomID] = gen
        roomPollerTasks[roomID] = Task { [weak self] in
            await self?.runSharedRoomPoller(roomID: roomID, generation: gen)
        }
    }

    private func pruneUnusedRoomPollers() {
        let activeRoomIDs = Set(children.map(\.roomID)).union(inFlightReplacements.values.map(\.roomID))
        for roomID in Array(roomPollerTasks.keys) where !activeRoomIDs.contains(roomID) {
            roomPollerGenerations[roomID] = (roomPollerGenerations[roomID] ?? 0) &+ 1
            roomPollerTasks.removeValue(forKey: roomID)?.cancel()
            latestRoomByID.removeValue(forKey: roomID)
        }
    }

    private func detachAllRoomPollers() -> [Task<Void, Never>] {
        let tasks = Array(roomPollerTasks.values)
        for roomID in roomPollerTasks.keys {
            roomPollerGenerations[roomID] = (roomPollerGenerations[roomID] ?? 0) &+ 1
        }
        for task in tasks {
            task.cancel()
        }
        roomPollerTasks.removeAll()
        return tasks
    }

    private func runSharedRoomPoller(roomID: String, generation: UInt64) async {
        var client: (any BilibiliWatchClient)?
        var clientOwnerAccountID: Int64?
        defer {
            if let c = client {
                Task { await c.close() }
            }
            if roomPollerGenerations[roomID] == generation {
                roomPollerTasks.removeValue(forKey: roomID)
            }
        }

        while !stopRequested && !Task.isCancelled && runningState && roomPollerGenerations[roomID] == generation {
            await waitWhileNetworkOffline()
            guard !stopRequested && !Task.isCancelled && runningState && roomPollerGenerations[roomID] == generation else { break }

            let roomChildren = children.filter { $0.roomID == roomID }
            let replacementPendingForRoom = inFlightReplacements.values.contains { $0.roomID == roomID }
            if roomChildren.isEmpty {
                if replacementPendingForRoom {
                    _ = try? await Task.sleep(for: .milliseconds(20))
                    continue
                }
                break
            }

            var chosen: ChildEntry?
            var anyRunningOrPending = !startCompleted || replacementPendingForRoom
            for entry in roomChildren {
                let snap = await entry.watcher.snapshot(includeWorkers: false)
                if snap.running && !snap.loginExpired {
                    anyRunningOrPending = true
                    if chosen == nil { chosen = entry }
                } else if !snap.loginExpired && chosen == nil {
                    chosen = entry
                }
            }
            guard !stopRequested && !Task.isCancelled && runningState && roomPollerGenerations[roomID] == generation else { break }
            let stillReplacingForRoom = inFlightReplacements.values.contains { $0.roomID == roomID }
            if startCompleted && !anyRunningOrPending && !stillReplacingForRoom {
                break
            }
            if !anyRunningOrPending && stillReplacingForRoom {
                _ = try? await Task.sleep(for: .milliseconds(20))
                continue
            }

            guard let activeEntry = chosen ?? roomChildren.first else { break }
            if client == nil || clientOwnerAccountID != activeEntry.accountID {
                if let old = client {
                    await old.close()
                }
                client = clientFactory?(activeEntry.cookie, false) ?? LiveBilibiliClient(cookieHeader: activeEntry.cookie)
                clientOwnerAccountID = activeEntry.accountID
            }

            if let activeClient = client {
                do {
                    let roomInfo = try await activeClient.getRoomInfo(roomID: roomID)
                    guard !stopRequested && !Task.isCancelled && runningState && roomPollerGenerations[roomID] == generation else { break }
                    let previousRoom = latestRoomByID[roomID]?.room
                    let checkedAt = Date()
                    if roomInfo.roomID > 0 || latestRoomByID[roomID] == nil {
                        latestRoomByID[roomID] = (roomInfo, checkedAt)
                    } else if let existing = latestRoomByID[roomID] {
                        latestRoomByID[roomID] = (existing.room, checkedAt)
                    }
                    let targets = children.filter { $0.roomID == roomID }
                    let transitionedToLive = (previousRoom?.roomID ?? 0) > 0
                        && (previousRoom?.isLive == false)
                        && roomInfo.roomID > 0
                        && roomInfo.isLive
                    for target in targets {
                        await target.watcher.receiveSharedRoomInfo(roomInfo, checkedAt: checkedAt)
                    }
                    if transitionedToLive, !targets.isEmpty {
                        let totalRoutes = targets.reduce(0) { $0 + $1.watchThreads }
                        let distinctThreads = Set(targets.map(\.watchThreads))
                        let message: String
                        if targets.count > 1, distinctThreads.count == 1, let per = distinctThreads.first {
                            message = "直播间已开播，已为 \(targets.count) 个账号自动启动挂宝（每号 \(per) 路，共 \(totalRoutes) 路）"
                        } else if targets.count > 1 {
                            message = "直播间已开播，已为 \(targets.count) 个账号自动启动挂宝（共 \(totalRoutes) 路）"
                        } else {
                            message = "直播间已开播，已自动启动挂宝（\(totalRoutes) 路并发）"
                        }
                        coordinatorEvents.append(AccountLogEvent(
                            accountID: 0,
                            accountName: "系统",
                            event: WatchLogEvent(category: "挂宝", message: message, notify: true)
                        ))
                    }
                } catch {
                    if error is CancellationError || stopRequested || Task.isCancelled { break }
                    if !networkOffline {
                        coordinatorEvents.append(AccountLogEvent(
                            accountID: activeEntry.accountID,
                            accountName: activeEntry.accountName,
                            event: WatchLogEvent(category: "挂宝", message: "直播间状态更新失败：\(friendlyError(error))")
                        ))
                    }
                }
            }

            if networkOffline { continue }
            let interval = TimeInterval(children.filter { $0.roomID == roomID }.map(\.checkInterval).min() ?? 10)
            guard await interruptiblePollerSleep(interval) else { break }
        }

        if let c = client {
            await c.close()
            client = nil
        }
    }

    private func interruptiblePollerSleep(_ seconds: TimeInterval) async -> Bool {
        guard !stopRequested && !Task.isCancelled && runningState else { return false }
        let id = UUID()
        let sleeper = Task { [sleepFn] in
            try await sleepFn(seconds)
        }
        pollerSleepTasks[id] = sleeper
        defer { pollerSleepTasks.removeValue(forKey: id) }
        do {
            try await withTaskCancellationHandler {
                try await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
            return !stopRequested && !Task.isCancelled && runningState
        } catch {
            return !stopRequested && !Task.isCancelled && runningState
        }
    }

    private func waitWhileNetworkOffline() async {
        while networkOffline && !stopRequested && !Task.isCancelled && runningState {
            let id = UUID()
            let waiter = Task<Void, Never> {
                _ = try? await Task.sleep(for: .seconds(3600))
            }
            offlineWaitTasks[id] = waiter
            await withTaskCancellationHandler {
                await waiter.value
            } onCancel: {
                waiter.cancel()
            }
            offlineWaitTasks.removeValue(forKey: id)
        }
    }

    private func cancelAllPollerSleeps() {
        for task in pollerSleepTasks.values {
            task.cancel()
        }
        pollerSleepTasks.removeAll()
    }

    private func cancelAllOfflineWaits() {
        for task in offlineWaitTasks.values {
            task.cancel()
        }
        offlineWaitTasks.removeAll()
    }

    // MARK: - Helpers

    private func containsAccount(_ accountID: Int64) -> Bool {
        children.contains { $0.accountID == accountID }
    }

    private func friendlyError(_ error: Error) -> String {
        LiveWatcher.friendlyError(error)
    }

    private func computeNetworkBadge(
        activeSnapshots: [AccountWatchSnapshot],
        expiredCount: Int,
        accepted: Int,
        waitingCount: Int,
        failedCount: Int,
        rates: [Double],
        averageRate: Double?,
        rateRange: ClosedRange<Double>?,
        isWaitingForLive: Bool,
        networkOffline: Bool
    ) -> String {
        if networkOffline {
            return "网络已断开"
        }
        guard !activeSnapshots.isEmpty else {
            return expiredCount > 0 ? "登录已过期" : "准备中"
        }
        if accepted == 0 {
            if isWaitingForLive || waitingCount > 0 { return "等待开播" }
            if failedCount > 0 { return "连接异常" }
            return "连接中"
        }
        if failedCount > 0 {
            return "部分异常"
        }
        guard let avg = averageRate, let range = rateRange else {
            return "统计速度中"
        }
        if avg <= 0 { return "运行中" }
        if rates.count == 1 || (range.upperBound - range.lowerBound) < 0.05 {
            return String(format: "约 %.1fx", avg)
        }
        return String(format: "约 %.1f–%.1fx", range.lowerBound, range.upperBound)
    }

    private func computeSummary(
        activeSnapshots: [AccountWatchSnapshot],
        expiredCount: Int,
        accepted: Int,
        totalConfiguredRoutes: Int,
        perAccountConfiguredRoutes: Int?,
        rates: [Double],
        sessionAverageRate: Double?,
        startingCount: Int,
        reconnectingCount: Int,
        retryingCount: Int,
        waitingCount: Int,
        failedCount: Int,
        isWaitingForLive: Bool,
        networkOffline: Bool
    ) -> String {
        if networkOffline {
            return "网络已断开，等待恢复后自动重连"
        }
        if activeSnapshots.isEmpty {
            return expiredCount > 0 ? "\(expiredCount) 个账号登录已过期" : "0 / 0 路在线"
        }
        if activeSnapshots.count == 1 && expiredCount == 0, let single = activeSnapshots.first {
            return single.summaryText
        }

        if isWaitingForLive && accepted == 0 && failedCount == 0 {
            let waitingRoutes = waitingCount > 0 ? waitingCount : totalConfiguredRoutes
            var waitingParts: [String]
            if let perAccount = perAccountConfiguredRoutes, activeSnapshots.count > 1 {
                waitingParts = ["等待开播 · \(activeSnapshots.count) 个账号就绪（每号 \(perAccount) 路 · 共 \(waitingRoutes) 路等待开播）"]
            } else {
                waitingParts = ["等待开播 · \(activeSnapshots.count) 个账号就绪 · 共 \(waitingRoutes) 路等待开播"]
            }
            if expiredCount > 0 { waitingParts.append("\(expiredCount) 个需重登") }
            return waitingParts.joined(separator: " · ")
        }

        let header: String
        if let perAccount = perAccountConfiguredRoutes, activeSnapshots.count > 1 {
            header = "\(activeSnapshots.count) 个账号（每号 \(perAccount) 路 · 共 \(accepted)/\(totalConfiguredRoutes) 路在线）"
        } else {
            header = "\(activeSnapshots.count) 个账号 · 共 \(accepted)/\(totalConfiguredRoutes) 路在线"
        }

        var parts = [header]
        if !rates.isEmpty {
            let minR = rates.min()!, maxR = rates.max()!
            let avg = rates.reduce(0, +) / Double(rates.count)
            if avg <= 0 && maxR <= 0 {
                parts.append("暂未检测到新增时长")
            } else if rates.count == 1 || maxR - minR < 0.05 {
                parts.append(String(format: "约 %.1fx", avg))
            } else {
                parts.append(String(format: "约 %.1f–%.1fx", minR, maxR))
            }
        } else {
            parts.append("正在统计速度")
        }
        if let sessionAvg = sessionAverageRate, sessionAvg > 0 {
            parts.append(String(format: "本轮均 %.1fx", sessionAvg))
        }
        if startingCount > 0 { parts.append("\(startingCount) 路连接中") }
        let combinedReconnect = reconnectingCount + retryingCount
        if combinedReconnect > 0 { parts.append("\(combinedReconnect) 路重连中") }
        if waitingCount > 0 { parts.append("\(waitingCount) 路等待开播") }
        if failedCount > 0 { parts.append("\(failedCount) 路异常") }
        if expiredCount > 0 { parts.append("\(expiredCount) 个需重登") }
        return parts.joined(separator: " · ")
    }
}

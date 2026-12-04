import Foundation

public struct MultiAccountWatchSnapshot: Sendable, Equatable {
    public let running: Bool
    public let accounts: [AccountWatchSnapshot]
    public let allWorkers: [WatchWorkerStatus]
    public let totalAccepted: Int
    public let totalConfiguredRoutes: Int
    public let totalHeartbeats: Int
    public let combinedServerCreditRate: Double?
    public let maxLocalElapsedMinutes: Double
    public let summaryText: String
    public let networkBadgeText: String
    public let anyTaskMonitorDegraded: Bool
    public let startedAt: Date?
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
    private var children: [(accountID: Int64, accountName: String, watchThreads: Int, watcher: LiveWatcher)] = []
    private let claimStaggerSeconds: TimeInterval
    private let sleepFn: LiveWatcher.Sleeper
    private var stopRequested = false
    private var runningState = false
    private var startCompleted = false
    private var startTask: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?
    private var coordinatorEvents: [AccountLogEvent] = []
    private var totalTargetRoutes = 0

    /// `staggerSeconds` is the interval between accounts in a batch claim.
    public init(
        optionsList: [WatchOptions],
        staggerSeconds: TimeInterval = 2.0,
        timing: WatchTimingConfig = .standard,
        clientFactory: @escaping LiveWatcher.ClientFactory = { cookie, _ in LiveBilibiliClient(cookieHeader: cookie) },
        sleep: @escaping LiveWatcher.Sleeper = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.claimStaggerSeconds = staggerSeconds
        self.sleepFn = sleep

        let connectionStartPacer = ConnectionStartPacer(
            interval: timing.watchStartInterval, now: timing.clockOffsetNow, sleep: sleep
        )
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
            let watcher = LiveWatcher(options: opt, timing: timing, clientFactory: clientFactory, sleep: sleep,
                                      connectionStartPacer: connectionStartPacer)
            children.append((opt.accountID, opt.accountName, opt.watchThreads, watcher))
            totalTargetRoutes += opt.watchThreads
        }
    }

    public var childCount: Int { children.count }

    public func start() {
        guard !runningState else { return }
        stopRequested = false
        runningState = true
        startCompleted = false
        startTask = Task { [weak self] in
            await self?.startAccounts()
        }
    }

    private func startAccounts() async {
        defer { startCompleted = true }
        for item in children {
            if stopRequested || Task.isCancelled { return }
            guard containsAccount(item.accountID) else { continue }
            await item.watcher.start()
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
        for item in children {
            await item.watcher.stop()
        }
        var allStopped = true
        for item in children {
            let ok = await item.watcher.waitForStop(timeout: 2.0)
            if !ok { allStopped = false }
        }
        await startTask?.value
        await claimTask?.value
        startTask = nil
        claimTask = nil
        return allStopped
    }

    /// Stop and detach a single account from the running session; returns `true` if other accounts remain active.
    public func stopAccount(_ accountID: Int64) async -> Bool {
        let removed = children.filter { $0.accountID == accountID }
        children.removeAll { $0.accountID == accountID }
        totalTargetRoutes = children.reduce(0) { sum, item in
            sum + max(item.watchThreads, 1)
        }
        for item in removed {
            await item.watcher.stop()
            _ = await item.watcher.waitForStop(timeout: 2.0)
            let residual = await item.watcher.drainEvents()
            for ev in residual {
                coordinatorEvents.append(AccountLogEvent(accountID: item.accountID, accountName: item.accountName, event: ev))
            }
        }
        if children.isEmpty {
            stopRequested = true
            runningState = false
            startTask?.cancel()
            claimTask?.cancel()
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

    public func awaitClaimForTest() async {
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

        let allWorkers = includeWorkers ? snapshots.flatMap(\.workers) : []
        let totalAccepted = snapshots.reduce(0) { $0 + $1.acceptedCount }
        let totalHeartbeats = snapshots.reduce(0) { $0 + $1.heartbeatCount }
        let rates = snapshots.compactMap(\.serverCreditRate)
        let combinedRate = rates.isEmpty ? nil : rates.reduce(0, +)
        let maxElapsed = snapshots.map(\.localElapsedMinutes).max() ?? 0
        let startedAt = snapshots.compactMap(\.startedAt).min()
        let anyDegraded = snapshots.contains(where: \.taskMonitorDegraded)

        let anyChildRunning = snapshots.contains(where: \.running)
        let effectiveRunning: Bool
        if stopRequested || !runningState || children.isEmpty {
            effectiveRunning = false
        } else if startCompleted && !anyChildRunning {
            runningState = false
            effectiveRunning = false
        } else {
            effectiveRunning = true
        }

        let badge = computeNetworkBadge(
            snapshots: snapshots,
            workers: allWorkers,
            accepted: totalAccepted,
            combinedRate: combinedRate
        )
        let summary = computeSummary(
            snapshots: snapshots,
            workers: allWorkers,
            accepted: totalAccepted,
            rates: rates
        )

        return MultiAccountWatchSnapshot(
            running: effectiveRunning,
            accounts: snapshots,
            allWorkers: allWorkers,
            totalAccepted: totalAccepted,
            totalConfiguredRoutes: max(totalTargetRoutes, snapshots.reduce(0) { $0 + $1.configuredThreads }),
            totalHeartbeats: totalHeartbeats,
            combinedServerCreditRate: combinedRate,
            maxLocalElapsedMinutes: maxElapsed,
            summaryText: summary,
            networkBadgeText: badge,
            anyTaskMonitorDegraded: anyDegraded,
            startedAt: startedAt
        )
    }

    private func isStopRequested() -> Bool { stopRequested }
    private func markStartCompleted() { startCompleted = true }
    private func containsAccount(_ accountID: Int64) -> Bool {
        children.contains { $0.accountID == accountID }
    }
    private func clearClaimTask() { claimTask = nil }

    private func computeNetworkBadge(
        snapshots: [AccountWatchSnapshot],
        workers: [WatchWorkerStatus],
        accepted: Int,
        combinedRate: Double?
    ) -> String {
        guard !snapshots.isEmpty else { return "准备中" }
        if accepted == 0 {
            if !workers.isEmpty {
                let states = Set(workers.map(\.state))
                if states.contains(.waitingLive) { return "等待开播" }
                if states.contains(.temporaryFailure) { return "连接异常" }
            } else {
                if snapshots.contains(where: { $0.summaryText.contains("等待开播") }) { return "等待开播" }
                if snapshots.contains(where: { $0.summaryText.contains("异常") }) { return "连接异常" }
            }
            return "连接中"
        }
        if !workers.isEmpty, workers.contains(where: { $0.state == .temporaryFailure }) {
            return "部分异常"
        }
        if workers.isEmpty && snapshots.contains(where: { $0.summaryText.contains("异常") }) {
            return "部分异常"
        }
        guard let rate = combinedRate else { return "统计速度中" }
        if rate <= 0 { return "运行中" }
        return String(format: "约 %.1fx", rate)
    }

    private func computeSummary(
        snapshots: [AccountWatchSnapshot],
        workers: [WatchWorkerStatus],
        accepted: Int,
        rates: [Double]
    ) -> String {
        if snapshots.count == 1, let single = snapshots.first {
            return single.summaryText
        }
        let total = max(totalTargetRoutes, snapshots.reduce(0) { $0 + $1.configuredThreads })
        let starting = workers.filter { $0.state == .starting || $0.state == .watching }.count
        let reconnecting = workers.filter { $0.state == .reconnecting || $0.state == .retrying }.count
        let failed = workers.filter { $0.state == .temporaryFailure }.count
        let waiting = workers.filter { $0.state == .waitingLive }.count

        var parts = ["\(snapshots.count) 个账号 · \(accepted) / \(total) 路在线"]
        if !rates.isEmpty {
            let minR = rates.min()!, maxR = rates.max()!
            if rates.count == 1 || maxR - minR < 0.05 {
                let avg = rates.reduce(0, +) / Double(rates.count)
                parts.append(String(format: "约 %.1fx", avg))
            } else {
                parts.append(String(format: "约 %.1f–%.1fx", minR, maxR))
            }
        } else {
            parts.append("正在统计速度")
        }
        if starting > 0 { parts.append("\(starting) 路连接中") }
        if reconnecting > 0 { parts.append("\(reconnecting) 路重连中") }
        if waiting > 0 { parts.append("\(waiting) 路等待开播") }
        if failed > 0 { parts.append("\(failed) 路异常") }
        return parts.joined(separator: " · ")
    }
}

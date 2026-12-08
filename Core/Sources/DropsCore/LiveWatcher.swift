import Foundation
import os

public enum AutoClaimPolicy: String, Codable, Sendable, Equatable, CaseIterable {
    case immediate
    case whenAllCompleted
}

public struct WatchOptions: Sendable, Equatable {
    public static let maxWatchThreads = 1000

    public let accountID: Int64
    public let accountName: String
    public let cookie: String
    public let roomID: String
    public let activityURL: URL?
    public let checkInterval: Int
    public var autoClaim: Bool
    public let manualTaskIDs: [String]
    public let watchThreads: Int
    public let manualStageLabel: String?
    public var autoClaimPolicy: AutoClaimPolicy

    public init(
        accountID: Int64,
        accountName: String,
        cookie: String,
        roomID: String,
        activityURL: URL? = nil,
        checkInterval: Int = 10,
        autoClaim: Bool = true,
        manualTaskIDs: [String] = [],
        watchThreads: Int = 1,
        manualStageLabel: String? = nil,
        autoClaimPolicy: AutoClaimPolicy = .whenAllCompleted
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.cookie = cookie
        self.roomID = roomID
        self.activityURL = activityURL
        self.checkInterval = min(max(checkInterval, 10), 600)
        self.autoClaim = autoClaim
        self.manualTaskIDs = manualTaskIDs
        self.watchThreads = min(max(watchThreads, 1), Self.maxWatchThreads)
        self.manualStageLabel = manualStageLabel
        self.autoClaimPolicy = autoClaimPolicy
    }
}

public enum WatchWorkerState: String, Sendable, Equatable {
    case starting = "连接中"
    case watching = "进入中"
    case normal = "在线"
    case reconnecting = "重连中"
    case retrying = "重试中"
    case waitingLive = "未开播"
    case temporaryFailure = "异常"
}

public struct WatchWorkerStatus: Sendable, Equatable, Identifiable {
    public let id: String
    public let accountID: Int64
    public let accountName: String
    public let workerID: Int
    public let state: WatchWorkerState
    public let interval: Int?
    public let message: String

    public init(
        accountID: Int64,
        accountName: String,
        workerID: Int,
        state: WatchWorkerState,
        interval: Int? = nil,
        message: String = ""
    ) {
        self.id = "\(accountID)-\(workerID)"
        self.accountID = accountID
        self.accountName = accountName
        self.workerID = workerID
        self.state = state
        self.interval = interval
        self.message = message
    }
}

public struct WatchLogEvent: Sendable, Equatable {
    public let category: String
    public let message: String
    public let level: String
    public let notify: Bool

    public init(category: String, message: String, level: String = "info", notify: Bool = false) {
        self.category = category
        self.message = message
        self.level = level
        self.notify = notify
    }
}

public struct AccountWatchSnapshot: Sendable, Equatable {
    public let accountID: Int64
    public let accountName: String
    public let running: Bool
    public let room: RoomInfo?
    public let workers: [WatchWorkerStatus]
    public let configuredThreads: Int
    public let acceptedCount: Int
    public let startingCount: Int
    public let reconnectingCount: Int
    public let retryingCount: Int
    public let waitingCount: Int
    public let failedCount: Int
    public let heartbeatCount: Int
    public let startedAt: Date?
    public let localElapsedMinutes: Double
    public let serverCreditRate: Double?
    public let sessionAverageCreditRate: Double?
    public let sessionGainedMinutes: Double
    public let activeWatchMinutes: Double
    public let summaryText: String
    public let allTasks: [ActivityTaskNode]
    public let focusedGroup: FocusedTaskGroup?
    public let lastTaskSync: Date?
    public let taskMonitorDegraded: Bool
    public let claiming: Bool
    public let lastClaimSummary: String?
    public let loginExpired: Bool
    public let issue: String?
    public let isWaitingForLive: Bool
    public let lastRoomCheckAt: Date?
    public let networkOffline: Bool

    public init(
        accountID: Int64,
        accountName: String,
        running: Bool,
        room: RoomInfo?,
        workers: [WatchWorkerStatus],
        configuredThreads: Int,
        acceptedCount: Int,
        startingCount: Int = 0,
        reconnectingCount: Int = 0,
        retryingCount: Int = 0,
        waitingCount: Int = 0,
        failedCount: Int = 0,
        heartbeatCount: Int,
        startedAt: Date?,
        localElapsedMinutes: Double,
        serverCreditRate: Double?,
        sessionAverageCreditRate: Double? = nil,
        sessionGainedMinutes: Double = 0,
        activeWatchMinutes: Double = 0,
        summaryText: String,
        allTasks: [ActivityTaskNode],
        focusedGroup: FocusedTaskGroup?,
        lastTaskSync: Date?,
        taskMonitorDegraded: Bool,
        claiming: Bool,
        lastClaimSummary: String?,
        loginExpired: Bool,
        issue: String?,
        isWaitingForLive: Bool = false,
        lastRoomCheckAt: Date? = nil,
        networkOffline: Bool = false
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.running = running
        self.room = room
        self.workers = workers
        self.configuredThreads = configuredThreads
        self.acceptedCount = acceptedCount
        self.startingCount = startingCount
        self.reconnectingCount = reconnectingCount
        self.retryingCount = retryingCount
        self.waitingCount = waitingCount
        self.failedCount = failedCount
        self.heartbeatCount = heartbeatCount
        self.startedAt = startedAt
        self.localElapsedMinutes = localElapsedMinutes
        self.serverCreditRate = serverCreditRate
        self.sessionAverageCreditRate = sessionAverageCreditRate
        self.sessionGainedMinutes = sessionGainedMinutes
        self.activeWatchMinutes = activeWatchMinutes
        self.summaryText = summaryText
        self.allTasks = allTasks
        self.focusedGroup = focusedGroup
        self.lastTaskSync = lastTaskSync
        self.taskMonitorDegraded = taskMonitorDegraded
        self.claiming = claiming
        self.lastClaimSummary = lastClaimSummary
        self.loginExpired = loginExpired
        self.issue = issue
        self.isWaitingForLive = isWaitingForLive
        self.lastRoomCheckAt = lastRoomCheckAt
        self.networkOffline = networkOffline
    }
}

public struct WatchTimingConfig: Sendable {
    public let watchStartInterval: TimeInterval
    public let reconnectBackoff: TimeInterval
    public let waitingLiveRetry: TimeInterval
    public let claimSubmitDelay: TimeInterval
    public let claimRateLimitDelay: TimeInterval
    public let discoverySuccessTTL: TimeInterval
    public let discoveryRetryTTL: TimeInterval
    public let serverRateWindow: TimeInterval
    public let taskMonitorFailureThreshold: Int
    public let clockOffsetNow: @Sendable () -> TimeInterval
    public let autoClaimFailureBackoffs: [TimeInterval]
    public let autoClaimMaxDailyAttempts: Int

    public init(
        watchStartInterval: TimeInterval = 1.0 / 3.0,
        reconnectBackoff: TimeInterval = 8.0,
        waitingLiveRetry: TimeInterval = 30.0,
        claimSubmitDelay: TimeInterval = 3.0,
        claimRateLimitDelay: TimeInterval = 12.0,
        discoverySuccessTTL: TimeInterval = 300.0,
        discoveryRetryTTL: TimeInterval = 60.0,
        serverRateWindow: TimeInterval = 180.0,
        taskMonitorFailureThreshold: Int = 2,
        clockOffsetNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        autoClaimFailureBackoffs: [TimeInterval] = [60.0, 300.0, 1800.0],
        autoClaimMaxDailyAttempts: Int = 5
    ) {
        self.watchStartInterval = watchStartInterval
        self.reconnectBackoff = reconnectBackoff
        self.waitingLiveRetry = waitingLiveRetry
        self.claimSubmitDelay = claimSubmitDelay
        self.claimRateLimitDelay = claimRateLimitDelay
        self.discoverySuccessTTL = discoverySuccessTTL
        self.discoveryRetryTTL = discoveryRetryTTL
        self.serverRateWindow = serverRateWindow
        self.taskMonitorFailureThreshold = taskMonitorFailureThreshold
        self.clockOffsetNow = clockOffsetNow
        self.autoClaimFailureBackoffs = autoClaimFailureBackoffs
        self.autoClaimMaxDailyAttempts = autoClaimMaxDailyAttempts
    }

    public static let standard = WatchTimingConfig()
}

private struct HeartbeatSessionState: Sendable {
    var interval: Int
    var ets: Int
    var secretKey: String
    var secretRule: [Int]
    var sequence: Int
}

private struct RoomOfflineSignal: Error, Sendable {
    let room: RoomInfo
}

private struct AutoClaimFailureState: Sendable {
    var failureCount: Int
    var backoffUntil: TimeInterval
    var notifiedFailure: Bool
}

private final class TimeoutRaceBox: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<Bool, Never>?
        var resolved = false
        var pendingResult: Bool?
        var waiterTask: Task<Void, Never>?
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    func install(
        continuation: CheckedContinuation<Bool, Never>,
        waiter: Task<Void, Never>,
        timeout: Task<Void, Never>
    ) {
        let immediate: (CheckedContinuation<Bool, Never>, Bool)? = lock.withLock { state in
            state.waiterTask = waiter
            state.timeoutTask = timeout
            if state.resolved, let result = state.pendingResult {
                state.pendingResult = nil
                state.waiterTask = nil
                state.timeoutTask = nil
                return (continuation, result)
            }
            state.continuation = continuation
            return nil
        }
        if let (cont, result) = immediate {
            waiter.cancel()
            timeout.cancel()
            cont.resume(returning: result)
        }
    }

    func resolve(_ result: Bool) {
        let action: (CheckedContinuation<Bool, Never>?, Task<Void, Never>?, Task<Void, Never>?) = lock.withLock { state in
            guard !state.resolved else { return (nil, nil, nil) }
            state.resolved = true
            let cont = state.continuation
            state.continuation = nil
            if cont == nil {
                state.pendingResult = result
            }
            let w = state.waiterTask
            let t = state.timeoutTask
            state.waiterTask = nil
            state.timeoutTask = nil
            return (cont, w, t)
        }
        action.1?.cancel()
        action.2?.cancel()
        action.0?.resume(returning: result)
    }
}

/// Multi-threaded headless watch guard + decoupled task monitor + serialized batch claimer for one Bilibili account.
public actor LiveWatcher {
    public typealias ClientFactory = @Sendable (_ cookie: String, _ isWatchRoute: Bool) -> any BilibiliWatchClient
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    private var options: WatchOptions
    public var configuredThreads: Int { options.watchThreads }
    private let timing: WatchTimingConfig
    private let sessionPool: BilibiliSessionPool?
    private let clientFactory: ClientFactory
    private let sleepFn: Sleeper
    private let connectionStartPacer: ConnectionStartPacer
    private let usesExternalRoomFeed: Bool

    private var runningState = false
    private var stopRequested = false
    private var loginExpired = false
    private var loginVerified = false
    private var hasAnnouncedInitialStart = false
    private var isWaitingForLive = false
    private var watchWorkersActive = false
    private var networkOffline = false
    private var lastAppliedNetworkEpoch: UInt64?
    private var wakeEpoch: UInt64 = 0
    private var sessionGeneration: UInt64 = 0
    private var workerGeneration: UInt64 = 0
    private var room: RoomInfo?
    private var lastRoomCheckAt: Date?
    private var pendingSharedRoom: (room: RoomInfo, checkedAt: Date)?
    private var lastUpID: Int64?

    private var mainTask: Task<Void, Never>?
    private var watchTasks: [Task<Void, Never>] = []
    private var taskMonitorTask: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?
    private var stoppingTasks: [Task<Void, Never>] = []
    private var activeSleepTasks: [UUID: Task<Void, any Error>] = [:]
    private var offlineWaitTasks: [UUID: Task<Void, Never>] = [:]
    private var externalFeedParkTask: Task<Void, Never>?

    var activeWatchTaskCount: Int { watchTasks.count }

    private var workerStatuses: [Int: WatchWorkerStatus] = [:]
    private var heartbeatCount = 0
    private var startedAt: Date?
    private var stoppedAt: Date?

    // Activity & task state
    private var activityTrackingIDs: [String] = []
    private var activityClaimTaskIDs = Set<String>()
    private var activityMetaByID: [String: ActivityTaskNode] = [:]
    private var nextDiscoveryAt: TimeInterval = 0
    private var bilibiliTimeOffset: TimeInterval?
    private var allTasks: [ActivityTaskNode] = []
    private var focusedGroup: FocusedTaskGroup?
    private var lastTaskSync: Date?
    private var progressDay: Date?
    private var lastTaskSummarySignature: String = ""
    private var lastProgressSignature: String = ""

    // Server credit rate (rolling window) & session-wide average (active watch time only)
    private var serverProgressSamples: [(time: TimeInterval, score: Double)] = []
    private var serverProgressMaxScore: Double?
    private var activeWatchSeconds: TimeInterval = 0
    private var activeWatchSegmentStartedAt: TimeInterval?
    private var sessionInitialScore: Double?
    private var sessionLatestScore: Double?
    private var sessionAnchorActiveSeconds: TimeInterval = 0
    private var sessionLastSampleActiveSeconds: TimeInterval = 0

    // Task monitor health & degradation
    private var taskMonitorFailures = 0
    private var taskMonitorDegraded = false
    private var lastActivityProgressAvailable = false
    private var lastGenericProgressAvailable = false

    // Claiming state
    private static let generalClaimBackoffKey = "__general__"
    private var claimedMarkers = Set<String>()
    private var claimableTaskIDs = Set<String>()
    private var claimableIsActivity = Set<String>()
    private var completedUnreceivedTaskIDs = Set<String>()
    private var claimableGeneral = false
    private var generalClaimSuppressed = false
    private var autoClaimHasPendingTasks: Bool?
    private var autoClaimWaitNoticeShown = false
    private var autoClaimFailures: [String: AutoClaimFailureState] = [:]
    private var lastClaimSummary: String?
    private var issue: String?

    private var lastRoomLogKey = ""
    private var events: [WatchLogEvent] = []

    public init(
        options: WatchOptions,
        timing: WatchTimingConfig = .standard,
        clientFactory: ClientFactory? = nil,
        sleep: @escaping Sleeper = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.init(
            options: options,
            timing: timing,
            clientFactory: clientFactory,
            sleep: sleep,
            connectionStartPacer: ConnectionStartPacer(interval: timing.watchStartInterval, now: timing.clockOffsetNow, sleep: sleep),
            usesExternalRoomFeed: false
        )
    }

    init(
        options: WatchOptions,
        timing: WatchTimingConfig,
        clientFactory: ClientFactory?,
        sleep: @escaping Sleeper,
        connectionStartPacer: ConnectionStartPacer,
        usesExternalRoomFeed: Bool = false
    ) {
        self.options = options
        self.timing = timing
        if let clientFactory {
            self.sessionPool = nil
            self.clientFactory = clientFactory
        } else {
            let pool = BilibiliSessionPool()
            self.sessionPool = pool
            self.clientFactory = { cookie, isRoute in
                pool.makeClient(cookieHeader: cookie, isWatchRoute: isRoute)
            }
        }
        self.sleepFn = sleep
        self.connectionStartPacer = connectionStartPacer
        self.usesExternalRoomFeed = usesExternalRoomFeed
    }

    public func start() {
        guard !runningState else {
            emit("挂宝", "已经在运行中")
            return
        }
        stopRequested = false
        runningState = true
        loginExpired = false
        loginVerified = false
        hasAnnouncedInitialStart = false
        isWaitingForLive = false
        watchWorkersActive = false
        lastRoomCheckAt = nil
        pendingSharedRoom = nil
        sessionGeneration &+= 1
        let generation = sessionGeneration
        workerGeneration &+= 1
        wakeEpoch &+= 1
        autoClaimFailures.removeAll()
        issue = nil
        heartbeatCount = 0
        startedAt = nil
        stoppedAt = nil
        serverProgressSamples = []
        serverProgressMaxScore = nil
        activeWatchSeconds = 0
        activeWatchSegmentStartedAt = nil
        sessionInitialScore = nil
        sessionLatestScore = nil
        sessionAnchorActiveSeconds = 0
        sessionLastSampleActiveSeconds = 0
        taskMonitorFailures = 0
        taskMonitorDegraded = false
        watchTasks = []
        let initialState: WatchWorkerState = networkOffline ? .reconnecting : .starting
        let initialMessage = networkOffline ? "网络已断开，等待恢复后自动重连" : ""
        workerStatuses = Dictionary(uniqueKeysWithValues: (1...options.watchThreads).map { id in
            (id, WatchWorkerStatus(accountID: options.accountID, accountName: options.accountName, workerID: id, state: initialState, message: initialMessage))
        })

        mainTask = Task { [weak self] in
            guard let self else { return }
            await self.runGuardLoop(generation: generation)
        }
    }

    public func stop() {
        stopRequested = true
        sessionGeneration &+= 1
        let staleWorkerGen = workerGeneration
        workerGeneration &+= 1
        isWaitingForLive = false
        watchWorkersActive = false
        loginVerified = false
        pendingSharedRoom = nil
        if startedAt != nil && stoppedAt == nil {
            stoppedAt = Date()
        }
        pauseActiveWatchClock()
        externalFeedParkTask?.cancel()
        externalFeedParkTask = nil
        cancelAllActiveSleeps()
        cancelAllOfflineWaits()
        Task { [connectionStartPacer, accountID = options.accountID] in
            await connectionStartPacer.cancelAll(accountID: accountID, upToGeneration: staleWorkerGen)
        }
        stoppingTasks += [mainTask, taskMonitorTask].compactMap { $0 } + watchTasks
        mainTask?.cancel()
        mainTask = nil
        for task in watchTasks { task.cancel() }
        watchTasks.removeAll()
        taskMonitorTask?.cancel()
        taskMonitorTask = nil
        claimTask?.cancel()
        sessionPool?.invalidateRouteSessions()
        runningState = false
        emit("挂宝", "正在停止挂宝")
    }

    public func waitForStop(timeout: TimeInterval = 2.0) async -> Bool {
        let drainedStopping = stoppingTasks
        stoppingTasks.removeAll()
        let tasksToWait = drainedStopping + [mainTask, taskMonitorTask, claimTask].compactMap { $0 } + watchTasks
        guard !tasksToWait.isEmpty else { return !runningState }
        let clampedSeconds = max(0.01, min(timeout, 3600.0))
        let timeoutNs = UInt64(clampedSeconds * 1_000_000_000)
        let race = TimeoutRaceBox()
        let completed = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let waiter = Task {
                    for t in tasksToWait {
                        await t.value
                    }
                    race.resolve(true)
                }
                let timer = Task {
                    try? await Task.sleep(nanoseconds: timeoutNs)
                    race.resolve(false)
                }
                race.install(continuation: continuation, waiter: waiter, timeout: timer)
            }
        } onCancel: {
            race.resolve(false)
        }
        if !completed && !drainedStopping.isEmpty {
            stoppingTasks.append(contentsOf: drainedStopping)
            if stoppingTasks.count > 2000 {
                stoppingTasks.removeFirst(stoppingTasks.count - 2000)
            }
        }
        return completed && !runningState
    }

    private var shouldDeferAutoClaimForPendingTasks: Bool {
        options.autoClaimPolicy == .whenAllCompleted && autoClaimHasPendingTasks == true
    }

    public func setAutoClaim(_ enabled: Bool) {
        let previous = options.autoClaim
        options.autoClaim = enabled
        guard previous != enabled else { return }
        if !enabled {
            autoClaimWaitNoticeShown = false
            emit("领奖", "自动领取已关闭；已完成奖励将等待手动领取")
            return
        }
        let hasClaimable = hasAutoClaimEligibleTasks()
        if shouldDeferAutoClaimForPendingTasks {
            autoClaimWaitNoticeShown = true
            emit("领奖", "自动领取已开启：将等待当前所有观看任务完成后统一领取")
            return
        }
        autoClaimWaitNoticeShown = false
        if options.autoClaimPolicy == .immediate {
            emit("领奖", "自动领取已开启：有可领奖励时将立即自动领取")
        } else {
            emit("领奖", "自动领取已开启：检测到全部任务完成后会自动领取")
        }
        if hasClaimable && runningState && !networkOffline && !loginExpired {
            startAutoClaimIfNeeded()
        }
    }

    public func setAutoClaimPolicy(_ policy: AutoClaimPolicy) {
        let previous = options.autoClaimPolicy
        options.autoClaimPolicy = policy
        guard previous != policy else { return }
        switch policy {
        case .immediate:
            autoClaimWaitNoticeShown = false
            emit("领奖", "自动领取策略已切换为：达标即领")
            let hasClaimable = hasAutoClaimEligibleTasks()
            if options.autoClaim && hasClaimable && runningState && !networkOffline && !loginExpired {
                startAutoClaimIfNeeded()
            }
        case .whenAllCompleted:
            emit("领奖", "自动领取策略已切换为：全部完成后统一领取")
        }
    }

    public func receiveSharedRoomInfo(_ roomInfo: RoomInfo, checkedAt: Date = Date()) {
        guard runningState && !stopRequested && !loginExpired else { return }
        lastRoomCheckAt = checkedAt
        if !loginVerified {
            if let existing = pendingSharedRoom, existing.room.roomID > 0 && roomInfo.roomID <= 0 {
                pendingSharedRoom = (existing.room, checkedAt)
            } else {
                pendingSharedRoom = (roomInfo, checkedAt)
            }
            return
        }
        applyRoomInfo(roomInfo, checkedAt: checkedAt)
    }

    public func setNetworkAvailable(_ available: Bool, epoch: UInt64? = nil) async {
        applyNetworkAvailable(available, epoch: epoch, emitLog: true)
    }

    func setNetworkAvailable(_ available: Bool, epoch: UInt64? = nil, emitLog: Bool) {
        applyNetworkAvailable(available, epoch: epoch, emitLog: emitLog)
    }

    private func applyNetworkAvailable(_ available: Bool, epoch: UInt64?, emitLog: Bool) {
        if let epoch {
            if let last = lastAppliedNetworkEpoch, epoch <= last {
                return
            }
            lastAppliedNetworkEpoch = epoch
        }
        let offline = !available
        guard networkOffline != offline else { return }
        networkOffline = offline
        if offline {
            pauseActiveWatchClock()
            cancelAllActiveSleeps()
            if runningState && !stopRequested && !loginExpired && watchWorkersActive && !isWaitingForLive {
                for id in 1...options.watchThreads {
                    setWorkerStatus(id, .reconnecting, message: "网络已断开，等待恢复后自动重连")
                }
            }
            if emitLog && runningState {
                emit("网络", "网络已断开，已暂停请求与重连，等待网络恢复", level: "warning")
            }
        } else {
            wakeEpoch &+= 1
            cancelAllOfflineWaits()
            cancelAllActiveSleeps()
            if emitLog && runningState {
                emit("网络", "网络已恢复，正在重新检查直播间并恢复挂宝")
            }
        }
    }

    public func handleSystemWake() async {
        applySystemWake(emitLog: true)
    }

    func handleSystemWake(emitLog: Bool) {
        applySystemWake(emitLog: emitLog)
    }

    private func applySystemWake(emitLog: Bool) {
        guard runningState && !stopRequested && !loginExpired else { return }
        wakeEpoch &+= 1
        if emitLog {
            emit("网络", "检测到系统唤醒，正在重新同步直播间状态并恢复连接")
        }
        if !networkOffline {
            cancelAllActiveSleeps()
        }
    }

    public func claimCompletedTasks() {
        startClaimTask(.batch(manual: true), logIfRunning: true)
    }

    public func claimCompletedTasksAndWait() async {
        let task = startClaimTask(.batch(manual: true), logIfRunning: true) ?? claimTask
        await task?.value
    }

    public func claimSingleTask(taskID: String, isActivityTask: Bool? = nil) async {
        let task = startClaimTask(.single(id: taskID, isActivity: isActivityTask), logIfRunning: true)
        await task?.value
    }

    private func runSingleClaim(taskID: String, isActivityTask: Bool?) async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }

        var upID = lastUpID
        if upID == nil || upID == 0 {
            do {
                let info = try await client.getRoomInfo(roomID: options.roomID)
                if info.anchorUID > 0 {
                    room = info
                    upID = info.anchorUID
                    lastUpID = upID
                }
            } catch {
                if isLoginExpiredError(error) {
                    let msg = "领取失败：\(claimTaskLabel(taskID))：\(friendlyError(error))"
                    lastClaimSummary = msg
                    markLoginExpired(message: friendlyError(error))
                    return
                }
            }
        }
        guard !stopRequested, !loginExpired, !Task.isCancelled else { return }
        guard let upID, upID > 0 else {
            emit("领奖", "缺少主播 UID，暂时无法领取")
            return
        }

        if let isActivityTask {
            if isActivityTask {
                claimableIsActivity.insert(taskID)
            } else {
                claimableIsActivity.remove(taskID)
            }
        }

        let label = claimTaskLabel(taskID)
        do {
            let wasAlready = try await claimOneTask(client: client, upID: upID, taskID: taskID, label: label)
            let msg = wasAlready ? "已领取：\(label)（此前已领取）" : "已领取：\(label)"
            lastClaimSummary = msg
            emit("领奖", msg, notify: !wasAlready)
        } catch {
            guard !stopRequested, !Task.isCancelled else { return }
            let msg = "领取失败：\(label)：\(friendlyError(error))"
            lastClaimSummary = msg
            if isLoginExpiredError(error) {
                markLoginExpired(message: friendlyError(error))
                return
            }
            _ = recordAutoClaimFailure(for: taskID)
            emit("领奖", msg, level: "warning", notify: true)
        }

        if !stopRequested, !loginExpired, !Task.isCancelled {
            _ = await checkActivityTaskProgress(client: client, announceClaimable: false)
        }
    }

    public func refreshProgressOnce() async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }
        do {
            if lastUpID == nil {
                let info = try await client.getRoomInfo(roomID: options.roomID)
                if info.roomID > 0 {
                    room = info
                    lastUpID = info.anchorUID > 0 ? info.anchorUID : lastUpID
                }
            }
            if let upID = lastUpID, upID > 0 {
                _ = await refreshClaimableTasks(client: client, upID: upID, announceClaimable: true, logRefresh: true)
            } else {
                _ = await checkActivityTaskProgress(client: client, announceClaimable: true)
            }
        } catch {
            if isLoginExpiredError(error) {
                markLoginExpired(message: friendlyError(error))
                return
            }
            emit("奖励", "刷新进度失败：\(friendlyError(error))")
        }
    }

    public func rediscoverTasksOnce() async {
        activityTrackingIDs = []
        activityClaimTaskIDs.removeAll()
        activityMetaByID = [:]
        claimableTaskIDs = []
        completedUnreceivedTaskIDs = []
        autoClaimFailures.removeAll()
        nextDiscoveryAt = 0
        emit("奖励", "正在重新识别活动任务")

        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }
        let ids = await discoverActivityTaskIDsIfDue(client: client, force: true)
        if !ids.isEmpty || !options.manualTaskIDs.isEmpty {
            _ = await checkActivityTaskProgress(client: client, announceClaimable: true)
        }
    }

    public func drainEvents() -> [WatchLogEvent] {
        let out = events
        events.removeAll()
        return out
    }

    public func workerStatusesList() -> [WatchWorkerStatus] {
        (1...options.watchThreads).map { id in
            workerStatuses[id] ?? WatchWorkerStatus(
                accountID: options.accountID,
                accountName: options.accountName,
                workerID: id,
                state: .starting
            )
        }
    }

    public func snapshot(includeWorkers: Bool = true) -> AccountWatchSnapshot {
        let total = options.watchThreads
        var accepted = 0
        var starting = 0
        var reconnecting = 0
        var retrying = 0
        var waiting = 0
        var failed = 0

        for id in 1...total {
            let state = workerStatuses[id]?.state ?? .starting
            switch state {
            case .normal: accepted += 1
            case .starting, .watching: starting += 1
            case .reconnecting: reconnecting += 1
            case .retrying: retrying += 1
            case .waitingLive: waiting += 1
            case .temporaryFailure: failed += 1
            }
        }

        let workers = includeWorkers ? workerStatusesList() : []
        let rate = computeServerCreditRate()
        let sessionAvgRate = computeSessionAverageCreditRate()
        let activeMinutes = currentActiveWatchSeconds() / 60.0
        let gainedMinutes: Double = {
            guard let initial = sessionInitialScore, let latest = sessionLatestScore else { return 0 }
            return max(0, latest - initial)
        }()
        let elapsed: Double
        if let startedAt {
            let end = stoppedAt ?? Date()
            elapsed = max(0, end.timeIntervalSince(startedAt) / 60.0)
        } else {
            elapsed = 0
        }
        let summary = buildSummaryText(
            total: total,
            accepted: accepted,
            starting: starting,
            reconnecting: reconnecting,
            retrying: retrying,
            waiting: waiting,
            failed: failed,
            rate: rate,
            sessionAverageRate: sessionAvgRate
        )

        return AccountWatchSnapshot(
            accountID: options.accountID,
            accountName: options.accountName,
            running: runningState,
            room: room,
            workers: workers,
            configuredThreads: options.watchThreads,
            acceptedCount: accepted,
            startingCount: starting,
            reconnectingCount: reconnecting,
            retryingCount: retrying,
            waitingCount: waiting,
            failedCount: failed,
            heartbeatCount: heartbeatCount,
            startedAt: startedAt,
            localElapsedMinutes: elapsed,
            serverCreditRate: rate,
            sessionAverageCreditRate: sessionAvgRate,
            sessionGainedMinutes: gainedMinutes,
            activeWatchMinutes: activeMinutes,
            summaryText: summary,
            allTasks: allTasks,
            focusedGroup: focusedGroup,
            lastTaskSync: lastTaskSync,
            taskMonitorDegraded: taskMonitorDegraded,
            claiming: claimTask != nil,
            lastClaimSummary: lastClaimSummary,
            loginExpired: loginExpired,
            issue: issue,
            isWaitingForLive: isWaitingForLive,
            lastRoomCheckAt: lastRoomCheckAt,
            networkOffline: networkOffline
        )
    }

    // MARK: - Main Guard & Watch Workers

    private func isLoginExpiredError(_ error: Error) -> Bool {
        guard let apiError = error as? BilibiliAPIError else { return false }
        switch apiError {
        case .notLoggedIn, .missingCSRF:
            return true
        case .apiError(let code, _):
            return code == -101
        default:
            return false
        }
    }

    private func markLoginExpired(message: String, level: String = "warning") {
        guard !loginExpired && !stopRequested else { return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalMessage = trimmed.isEmpty ? "登录状态已失效，请重新登录" : trimmed
        loginExpired = true
        loginVerified = false
        issue = finalMessage
        isWaitingForLive = false
        watchWorkersActive = false
        runningState = false
        if startedAt != nil && stoppedAt == nil {
            stoppedAt = Date()
        }
        pauseActiveWatchClock()
        for id in 1...options.watchThreads {
            setWorkerStatus(id, .temporaryFailure, message: "登录已过期，请重新登录")
        }
        teardownWatchWorkers()
        if let monitor = taskMonitorTask {
            monitor.cancel()
            stoppingTasks.append(monitor)
            taskMonitorTask = nil
        }
        externalFeedParkTask?.cancel()
        externalFeedParkTask = nil
        if let main = mainTask {
            main.cancel()
            stoppingTasks.append(main)
            mainTask = nil
        }
        claimTask?.cancel()
        if stoppingTasks.count > 2000 {
            stoppingTasks.removeFirst(stoppingTasks.count - 2000)
        }
        cancelAllActiveSleeps()
        cancelAllOfflineWaits()
        emit("账号", finalMessage, level: level, notify: true)
    }

    private func runGuardLoop(generation: UInt64) async {
        var client: (any BilibiliWatchClient)? = clientFactory(options.cookie, false)
        defer {
            if let activeClient = client {
                Task { await activeClient.close() }
            }
            if generation == sessionGeneration {
                pauseActiveWatchClock()
                runningState = false
                isWaitingForLive = false
            }
        }

        // Verify login first
        while !stopRequested && !Task.isCancelled && generation == sessionGeneration {
            await waitWhileNetworkOffline()
            guard !stopRequested && !Task.isCancelled && generation == sessionGeneration else { return }
            guard let activeClient = client else { return }
            do {
                let info = try await activeClient.checkLogin()
                guard !stopRequested && !Task.isCancelled && generation == sessionGeneration else { return }
                if !info.loggedIn {
                    markLoginExpired(message: info.message, level: "error")
                    return
                }
                loginVerified = true
                emit("账号", "已确认账号：\(info.uname)")
                break
            } catch {
                if error is CancellationError || stopRequested || Task.isCancelled || generation != sessionGeneration { return }
                if isLoginExpiredError(error) {
                    markLoginExpired(message: friendlyError(error), level: "error")
                    return
                }
                if networkOffline { continue }
                emit("账号", "账号状态检查暂不可用，稍后自动重试：\(friendlyError(error))")
                guard await interruptibleSleep(10) else { return }
            }
        }

        guard !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired else { return }

        if usesExternalRoomFeed {
            if let activeClient = client {
                client = nil
                await activeClient.close()
            }
            guard !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired else { return }
            if let pending = pendingSharedRoom {
                pendingSharedRoom = nil
                applyRoomInfo(pending.room, checkedAt: pending.checkedAt)
            }
            while !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired {
                let park = Task<Void, Never> {
                    _ = try? await Task.sleep(for: .seconds(3600))
                }
                externalFeedParkTask = park
                await withTaskCancellationHandler {
                    await park.value
                } onCancel: {
                    park.cancel()
                }
                if externalFeedParkTask == park { externalFeedParkTask = nil }
            }
            return
        }

        while !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired {
            await waitWhileNetworkOffline()
            guard !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired else { return }
            guard let activeClient = client else { return }
            do {
                let roomInfo = try await activeClient.getRoomInfo(roomID: options.roomID)
                guard !stopRequested && !Task.isCancelled && generation == sessionGeneration && !loginExpired else { return }
                applyRoomInfo(roomInfo, checkedAt: Date())
            } catch {
                if error is CancellationError || stopRequested || Task.isCancelled || generation != sessionGeneration { return }
                if isLoginExpiredError(error) {
                    markLoginExpired(message: friendlyError(error))
                    return
                }
                if !networkOffline {
                    emit("挂宝", "直播间状态更新失败：\(friendlyError(error))")
                }
            }

            if networkOffline { continue }
            guard await interruptibleSleep(TimeInterval(options.checkInterval)) else { return }
        }
    }

    private func applyRoomInfo(_ roomInfo: RoomInfo, checkedAt: Date) {
        guard runningState && !stopRequested && !loginExpired else { return }
        lastRoomCheckAt = checkedAt
        if roomInfo.roomID > 0 || self.room == nil {
            self.room = roomInfo
        }
        if roomInfo.anchorUID > 0 { self.lastUpID = roomInfo.anchorUID }
        logRoomIfNeeded(roomInfo)

        guard roomInfo.roomID > 0 else { return }

        if taskMonitorTask == nil {
            let gen = sessionGeneration
            taskMonitorTask = Task { [weak self] in
                guard let self else { return }
                await self.runTaskMonitorLoop(generation: gen)
            }
        }

        if !roomInfo.isLive {
            if watchWorkersActive {
                teardownWatchWorkers()
                isWaitingForLive = true
                setAllWorkersWaitingLive()
                emit("挂宝", "直播间已下播，已暂停挂机线程并等待重新开播")
            } else if !hasAnnouncedInitialStart {
                hasAnnouncedInitialStart = true
                isWaitingForLive = true
                setAllWorkersWaitingLive()
                emit("挂宝", "开始等待开播（直播间未开播，开播后自动启动 \(options.watchThreads) 路并发）")
            } else {
                isWaitingForLive = true
                setAllWorkersWaitingLive()
            }
            return
        }

        // Room is live
        if !watchWorkersActive {
            let wasWaiting = isWaitingForLive
            isWaitingForLive = false
            watchWorkersActive = true
            let state: WatchWorkerState = networkOffline ? .reconnecting : .starting
            let message = networkOffline ? "网络已断开，等待恢复后自动重连" : ""
            for id in 1...options.watchThreads {
                setWorkerStatus(id, state, message: message)
            }
            startWatchWorkers(initialRoom: roomInfo)
            let shouldNotifyDirectly = !usesExternalRoomFeed
            if wasWaiting {
                hasAnnouncedInitialStart = true
                emit("挂宝", "直播间已开播，已自动启动挂宝（\(options.watchThreads) 路并发）", notify: shouldNotifyDirectly)
            } else if !hasAnnouncedInitialStart {
                hasAnnouncedInitialStart = true
                emit("挂宝", "已开启后台挂宝（\(options.watchThreads) 路并发），奖励同步独立运行", notify: shouldNotifyDirectly)
            } else {
                emit("挂宝", "直播间已开播，已自动启动挂宝（\(options.watchThreads) 路并发）", notify: shouldNotifyDirectly)
            }
        }
    }

    private func setAllWorkersWaitingLive() {
        for id in 1...options.watchThreads {
            setWorkerStatus(id, .waitingLive, message: "直播间未开播，开播后自动开始")
        }
    }

    private func teardownWatchWorkers() {
        let staleWorkerGen = workerGeneration
        workerGeneration &+= 1
        watchWorkersActive = false
        pauseActiveWatchClock()
        Task { [connectionStartPacer, accountID = options.accountID] in
            await connectionStartPacer.cancelAll(accountID: accountID, upToGeneration: staleWorkerGen)
        }
        guard !watchTasks.isEmpty else { return }
        for task in watchTasks {
            task.cancel()
        }
        stoppingTasks.append(contentsOf: watchTasks)
        if stoppingTasks.count > 2000 {
            stoppingTasks.removeFirst(stoppingTasks.count - 2000)
        }
        watchTasks.removeAll()
        sessionPool?.invalidateRouteSessions()
    }

    private func startWatchWorkers(initialRoom: RoomInfo) {
        teardownWatchWorkers()
        let generation = workerGeneration
        watchWorkersActive = true
        for workerID in 1...options.watchThreads {
            let task = Task { [weak self] in
                guard let self else { return }
                await self.runWatchWorker(workerID: workerID, generation: generation, initialRoom: initialRoom)
            }
            watchTasks.append(task)
        }
    }

    private func runWatchWorker(workerID: Int, generation: UInt64, initialRoom: RoomInfo) async {
        guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { return }

        var routeClient: (any BilibiliWatchClient)?
        defer {
            if let c = routeClient {
                Task { await c.close() }
            }
        }

        var currentRoom = initialRoom
        while !stopRequested && !Task.isCancelled && generation == workerGeneration {
            if networkOffline {
                if let c = routeClient {
                    await c.close()
                    routeClient = nil
                }
                if generation == workerGeneration && !isWaitingForLive {
                    setWorkerStatus(workerID, .reconnecting, message: "网络已断开，等待恢复后自动重连")
                }
                await waitWhileNetworkOffline()
                guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { break }
                continue
            }

            if let latest = self.room, latest.roomID > 0, latest.roomID == currentRoom.roomID || currentRoom.roomID <= 0 {
                currentRoom = latest
            }

            // Defer allocating per-route URLSession until the room is confirmed live.
            if currentRoom.roomID > 0 && !currentRoom.isLive {
                if let c = routeClient {
                    await c.close()
                    routeClient = nil
                }
                if generation == workerGeneration {
                    setWorkerStatus(workerID, .waitingLive, message: "直播间未开播，开播后自动开始")
                }
                guard await interruptibleSleep(timing.waitingLiveRetry) else { break }
                continue
            }

            do {
                try await connectionStartPacer.waitForTurn(accountID: options.accountID, generation: generation)
                guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { break }
                if networkOffline { continue }
                if let latest = self.room, latest.roomID == currentRoom.roomID {
                    currentRoom = latest
                    if !latest.isLive { continue }
                }
                if routeClient == nil {
                    routeClient = clientFactory(options.cookie, true)
                }
                guard let client = routeClient else { continue }

                if currentRoom.roomID <= 0 {
                    currentRoom = try await client.getRoomInfo(roomID: options.roomID)
                    guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { break }
                }

                guard currentRoom.roomID > 0 else {
                    if generation == workerGeneration && !networkOffline {
                        setWorkerStatus(workerID, .temporaryFailure, message: currentRoom.message)
                    }
                    guard await interruptibleSleep(20) else { break }
                    continue
                }
                guard currentRoom.isLive else {
                    await client.close()
                    routeClient = nil
                    if generation == workerGeneration {
                        applyRoomInfo(currentRoom, checkedAt: Date())
                    }
                    break
                }

                var workerWakeEpoch = wakeEpoch
                setWorkerStatus(workerID, .watching, message: "正在进入直播间")

                var (sessionState, confirmedRoom) = try await startHeartbeatSession(client: client, room: currentRoom)
                guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { break }
                currentRoom = confirmedRoom
                if networkOffline { continue }
                if workerWakeEpoch != wakeEpoch {
                    if let c = routeClient {
                        await c.close()
                        routeClient = nil
                    }
                    if generation == workerGeneration && !isWaitingForLive {
                        setWorkerStatus(workerID, .reconnecting, message: "系统唤醒，正在重新连接")
                    }
                    continue
                }
                recordHeartbeatSuccess()
                setWorkerStatus(
                    workerID,
                    .normal,
                    interval: sessionState.interval,
                    message: "挂机中，等待 B 站更新时长"
                )
                if options.watchThreads <= 5 {
                    emit("挂宝", "通道 #\(workerID) 已开始挂机")
                }
                guard await interruptibleSleep(TimeInterval(sessionState.interval)) else { break }

                while !stopRequested && !Task.isCancelled && generation == workerGeneration {
                    if networkOffline { break }
                    if workerWakeEpoch != wakeEpoch {
                        workerWakeEpoch = wakeEpoch
                        if let c = routeClient {
                            await c.close()
                            routeClient = nil
                        }
                        if generation == workerGeneration {
                            setWorkerStatus(workerID, .reconnecting, message: "系统唤醒，正在重新连接")
                        }
                        break
                    }
                    if let latest = self.room, latest.roomID == currentRoom.roomID, !latest.isLive {
                        break
                    }
                    sessionState = try await continueHeartbeatSession(client: client, room: currentRoom, state: sessionState)
                    guard !stopRequested && !Task.isCancelled && generation == workerGeneration else { break }
                    if networkOffline { break }
                    if workerWakeEpoch != wakeEpoch {
                        workerWakeEpoch = wakeEpoch
                        if let c = routeClient {
                            await c.close()
                            routeClient = nil
                        }
                        if generation == workerGeneration && !isWaitingForLive {
                            setWorkerStatus(workerID, .reconnecting, message: "系统唤醒，正在重新连接")
                        }
                        break
                    }
                    recordHeartbeatSuccess()
                    setWorkerStatus(
                        workerID,
                        .normal,
                        interval: sessionState.interval,
                        message: "挂机中"
                    )
                    guard await interruptibleSleep(TimeInterval(sessionState.interval)) else { break }
                }
            } catch let offline as RoomOfflineSignal {
                if let c = routeClient {
                    await c.close()
                    routeClient = nil
                }
                if generation == workerGeneration && !stopRequested && !Task.isCancelled {
                    applyRoomInfo(offline.room, checkedAt: Date())
                }
                break
            } catch {
                if let c = routeClient {
                    await c.close()
                    routeClient = nil
                }
                if error is CancellationError || stopRequested || Task.isCancelled || generation != workerGeneration {
                    return
                }
                if isLoginExpiredError(error) {
                    markLoginExpired(message: friendlyError(error))
                    return
                }
                if networkOffline {
                    if generation == workerGeneration && !isWaitingForLive {
                        setWorkerStatus(workerID, .reconnecting, message: "网络已断开，等待恢复后自动重连")
                    }
                    await waitWhileNetworkOffline()
                    continue
                }
                let msg = friendlyError(error)
                setWorkerStatus(workerID, .temporaryFailure, message: msg)
                if options.watchThreads <= 5 {
                    emit("挂宝", "通道 #\(workerID) 连接中断：\(msg)，稍后自动重连")
                }
                guard await interruptibleSleep(timing.reconnectBackoff) else { return }
            }
        }

        if let c = routeClient {
            await c.close()
            routeClient = nil
        }
    }

    private func startHeartbeatSession(client: any BilibiliWatchClient, room: RoomInfo) async throws -> (HeartbeatSessionState, RoomInfo) {
        // Strictly match upstream order: roomEntryAction -> getInfoByRoom -> x25Kn/E
        try await client.roomEntryAction(room: room)
        let traceRoom = try await client.getRoomInfo(roomID: String(room.roomID))
        guard traceRoom.roomID > 0 else {
            throw BilibiliAPIError.invalidResponse(traceRoom.message.isEmpty ? "获取直播间信息失败" : traceRoom.message)
        }
        guard traceRoom.isLive else {
            throw RoomOfflineSignal(room: traceRoom)
        }
        guard traceRoom.anchorUID > 0, traceRoom.parentAreaID > 0, traceRoom.areaID > 0 else {
            throw BilibiliAPIError.invalidResponse("直播间信息暂不完整，稍后重试")
        }
        let response = try await client.enterRoomHeartbeat(room: traceRoom)
        let state = try validateHeartbeatValues(response, fallback: nil, sequence: 1)
        return (state, traceRoom)
    }

    private func continueHeartbeatSession(
        client: any BilibiliWatchClient,
        room: RoomInfo,
        state: HeartbeatSessionState
    ) async throws -> HeartbeatSessionState {
        let response = try await client.inRoomHeartbeat(
            room: room,
            sequence: state.sequence,
            interval: state.interval,
            ets: state.ets,
            secretKey: state.secretKey,
            secretRule: state.secretRule
        )
        return try validateHeartbeatValues(response, fallback: state, sequence: state.sequence + 1)
    }

    private func validateHeartbeatValues(
        _ response: HeartbeatResponse,
        fallback: HeartbeatSessionState?,
        sequence: Int
    ) throws -> HeartbeatSessionState {
        let interval = response.heartbeatInterval ?? fallback?.interval ?? 0
        let ets = response.timestamp ?? fallback?.ets ?? 0
        let secretKey = response.secretKey ?? fallback?.secretKey ?? ""
        let secretRule = response.secretRule ?? fallback?.secretRule ?? []
        guard interval > 0, ets > 0, !secretKey.isEmpty, !secretRule.isEmpty else {
            throw BilibiliAPIError.invalidResponse(
                "直播间计时状态已过期，正在自动重连"
            )
        }
        return HeartbeatSessionState(
            interval: max(10, interval),
            ets: ets,
            secretKey: secretKey,
            secretRule: secretRule,
            sequence: sequence
        )
    }

    private func setWorkerStatus(_ workerID: Int, _ state: WatchWorkerState, interval: Int? = nil, message: String = "") {
        workerStatuses[workerID] = WatchWorkerStatus(
            accountID: options.accountID,
            accountName: options.accountName,
            workerID: workerID,
            state: state,
            interval: interval,
            message: message
        )
    }

    private func recordHeartbeatSuccess() {
        if startedAt == nil { startedAt = Date() }
        resumeActiveWatchClockIfNeeded()
        heartbeatCount += 1
    }

    private func currentActiveWatchSeconds() -> TimeInterval {
        guard let segStart = activeWatchSegmentStartedAt else { return activeWatchSeconds }
        return activeWatchSeconds + max(0, timing.clockOffsetNow() - segStart)
    }

    private func resumeActiveWatchClockIfNeeded() {
        guard runningState, !stopRequested, !networkOffline, !isWaitingForLive, activeWatchSegmentStartedAt == nil else {
            return
        }
        activeWatchSegmentStartedAt = timing.clockOffsetNow()
    }

    private func pauseActiveWatchClock() {
        guard let segStart = activeWatchSegmentStartedAt else { return }
        activeWatchSeconds += max(0, timing.clockOffsetNow() - segStart)
        activeWatchSegmentStartedAt = nil
    }

    // MARK: - Decoupled Task Monitor

    private func runTaskMonitorLoop(generation: UInt64) async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }

        while !stopRequested && !Task.isCancelled && !loginExpired && generation == sessionGeneration {
            await waitWhileNetworkOffline()
            guard !stopRequested && !Task.isCancelled && !loginExpired && generation == sessionGeneration else { return }
            if let upID = lastUpID, upID > 0 {
                await pollTaskFeatures(client: client, upID: upID, expectedSessionGeneration: generation)
            }
            guard !stopRequested && !Task.isCancelled && !loginExpired && generation == sessionGeneration else { return }
            if networkOffline { continue }
            guard await interruptibleSleep(TimeInterval(options.checkInterval)) else { return }
        }
    }

    private func isSessionStale(_ expectedSessionGeneration: UInt64?) -> Bool {
        if let expected = expectedSessionGeneration, expected != sessionGeneration {
            return true
        }
        return false
    }

    private func pollTaskFeatures(
        client: any BilibiliWatchClient,
        upID: Int64,
        expectedSessionGeneration: UInt64? = nil
    ) async {
        guard !loginExpired && !isSessionStale(expectedSessionGeneration) else { return }
        _ = await checkActivityTaskProgress(
            client: client,
            announceClaimable: true,
            expectedSessionGeneration: expectedSessionGeneration
        )
        guard !stopRequested && !Task.isCancelled && !loginExpired && !isSessionStale(expectedSessionGeneration) else { return }
        let activityAvailable = lastActivityProgressAvailable
        let hasActivityTasks = !activityTrackingIDs.isEmpty

        let shouldCheckGeneric = !hasActivityTasks || !activityAvailable
        if shouldCheckGeneric && !networkOffline {
            _ = await checkGenericUserTasks(
                client: client,
                upID: upID,
                announceClaimable: true,
                expectedSessionGeneration: expectedSessionGeneration
            )
        }
        guard !stopRequested && !Task.isCancelled && !loginExpired && !isSessionStale(expectedSessionGeneration) else { return }
        let genericAvailable = shouldCheckGeneric ? lastGenericProgressAvailable : false
        let foundExplicit = networkOffline
            ? false
            : await checkExplicitManualTaskIDs(
                client: client,
                upID: upID,
                announceClaimable: true,
                expectedSessionGeneration: expectedSessionGeneration
            )
        guard !stopRequested && !Task.isCancelled && !loginExpired && !isSessionStale(expectedSessionGeneration) else { return }
        recordTaskMonitorHealth(available: activityAvailable || (!hasActivityTasks && genericAvailable) || foundExplicit)

        if !networkOffline && !loginExpired && options.autoClaim && hasAutoClaimEligibleTasks() {
            if shouldDeferAutoClaimForPendingTasks {
                if !autoClaimWaitNoticeShown {
                    autoClaimWaitNoticeShown = true
                    emit("领奖", "已有奖励完成，自动领取将等待所有观看任务完成后统一进行")
                }
            } else {
                autoClaimWaitNoticeShown = false
                startAutoClaimIfNeeded()
            }
        }
    }

    private func recordTaskMonitorHealth(available: Bool) {
        if available {
            let wasDegraded = taskMonitorDegraded
            taskMonitorFailures = 0
            taskMonitorDegraded = false
            if wasDegraded {
                emit("奖励", "活动进度同步已恢复")
            }
            return
        }
        guard !networkOffline else { return }
        taskMonitorFailures += 1
        if taskMonitorFailures >= timing.taskMonitorFailureThreshold && !taskMonitorDegraded {
            taskMonitorDegraded = true
            emit("奖励", "活动进度接口暂不可用，后台挂宝仍在继续，可先在活动页手动查看或领奖")
        }
    }

    private func discoverActivityTaskIDsIfDue(
        client: any BilibiliWatchClient,
        force: Bool,
        expectedSessionGeneration: UInt64? = nil
    ) async -> [String] {
        let now = timing.clockOffsetNow()
        if !force && now < nextDiscoveryAt {
            return activityTrackingIDs
        }
        nextDiscoveryAt = now + timing.discoveryRetryTTL

        do {
            let discovery = try await client.discoverLiveActivityTasks(
                roomID: options.roomID,
                activityURL: options.activityURL
            )
            guard !isSessionStale(expectedSessionGeneration) else { return activityTrackingIDs }
            if let serverTime = discovery.serverTime {
                let firstSync = bilibiliTimeOffset == nil
                bilibiliTimeOffset = serverTime - Date().timeIntervalSince1970
                if firstSync {
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = ActivityParser.bilibiliTimeZone
                    let dt = Date(timeIntervalSince1970: serverTime)
                    let c = cal.dateComponents([.month, .day, .hour, .minute, .second], from: dt)
                    let stamp = String(format: "%d月%d日 %02d:%02d:%02d", c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
                    emit("奖励", "已同步 B 站活动时钟（\(stamp)）")
                }
            }

            let previousIDs = Set(activityTrackingIDs)
            let currentIDs = Set(discovery.trackingTaskIDs)
            let previousClaimIDs = activityClaimTaskIDs
            let currentClaimIDs = Set(discovery.claimTaskIDs)
            let staleIDs = previousIDs.subtracting(currentIDs)
                .union(previousClaimIDs.subtracting(currentClaimIDs))
            if !staleIDs.isEmpty {
                claimableTaskIDs.subtract(staleIDs)
                claimableIsActivity.subtract(staleIDs)
                completedUnreceivedTaskIDs.subtract(staleIDs)
                for staleID in staleIDs {
                    autoClaimFailures.removeValue(forKey: staleID)
                }
            }
            activityTrackingIDs = discovery.trackingTaskIDs
            activityClaimTaskIDs = currentClaimIDs
            var meta: [String: ActivityTaskNode] = [:]
            for node in discovery.tasks {
                meta[node.id] = node
                if let p = node.parentTaskID, meta[p] == nil {
                    meta[p] = node
                }
            }
            activityMetaByID = meta
            if currentIDs != previousIDs && !discovery.trackingTaskIDs.isEmpty {
                emit("奖励", "已识别到活动奖励（共 \(discovery.tasks.count) 项），将自动同步进度")
            }
            nextDiscoveryAt = timing.clockOffsetNow() + (discovery.trackingTaskIDs.isEmpty ? timing.discoveryRetryTTL : timing.discoverySuccessTTL)
            return discovery.trackingTaskIDs
        } catch {
            if error is CancellationError || isSessionStale(expectedSessionGeneration) { return activityTrackingIDs }
            if isLoginExpiredError(error) {
                markLoginExpired(message: friendlyError(error))
                return activityTrackingIDs
            }
            if !networkOffline {
                emit("奖励", "暂未读取到活动任务，稍后会自动重试：\(friendlyError(error))")
            }
            nextDiscoveryAt = timing.clockOffsetNow() + timing.discoveryRetryTTL
            return activityTrackingIDs
        }
    }

    private func checkActivityTaskProgress(
        client: any BilibiliWatchClient,
        announceClaimable: Bool,
        expectedSessionGeneration: UInt64? = nil
    ) async -> Bool {
        lastActivityProgressAvailable = false
        let discovered = await discoverActivityTaskIDsIfDue(
            client: client,
            force: false,
            expectedSessionGeneration: expectedSessionGeneration
        )
        guard !loginExpired && !isSessionStale(expectedSessionGeneration) else { return false }
        var taskIDs: [String] = []
        var seen = Set<String>()
        for id in (discovered.isEmpty ? options.manualTaskIDs : discovered) + options.manualTaskIDs {
            if !id.isEmpty && seen.insert(id).inserted { taskIDs.append(id) }
        }
        guard !taskIDs.isEmpty else { return false }

        do {
            let (rawNodes, trackingIDs, serverTime) = try await client.getActivityTaskProgress(taskIDs: taskIDs)
            guard !isSessionStale(expectedSessionGeneration) else { return false }
            if let serverTime {
                bilibiliTimeOffset = serverTime - Date().timeIntervalSince1970
            }
            let enriched = ActivityParser.activityProgressNodes(rawNodes, metadataByID: activityMetaByID)
            let nowTs = currentBilibiliTimestamp()
            let focus = ActivityParser.focusTaskNodes(enriched, nowTimestamp: nowTs, manualStageLabel: options.manualStageLabel)
            lastActivityProgressAvailable = focus.hasReportedProgress
            guard !enriched.isEmpty else { return false }
            return recordTaskProgress(
                nodes: enriched,
                trackingIDs: trackingIDs,
                announceClaimable: announceClaimable,
                progressAvailable: lastActivityProgressAvailable,
                nowTs: nowTs
            )
        } catch {
            if error is CancellationError || isSessionStale(expectedSessionGeneration) { return false }
            if isLoginExpiredError(error) {
                markLoginExpired(message: friendlyError(error))
                return false
            }
            if !networkOffline {
                emit("奖励", "同步活动进度失败：\(friendlyError(error))")
            }
            return false
        }
    }

    private func checkGenericUserTasks(
        client: any BilibiliWatchClient,
        upID: Int64,
        announceClaimable: Bool,
        expectedSessionGeneration: UInt64? = nil
    ) async -> Bool {
        lastGenericProgressAvailable = false
        do {
            let nodes = try await client.getUserTaskProgress(upID: upID, taskID: nil)
            guard !isSessionStale(expectedSessionGeneration) else { return false }
            guard !nodes.isEmpty else { return false }
            let nowTs = currentBilibiliTimestamp()
            let focus = ActivityParser.focusTaskNodes(nodes, nowTimestamp: nowTs)
            lastGenericProgressAvailable = focus.hasReportedProgress
            if !activityTrackingIDs.isEmpty || allTasks.contains(where: \.isActivityTask) {
                let activityIDs = Set(allTasks.filter(\.isActivityTask).map(\.id))
                return updateClaimableTasks(
                    from: nodes.filter { node in
                        guard let rawID = node.rawTaskID else { return true }
                        return !activityIDs.contains(rawID)
                    },
                    announceClaimable: announceClaimable
                )
            }
            return recordTaskProgress(
                nodes: nodes,
                trackingIDs: [],
                announceClaimable: announceClaimable,
                progressAvailable: lastGenericProgressAvailable,
                nowTs: nowTs
            )
        } catch {
            if error is CancellationError || isSessionStale(expectedSessionGeneration) { return false }
            if isLoginExpiredError(error) {
                markLoginExpired(message: friendlyError(error))
                return false
            }
            if !networkOffline {
                emit("奖励", "查询直播任务进度失败：\(friendlyError(error))")
            }
            return false
        }
    }

    private func recordTaskProgress(
        nodes: [ActivityTaskNode],
        trackingIDs: [String],
        announceClaimable: Bool,
        progressAvailable: Bool,
        nowTs: TimeInterval
    ) -> Bool {
        let day = ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: nowTs))
        let sameDay = progressDay == day
        if !sameDay {
            if progressDay != nil {
                claimedMarkers.removeAll()
                claimableTaskIDs.removeAll()
                claimableIsActivity.removeAll()
                completedUnreceivedTaskIDs.removeAll()
                autoClaimFailures.removeAll()
                claimableGeneral = false
                generalClaimSuppressed = false
            }
            progressDay = day
            lastTaskSync = nil
            lastTaskSummarySignature = ""
            lastProgressSignature = ""
            serverProgressSamples.removeAll()
            serverProgressMaxScore = nil
            sessionInitialScore = nil
            sessionLatestScore = nil
            sessionAnchorActiveSeconds = currentActiveWatchSeconds()
            sessionLastSampleActiveSeconds = sessionAnchorActiveSeconds
            autoClaimHasPendingTasks = nil
            autoClaimWaitNoticeShown = false
        }
        let retained = sameDay ? retainConfirmedProgress(newNodes: nodes, previousNodes: allTasks) : nodes
        allTasks = retained
        let focused = ActivityParser.focusTaskNodes(retained, nowTimestamp: nowTs, manualStageLabel: options.manualStageLabel)
        focusedGroup = focused
        if progressAvailable { lastTaskSync = Date() }

        let watchNodes = ActivityParser.watchProgressNodes(from: focused.nodes, trackingTaskIDs: trackingIDs, nowTimestamp: nowTs)
        if !watchNodes.isEmpty {
            let pending = ActivityParser.hasPendingWatchProgress(from: focused.nodes, trackingTaskIDs: trackingIDs, nowTimestamp: nowTs)
            autoClaimHasPendingTasks = pending
            if pending == false { autoClaimWaitNoticeShown = false }
        }

        if progressAvailable,
           let score = ActivityParser.maxWatchProgressMinutes(from: focused.nodes, trackingTaskIDs: trackingIDs, nowTimestamp: nowTs) {
            let sig = "\(focused.groupLabel)|\(trackingIDs.sorted().joined(separator: ","))"
            if sig != lastProgressSignature {
                lastProgressSignature = sig
                serverProgressSamples = []
                serverProgressMaxScore = nil
                sessionInitialScore = nil
                sessionLatestScore = nil
                sessionAnchorActiveSeconds = currentActiveWatchSeconds()
                sessionLastSampleActiveSeconds = sessionAnchorActiveSeconds
            }
            recordServerProgress(score: score)
        }

        let summarySig = focused.nodes.map { "\($0.id):\($0.current ?? -1):\($0.taskStatus ?? -1)" }.joined(separator: "|")
        if summarySig != lastTaskSummarySignature && !focused.nodes.isEmpty {
            lastTaskSummarySignature = summarySig
            let maxMin = watchNodes.compactMap(\.current).max()
            let minText = maxMin.map { "已累计 \(ActivityParser.formatMinutes($0)) 分钟" } ?? "等待更新"
            emit("奖励", "\(focused.headerText)（\(minText)）")
        }

        return updateClaimableTasks(from: retained, announceClaimable: announceClaimable)
    }

    private func updateClaimableTasks(from nodes: [ActivityTaskNode], announceClaimable: Bool) -> Bool {
        let upKeyPrefix = lastUpID.map { "\($0):" } ?? ""
        let rewardCandidates = ActivityParser.rewardNodes(from: nodes)
        let identifiedNodes = rewardCandidates.filter { $0.rawTaskID != nil }
        let generalNodes = rewardCandidates.filter { $0.rawTaskID == nil }

        let newlyCompletedUnreceived = Set(
            identifiedNodes.filter { $0.isProgressFull && !$0.isReceived }.compactMap(\.rawTaskID)
        )
        let appearedIDs = Set(identifiedNodes.compactMap(\.rawTaskID))
        completedUnreceivedTaskIDs.subtract(appearedIDs)
        completedUnreceivedTaskIDs.formUnion(newlyCompletedUnreceived)

        let previousClaimable = claimableTaskIDs
        let previousClaimableGeneral = claimableGeneral

        let claimableNodes = identifiedNodes.filter { node in
            guard let tid = node.rawTaskID else { return false }
            return node.isClaimable && (upKeyPrefix.isEmpty || !claimedMarkers.contains("\(upKeyPrefix)\(tid)"))
        }
        let newClaimableIDs = Set(claimableNodes.compactMap(\.rawTaskID))
        let clearedIDs = appearedIDs.subtracting(newClaimableIDs)
        claimableTaskIDs.subtract(clearedIDs)
        for id in clearedIDs {
            autoClaimFailures.removeValue(forKey: id)
        }
        claimableTaskIDs.formUnion(newClaimableIDs)
        for node in claimableNodes where node.isActivityTask {
            if let tid = node.rawTaskID {
                claimableIsActivity.insert(tid)
            }
        }

        let generalClaimable = generalNodes.contains(where: \.isClaimable)
        if !generalNodes.isEmpty && !generalClaimable {
            claimableGeneral = false
            generalClaimSuppressed = false
            autoClaimFailures.removeValue(forKey: Self.generalClaimBackoffKey)
        } else if generalClaimable && !generalClaimSuppressed {
            claimableGeneral = true
        }

        let newlyClaimableIdentifiedCount = claimableNodes.filter { node in
            guard let tid = node.rawTaskID else { return false }
            return !previousClaimable.contains(tid)
        }.count
        let newlyClaimableGeneralCount = (claimableGeneral && !previousClaimableGeneral)
            ? generalNodes.filter(\.isClaimable).count
            : 0
        let newlyClaimableCount = newlyClaimableIdentifiedCount + newlyClaimableGeneralCount

        if announceClaimable && newlyClaimableCount > 0 {
            if options.autoClaim {
                if shouldDeferAutoClaimForPendingTasks {
                    emit("领奖", "检测到 \(newlyClaimableCount) 个奖励可以领取；自动领取将等待所有观看任务完成后统一进行", notify: true)
                } else if options.autoClaimPolicy == .immediate {
                    emit("领奖", "检测到 \(newlyClaimableCount) 个奖励可以领取，正在立即领取", notify: true)
                } else {
                    emit("领奖", "检测到 \(newlyClaimableCount) 个奖励可以领取，正在排队领取", notify: true)
                }
            } else {
                emit("领奖", "检测到 \(newlyClaimableCount) 个奖励可以领取；自动领取已关闭，请点击“立即领奖”", notify: true)
            }
        }

        return !claimableTaskIDs.isEmpty || claimableGeneral
    }

    private func retainConfirmedProgress(newNodes: [ActivityTaskNode], previousNodes: [ActivityTaskNode]) -> [ActivityTaskNode] {
        guard !previousNodes.isEmpty else { return newNodes }
        let oldByID = Dictionary(uniqueKeysWithValues: previousNodes.map { ($0.id, $0) })
        return newNodes.map { node in
            guard let old = oldByID[node.id] else { return node }
            var copy = node
            if copy.current == nil { copy.current = old.current }
            else if let newCur = copy.current, let oldCur = old.current, newCur < oldCur && !copy.isClaimable && !copy.isReceived {
                copy.current = oldCur
            }
            if copy.taskStatus == nil { copy.taskStatus = old.taskStatus }
            if copy.taskDescription.isEmpty, !old.taskDescription.isEmpty { copy.taskDescription = old.taskDescription }
            return copy
        }
    }

    private func recordServerProgress(score: Double) {
        guard score >= 0 else { return }
        let now = timing.clockOffsetNow()
        let confirmed = serverProgressMaxScore.map { max($0, score) } ?? score
        if serverProgressSamples.isEmpty || confirmed != serverProgressSamples.last?.score || now - (serverProgressSamples.last?.time ?? 0) >= 30 {
            serverProgressSamples.append((now, confirmed))
        }
        let cutoff = now - timing.serverRateWindow
        while serverProgressSamples.count > 2 && serverProgressSamples[0].time < cutoff {
            serverProgressSamples.removeFirst()
        }
        if serverProgressMaxScore == nil || score > serverProgressMaxScore! {
            serverProgressMaxScore = score
        }

        let activeNow = currentActiveWatchSeconds()
        if sessionInitialScore == nil || activeNow <= 0 {
            sessionInitialScore = confirmed
            sessionLatestScore = confirmed
            sessionAnchorActiveSeconds = activeNow
            sessionLastSampleActiveSeconds = activeNow
        } else {
            let prevLatest = sessionLatestScore ?? confirmed
            let scoreChanged = confirmed > prevLatest
            if scoreChanged {
                sessionLatestScore = confirmed
            }
            if scoreChanged || (activeNow - sessionLastSampleActiveSeconds) >= 30 {
                sessionLastSampleActiveSeconds = activeNow
            }
        }
    }

    private func computeServerCreditRate() -> Double? {
        guard serverProgressSamples.count >= 2 else { return nil }
        let first = serverProgressSamples[0]
        let last = serverProgressSamples[serverProgressSamples.count - 1]
        let elapsed = last.time - first.time
        let delta = last.score - first.score
        if elapsed < 20.0 || (delta <= 0 && elapsed < 60.0) { return nil }
        return max(0.0, delta / (elapsed / 60.0))
    }

    private func computeSessionAverageCreditRate() -> Double? {
        guard let initial = sessionInitialScore, let latest = sessionLatestScore else { return nil }
        let delta = max(0, latest - initial)
        let sampleElapsed = sessionLastSampleActiveSeconds - sessionAnchorActiveSeconds
        let liveElapsed = currentActiveWatchSeconds() - sessionAnchorActiveSeconds
        let elapsed = delta > 0 ? sampleElapsed : max(sampleElapsed, liveElapsed)
        if elapsed < 20.0 || (delta <= 0 && elapsed < 60.0) { return nil }
        return max(0.0, delta / (elapsed / 60.0))
    }

    // MARK: - Reward Claiming

    private enum ClaimRequest {
        case batch(manual: Bool)
        case single(id: String, isActivity: Bool?)
    }

    private func isAutoClaimBackedOff(_ key: String, at now: TimeInterval) -> Bool {
        guard let state = autoClaimFailures[key] else { return false }
        return now < state.backoffUntil
    }

    private func hasAutoClaimEligibleTasks(at now: TimeInterval? = nil) -> Bool {
        let current = now ?? timing.clockOffsetNow()
        if claimableGeneral && !isAutoClaimBackedOff(Self.generalClaimBackoffKey, at: current) {
            return true
        }
        return claimableTaskIDs.contains { !isAutoClaimBackedOff($0, at: current) }
    }

    /// Records a claim failure for `key` and returns `true` only on the first failure notification for `key`.
    private func recordAutoClaimFailure(for key: String) -> Bool {
        let now = timing.clockOffsetNow()
        var state = autoClaimFailures[key] ?? AutoClaimFailureState(failureCount: 0, backoffUntil: 0, notifiedFailure: false)
        state.failureCount += 1
        let maxAttempts = max(1, timing.autoClaimMaxDailyAttempts)
        if state.failureCount >= maxAttempts {
            state.backoffUntil = .infinity
        } else if !timing.autoClaimFailureBackoffs.isEmpty {
            let idx = min(state.failureCount - 1, timing.autoClaimFailureBackoffs.count - 1)
            let delay = max(0, timing.autoClaimFailureBackoffs[idx])
            state.backoffUntil = now + delay
        } else {
            state.backoffUntil = now + 60.0
        }
        let shouldNotify = !state.notifiedFailure
        state.notifiedFailure = true
        autoClaimFailures[key] = state
        return shouldNotify
    }

    private func clearAutoClaimFailure(for key: String) {
        autoClaimFailures.removeValue(forKey: key)
    }

    private func startAutoClaimIfNeeded() {
        startClaimTask(.batch(manual: false), logIfRunning: false)
    }

    @discardableResult
    private func startClaimTask(_ request: ClaimRequest, logIfRunning: Bool) -> Task<Void, Never>? {
        guard !stopRequested, !loginExpired, !Task.isCancelled else { return nil }
        guard claimTask == nil else {
            if logIfRunning { emit("领奖", "正在领奖，请稍候") }
            return nil
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runClaim(request)
        }
        claimTask = task
        return task
    }

    private func runClaim(_ request: ClaimRequest) async {
        defer { claimTask = nil }
        guard !stopRequested, !loginExpired, !Task.isCancelled else { return }
        switch request {
        case .batch(let manual):
            await runBatchClaim(isManual: manual)
        case let .single(id, isActivity):
            await runSingleClaim(taskID: id, isActivityTask: isActivity)
        }
    }

    func awaitClaimForTest() async {
        await claimTask?.value
    }

    private func runBatchClaim(isManual: Bool) async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }

        var upID = lastUpID
        if upID == nil || upID == 0 {
            do {
                let info = try await client.getRoomInfo(roomID: options.roomID)
                if info.anchorUID > 0 {
                    self.room = info
                    upID = info.anchorUID
                    self.lastUpID = upID
                }
            } catch {
                if isLoginExpiredError(error) {
                    markLoginExpired(message: friendlyError(error))
                    return
                }
            }
        }
        guard !stopRequested, !loginExpired, !Task.isCancelled else { return }
        guard let upID, upID > 0 else {
            emit("领奖", "缺少主播 UID，暂时无法领取")
            return
        }

        let progressAvailable = await refreshClaimableTasks(client: client, upID: upID, announceClaimable: false, logRefresh: isManual)
        guard !stopRequested, !loginExpired, !Task.isCancelled else { return }
        var attempted = Set<String>()
        var generalAttempted = false
        var started = false
        var newClaimed = 0
        var alreadyClaimed = 0
        var failed = 0
        var hadNewFailure = false
        var pass = 0

        while pass < 100 && !stopRequested && !loginExpired && !Task.isCancelled {
            let now = timing.clockOffsetNow()
            let pendingIDs = claimableTaskIDs
                .subtracting(attempted)
                .filter { isManual || !isAutoClaimBackedOff($0, at: now) }
                .sorted()
            let claimGeneral = claimableGeneral
                && !generalAttempted
                && (isManual || !isAutoClaimBackedOff(Self.generalClaimBackoffKey, at: now))
            guard !pendingIDs.isEmpty || claimGeneral else { break }

            if !started {
                emit("领奖", "开始批量领奖")
                started = true
            }

            if claimGeneral {
                generalAttempted = true
                do {
                    try await claimWithRetry(label: "通用奖励") {
                        try await client.claimUserTaskRewards(upID: upID, taskID: nil)
                    }
                    claimableGeneral = false
                    generalClaimSuppressed = true
                    clearAutoClaimFailure(for: Self.generalClaimBackoffKey)
                    newClaimed += 1
                } catch let err as BilibiliAPIError where err.isAlreadyClaimed {
                    claimableGeneral = false
                    generalClaimSuppressed = true
                    clearAutoClaimFailure(for: Self.generalClaimBackoffKey)
                    alreadyClaimed += 1
                } catch {
                    if isLoginExpiredError(error) {
                        lastClaimSummary = "领取失败：通用奖励：\(friendlyError(error))"
                        markLoginExpired(message: friendlyError(error))
                        return
                    }
                    failed += 1
                    if recordAutoClaimFailure(for: Self.generalClaimBackoffKey) {
                        hadNewFailure = true
                    }
                    emit("领奖", "领取失败：通用奖励：\(friendlyError(error))")
                }
            }

            for (index, taskID) in pendingIDs.enumerated() {
                if stopRequested || loginExpired || Task.isCancelled { break }
                attempted.insert(taskID)
                let label = claimTaskLabel(taskID)
                do {
                    let wasAlready = try await claimOneTask(client: client, upID: upID, taskID: taskID, label: label)
                    if wasAlready { alreadyClaimed += 1 } else { newClaimed += 1 }
                } catch {
                    if isLoginExpiredError(error) {
                        lastClaimSummary = "领取失败：\(label)：\(friendlyError(error))"
                        markLoginExpired(message: friendlyError(error))
                        return
                    }
                    failed += 1
                    if recordAutoClaimFailure(for: taskID) {
                        hadNewFailure = true
                    }
                    emit("领奖", "领取失败：\(label)：\(friendlyError(error))")
                }
                if index < pendingIDs.count - 1 && timing.claimSubmitDelay > 0 {
                    try? await sleepFn(timing.claimSubmitDelay)
                    if stopRequested || loginExpired || Task.isCancelled { break }
                }
            }

            pass += 1
            if stopRequested || loginExpired || Task.isCancelled { break }

            var mayUnlockMore = completedUnreceivedTaskIDs.contains { id in
                !attempted.contains(id)
                    && !claimedMarkers.contains("\(upID):\(id)")
                    && (isManual || !isAutoClaimBackedOff(id, at: timing.clockOffsetNow()))
            }
            let attempts = mayUnlockMore ? 3 : 1
            for _ in 0..<attempts {
                if mayUnlockMore && timing.claimSubmitDelay > 0 {
                    try? await sleepFn(timing.claimSubmitDelay)
                    if stopRequested || loginExpired || Task.isCancelled { break }
                }
                _ = await refreshClaimableTasks(client: client, upID: upID, announceClaimable: false, logRefresh: false)
                if stopRequested || loginExpired || Task.isCancelled { return }
                let checkNow = timing.clockOffsetNow()
                let hasRemaining = claimableTaskIDs
                    .subtracting(attempted)
                    .contains { isManual || !isAutoClaimBackedOff($0, at: checkNow) }
                if hasRemaining { break }
                mayUnlockMore = completedUnreceivedTaskIDs.contains { id in
                    !attempted.contains(id)
                        && !claimedMarkers.contains("\(upID):\(id)")
                        && (isManual || !isAutoClaimBackedOff(id, at: checkNow))
                }
                if !mayUnlockMore { break }
            }
        }

        if !started {
            guard isManual else { return }
            if !progressAvailable {
                emit("领奖", "自动识别领奖暂不可用；观看计时不受影响，请打开 B 站活动页面手动领取")
            } else {
                emit("领奖", "已刷新任务进度，但仍未检测到可领取任务；如果 B 站页面显示已完成，请稍后再点领取")
            }
            return
        }

        let summary = "批量领取完成：新领取 \(newClaimed) 个，已领取过 \(alreadyClaimed) 个，失败 \(failed) 个"
        lastClaimSummary = summary
        let shouldNotify = isManual || newClaimed > 0 || hadNewFailure || (failed == 0 && alreadyClaimed > 0)
        emit("领奖", summary, level: failed > 0 ? "warning" : "info", notify: shouldNotify)
    }

    private func claimOneTask(client: any BilibiliWatchClient, upID: Int64, taskID: String, label: String) async throws -> Bool {
        let marker = "\(upID):\(taskID)"
        let claimDay = ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: currentBilibiliTimestamp()))
        if claimedMarkers.contains(marker) {
            claimableTaskIDs.remove(taskID)
            clearAutoClaimFailure(for: taskID)
            return true
        }
        let isActivity = claimableIsActivity.contains(taskID) || activityMetaByID[taskID] != nil
        var alreadyReceived = false
        do {
            try await claimWithRetry(label: label) {
                if isActivity {
                    try await client.claimActivityMissionReward(taskID: taskID)
                } else {
                    try await client.claimUserTaskRewards(upID: upID, taskID: taskID)
                }
            }
        } catch let error as BilibiliAPIError where error.isAlreadyClaimed {
            alreadyReceived = true
        }
        clearAutoClaimFailure(for: taskID)
        if ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: currentBilibiliTimestamp())) == claimDay {
            claimedMarkers.insert(marker)
            claimableTaskIDs.remove(taskID)
            completedUnreceivedTaskIDs.remove(taskID)
        }
        return alreadyReceived
    }

    private func claimWithRetry(label: String, submit: () async throws -> Void) async throws {
        for attempt in 1...3 {
            do {
                try await submit()
                return
            } catch let err as BilibiliAPIError where err.isRateLimited && attempt < 3 {
                emit("领奖", "B 站提示操作太快，\(Int(timing.claimRateLimitDelay)) 秒后自动重试：\(label)")
                try? await sleepFn(timing.claimRateLimitDelay)
                if stopRequested || Task.isCancelled {
                    throw BilibiliAPIError.invalidResponse("已停止，未继续领取")
                }
            }
        }
    }

    private func checkExplicitManualTaskIDs(
        client: any BilibiliWatchClient,
        upID: Int64,
        announceClaimable: Bool,
        expectedSessionGeneration: UInt64? = nil
    ) async -> Bool {
        let manual = options.manualTaskIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !manual.isEmpty else { return false }

        let coveredIDs = Set(allTasks.flatMap { [$0.rawTaskID, $0.parentTaskID].compactMap { $0 } })
        let uncovered = manual.filter { !coveredIDs.contains($0) && !claimableTaskIDs.contains($0) }
        guard !uncovered.isEmpty else { return false }

        var anyClaimable = false
        var mergedNodes = allTasks
        var newlyClaimableCount = 0

        for taskID in uncovered {
            if stopRequested || loginExpired || Task.isCancelled || isSessionStale(expectedSessionGeneration) { break }
            do {
                let nodes = try await client.getUserTaskProgress(upID: upID, taskID: taskID)
                guard !isSessionStale(expectedSessionGeneration) else { return false }
                guard !nodes.isEmpty else { continue }
                for node in nodes {
                    if let idx = mergedNodes.firstIndex(where: { $0.id == node.id }) {
                        mergedNodes[idx] = node
                    } else {
                        mergedNodes.append(node)
                    }
                    let targetID = node.rawTaskID ?? taskID
                    if node.isClaimable && !claimedMarkers.contains("\(upID):\(targetID)") {
                        if claimableTaskIDs.insert(targetID).inserted {
                            newlyClaimableCount += 1
                        }
                        anyClaimable = true
                    }
                }
            } catch {
                if error is CancellationError || isSessionStale(expectedSessionGeneration) { return false }
                if isLoginExpiredError(error) {
                    markLoginExpired(message: friendlyError(error))
                    return false
                }
                emit("奖励", "手动任务 \(taskID) 查询失败：\(friendlyError(error))")
            }
        }

        if mergedNodes != allTasks {
            allTasks = mergedNodes
            focusedGroup = ActivityParser.focusTaskNodes(
                mergedNodes, nowTimestamp: currentBilibiliTimestamp(), manualStageLabel: options.manualStageLabel
            )
            lastTaskSync = Date()
        }
        if announceClaimable && newlyClaimableCount > 0 {
            if options.autoClaim {
                emit("领奖", "检测到 \(newlyClaimableCount) 个手动任务奖励可领取，正在自动领取", notify: true)
            } else {
                emit("领奖", "检测到 \(newlyClaimableCount) 个手动任务奖励可领取，请点击“立即领奖”", notify: true)
            }
        }
        return anyClaimable
    }

    private func refreshClaimableTasks(
        client: any BilibiliWatchClient,
        upID: Int64,
        announceClaimable: Bool,
        logRefresh: Bool
    ) async -> Bool {
        if logRefresh { emit("领奖", "领取前刷新任务进度") }
        _ = await checkActivityTaskProgress(client: client, announceClaimable: announceClaimable)
        guard !loginExpired else { return false }
        _ = await checkGenericUserTasks(client: client, upID: upID, announceClaimable: announceClaimable)
        guard !loginExpired else { return false }
        let explicitFound = await checkExplicitManualTaskIDs(client: client, upID: upID, announceClaimable: announceClaimable)
        guard !loginExpired else { return false }
        let hasActivityTasks = !activityTrackingIDs.isEmpty
        let available = lastActivityProgressAvailable || (!hasActivityTasks && lastGenericProgressAvailable) || explicitFound
        recordTaskMonitorHealth(available: available)
        return available
    }

    // MARK: - Helpers

    private func claimTaskLabel(_ taskID: String) -> String {
        if let meta = activityMetaByID[taskID] {
            return meta.displayName
        }
        if let node = allTasks.first(where: { $0.rawTaskID == taskID || $0.id == taskID }) {
            return node.displayName
        }
        return "活动任务 \(taskID)"
    }

    private func currentBilibiliTimestamp() -> TimeInterval {
        Date().timeIntervalSince1970 + (bilibiliTimeOffset ?? 0)
    }

    private func buildSummaryText(
        total: Int,
        accepted: Int,
        starting: Int,
        reconnecting: Int,
        retrying: Int,
        waiting: Int,
        failed: Int,
        rate: Double?,
        sessionAverageRate: Double?
    ) -> String {
        if networkOffline {
            return "网络已断开，等待恢复后自动重连"
        }
        if isWaitingForLive && accepted == 0 && failed == 0 {
            return "等待开播 · 开播后自动启动 \(total) 路"
        }
        var parts = ["\(accepted) / \(total) 路在线"]
        if let rate {
            if rate <= 0 {
                parts.append("暂未检测到新增时长")
            } else {
                parts.append(String(format: "约 %.1fx", rate))
            }
        } else {
            parts.append("正在统计速度")
        }
        if let avg = sessionAverageRate, avg > 0 {
            parts.append(String(format: "本轮均 %.1fx", avg))
        }
        if starting > 0 { parts.append("\(starting) 路连接中") }
        if reconnecting > 0 { parts.append("\(reconnecting) 路重连中") }
        if retrying > 0 { parts.append("\(retrying) 路重试中") }
        if waiting > 0 { parts.append("等待开播") }
        if failed > 0 { parts.append("\(failed) 路异常") }
        return parts.joined(separator: " · ")
    }

    private func interruptibleSleep(_ seconds: TimeInterval) async -> Bool {
        guard !stopRequested && !Task.isCancelled else { return false }
        let id = UUID()
        let sleeper = Task { [sleepFn] in
            try await sleepFn(seconds)
        }
        activeSleepTasks[id] = sleeper
        defer { activeSleepTasks.removeValue(forKey: id) }
        do {
            try await withTaskCancellationHandler {
                try await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
            return !stopRequested && !Task.isCancelled
        } catch {
            return !stopRequested && !Task.isCancelled
        }
    }

    private func waitWhileNetworkOffline() async {
        while networkOffline && !stopRequested && !Task.isCancelled {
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

    private func cancelAllActiveSleeps() {
        for task in activeSleepTasks.values {
            task.cancel()
        }
        activeSleepTasks.removeAll()
    }

    private func cancelAllOfflineWaits() {
        for task in offlineWaitTasks.values {
            task.cancel()
        }
        offlineWaitTasks.removeAll()
    }

    private func logRoomIfNeeded(_ room: RoomInfo) {
        guard room.roomID > 0 else {
            emit("挂宝", room.message)
            return
        }
        let key = "\(room.roomID)|\(room.liveStatus)|\(room.title)|\(room.anchor)"
        guard key != lastRoomLogKey else { return }
        lastRoomLogKey = key
        let anchor = room.anchor.isEmpty ? "" : " · 主播 \(room.anchor)"
        emit("挂宝", "\(room.title)（\(room.roomID)）\(room.message)\(anchor)")
    }

    static func friendlyError(_ error: Error) -> String {
        if let api = error as? BilibiliAPIError { return api.friendlyDescription }
        if let urlErr = error as? URLError, urlErr.code == .timedOut {
            return "网络超时，程序稍后会自动重试"
        }
        return BilibiliSigning.redactSecrets(error.localizedDescription)
    }

    private func friendlyError(_ error: Error) -> String {
        Self.friendlyError(error)
    }

    private func emit(_ category: String, _ message: String, level: String = "info", notify: Bool = false) {
        events.append(WatchLogEvent(category: category, message: message, level: level, notify: notify))
        if events.count > 500 { events.removeFirst(events.count - 500) }
    }
}

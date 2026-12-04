import Foundation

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
        manualStageLabel: String? = nil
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
    public let heartbeatCount: Int
    public let startedAt: Date?
    public let localElapsedMinutes: Double
    public let serverCreditRate: Double?
    public let summaryText: String
    public let allTasks: [ActivityTaskNode]
    public let focusedGroup: FocusedTaskGroup?
    public let lastTaskSync: Date?
    public let taskMonitorDegraded: Bool
    public let claiming: Bool
    public let lastClaimSummary: String?
    public let loginExpired: Bool
    public let issue: String?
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
        clockOffsetNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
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

/// Multi-threaded headless watch guard + decoupled task monitor + serialized batch claimer for one Bilibili account.
public actor LiveWatcher {
    public typealias ClientFactory = @Sendable (_ cookie: String, _ isWatchRoute: Bool) -> any BilibiliWatchClient
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    private var options: WatchOptions
    public var configuredThreads: Int { options.watchThreads }
    private let timing: WatchTimingConfig
    private let clientFactory: ClientFactory
    private let sleepFn: Sleeper
    private let connectionStartPacer: ConnectionStartPacer

    private var runningState = false
    private var stopRequested = false
    private var loginExpired = false
    private var room: RoomInfo?
    private var lastUpID: Int64?

    private var mainTask: Task<Void, Never>?
    private var watchTasks: [Task<Void, Never>] = []
    private var taskMonitorTask: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?
    private var stoppingTasks: [Task<Void, Never>] = []

    private var workerStatuses: [Int: WatchWorkerStatus] = [:]
    private var heartbeatCount = 0
    private var startedAt: Date?
    private var stoppedAt: Date?

    // Activity & task state
    private var activityTrackingIDs: [String] = []
    private var activityMetaByID: [String: ActivityTaskNode] = [:]
    private var nextDiscoveryAt: TimeInterval = 0
    private var bilibiliTimeOffset: TimeInterval?
    private var allTasks: [ActivityTaskNode] = []
    private var focusedGroup: FocusedTaskGroup?
    private var lastTaskSync: Date?
    private var progressDay: Date?
    private var lastTaskSummarySignature: String = ""
    private var lastProgressSignature: String = ""

    // Server credit rate (rolling window)
    private var serverProgressSamples: [(time: TimeInterval, score: Double)] = []
    private var serverProgressMaxScore: Double?

    // Task monitor health & degradation
    private var taskMonitorFailures = 0
    private var taskMonitorDegraded = false
    private var lastActivityProgressAvailable = false
    private var lastGenericProgressAvailable = false

    // Claiming state
    private var claimedMarkers = Set<String>()
    private var claimableTaskIDs = Set<String>()
    private var claimableIsActivity = Set<String>()
    private var completedUnreceivedTaskIDs = Set<String>()
    private var claimableGeneral = false
    private var generalClaimSuppressed = false
    private var autoClaimHasPendingTasks: Bool?
    private var autoClaimWaitNoticeShown = false
    private var lastClaimSummary: String?
    private var issue: String?

    private var lastRoomLogKey = ""
    private var events: [WatchLogEvent] = []

    public init(
        options: WatchOptions,
        timing: WatchTimingConfig = .standard,
        clientFactory: @escaping ClientFactory = { cookie, _ in LiveBilibiliClient(cookieHeader: cookie) },
        sleep: @escaping Sleeper = { seconds in
            guard seconds > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.init(options: options, timing: timing, clientFactory: clientFactory, sleep: sleep,
                  connectionStartPacer: ConnectionStartPacer(interval: timing.watchStartInterval, now: timing.clockOffsetNow, sleep: sleep))
    }

    init(
        options: WatchOptions,
        timing: WatchTimingConfig,
        clientFactory: @escaping ClientFactory,
        sleep: @escaping Sleeper,
        connectionStartPacer: ConnectionStartPacer
    ) {
        self.options = options
        self.timing = timing
        self.clientFactory = clientFactory
        self.sleepFn = sleep
        self.connectionStartPacer = connectionStartPacer
    }

    public func start() {
        guard !runningState else {
            emit("挂宝", "已经在运行中")
            return
        }
        stopRequested = false
        runningState = true
        loginExpired = false
        issue = nil
        heartbeatCount = 0
        startedAt = nil
        stoppedAt = nil
        serverProgressSamples = []
        serverProgressMaxScore = nil
        taskMonitorFailures = 0
        taskMonitorDegraded = false
        watchTasks = []
        workerStatuses = Dictionary(uniqueKeysWithValues: (1...options.watchThreads).map { id in
            (id, WatchWorkerStatus(accountID: options.accountID, accountName: options.accountName, workerID: id, state: .starting))
        })

        mainTask = Task { [weak self] in
            guard let self else { return }
            await self.runGuardLoop()
        }
    }

    public func stop() {
        stopRequested = true
        if startedAt != nil && stoppedAt == nil {
            stoppedAt = Date()
        }
        stoppingTasks += [mainTask, taskMonitorTask].compactMap { $0 } + watchTasks
        mainTask?.cancel()
        mainTask = nil
        for task in watchTasks { task.cancel() }
        watchTasks.removeAll()
        taskMonitorTask?.cancel()
        taskMonitorTask = nil
        claimTask?.cancel()
        runningState = false
        emit("挂宝", "正在停止挂宝")
    }

    public func waitForStop(timeout: TimeInterval = 2.0) async -> Bool {
        let tasksToWait = stoppingTasks + [mainTask, taskMonitorTask, claimTask].compactMap { $0 } + watchTasks
        stoppingTasks.removeAll()
        guard !tasksToWait.isEmpty else { return !runningState }
        let completed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for t in tasksToWait {
                    await t.value
                }
                return true
            }
            group.addTask { [sleepFn] in
                try? await sleepFn(max(0.01, timeout))
                return false
            }
            let first = await group.next() ?? true
            group.cancelAll()
            return first
        }
        return completed && !runningState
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
        let hasClaimable = !claimableTaskIDs.isEmpty || claimableGeneral
        if autoClaimHasPendingTasks == true {
            autoClaimWaitNoticeShown = true
            emit("领奖", "自动领取已开启：将等待当前所有观看任务完成后统一领取")
            return
        }
        autoClaimWaitNoticeShown = false
        emit("领奖", "自动领取已开启：检测到全部任务完成后会自动领取")
        if hasClaimable && runningState {
            startAutoClaimIfNeeded()
        }
    }

    public func claimCompletedTasks() {
        startClaimTask(.batch, logIfRunning: true)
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
            if let info = try? await client.getRoomInfo(roomID: options.roomID), info.anchorUID > 0 {
                room = info
                upID = info.anchorUID
                lastUpID = upID
            }
        }
        guard !stopRequested, !Task.isCancelled else { return }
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
            emit("领奖", msg, level: "warning", notify: true)
        }

        if !stopRequested, !Task.isCancelled {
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
            emit("奖励", "刷新进度失败：\(friendlyError(error))")
        }
    }

    public func rediscoverTasksOnce() async {
        activityTrackingIDs = []
        activityMetaByID = [:]
        claimableTaskIDs = []
        completedUnreceivedTaskIDs = []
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
            rate: rate
        )

        return AccountWatchSnapshot(
            accountID: options.accountID,
            accountName: options.accountName,
            running: runningState,
            room: room,
            workers: workers,
            configuredThreads: options.watchThreads,
            acceptedCount: accepted,
            heartbeatCount: heartbeatCount,
            startedAt: startedAt,
            localElapsedMinutes: elapsed,
            serverCreditRate: rate,
            summaryText: summary,
            allTasks: allTasks,
            focusedGroup: focusedGroup,
            lastTaskSync: lastTaskSync,
            taskMonitorDegraded: taskMonitorDegraded,
            claiming: claimTask != nil,
            lastClaimSummary: lastClaimSummary,
            loginExpired: loginExpired,
            issue: issue
        )
    }

    // MARK: - Main Guard & Watch Workers

    private func runGuardLoop() async {
        let client = clientFactory(options.cookie, false)
        defer {
            Task { await client.close() }
            runningState = false
        }

        // Verify login first
        while !stopRequested && !Task.isCancelled {
            do {
                let info = try await client.checkLogin()
                if !info.loggedIn {
                    loginExpired = true
                    issue = info.message
                    emit("账号", info.message, level: "error", notify: true)
                    return
                }
                emit("账号", "已确认账号：\(info.uname)")
                break
            } catch {
                if error is CancellationError || stopRequested { return }
                emit("账号", "账号状态检查暂不可用，稍后自动重试：\(friendlyError(error))")
                try? await sleepFn(10)
            }
        }

        var watchStarted = false
        while !stopRequested && !Task.isCancelled {
            do {
                let roomInfo = try await client.getRoomInfo(roomID: options.roomID)
                self.room = roomInfo
                if roomInfo.anchorUID > 0 { self.lastUpID = roomInfo.anchorUID }
                logRoomIfNeeded(roomInfo)

                if roomInfo.roomID > 0 && !watchStarted {
                    startWatchWorkers(initialRoom: roomInfo)
                    watchStarted = true
                    emit("挂宝", "已开启后台挂宝（\(options.watchThreads) 路并发），奖励同步独立运行", notify: true)
                }
                if watchStarted && taskMonitorTask == nil {
                    taskMonitorTask = Task { [weak self] in
                        guard let self else { return }
                        await self.runTaskMonitorLoop()
                    }
                }
            } catch {
                if error is CancellationError || stopRequested { return }
                emit("挂宝", "直播间状态更新失败：\(friendlyError(error))")
            }

            try? await sleepFn(TimeInterval(options.checkInterval))
        }
    }

    private func startWatchWorkers(initialRoom: RoomInfo) {
        watchTasks.removeAll()
        for workerID in 1...options.watchThreads {
            let task = Task { [weak self] in
                guard let self else { return }
                await self.runWatchWorker(workerID: workerID, initialRoom: initialRoom)
            }
            watchTasks.append(task)
        }
    }

    private func runWatchWorker(workerID: Int, initialRoom: RoomInfo) async {
        guard !stopRequested && !Task.isCancelled else { return }

        var routeClient: (any BilibiliWatchClient)?
        defer {
            if let c = routeClient {
                Task { await c.close() }
            }
        }

        var currentRoom = initialRoom
        while !stopRequested && !Task.isCancelled {
            if let latest = self.room, latest.roomID > 0, latest.roomID == currentRoom.roomID || currentRoom.roomID <= 0 {
                currentRoom = latest
            }

            // Defer allocating per-route URLSession until the room is confirmed live.
            if currentRoom.roomID > 0 && !currentRoom.isLive {
                if let c = routeClient {
                    await c.close()
                    routeClient = nil
                }
                setWorkerStatus(workerID, .waitingLive, message: "直播间未开播，开播后自动开始")
                try? await sleepFn(timing.waitingLiveRetry)
                continue
            }

            do {
                try await connectionStartPacer.waitForTurn(accountID: options.accountID)
                guard !stopRequested && !Task.isCancelled else { return }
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
                }

                guard currentRoom.roomID > 0 else {
                    setWorkerStatus(workerID, .temporaryFailure, message: currentRoom.message)
                    try? await sleepFn(20)
                    continue
                }
                guard currentRoom.isLive else {
                    await client.close()
                    routeClient = nil
                    setWorkerStatus(workerID, .waitingLive, message: "直播间未开播，开播后自动开始")
                    try? await sleepFn(timing.waitingLiveRetry)
                    continue
                }

                setWorkerStatus(workerID, .watching, message: "正在进入直播间")

                var sessionState = try await startHeartbeatSession(client: client, room: currentRoom)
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
                try await sleepFn(TimeInterval(sessionState.interval))

                while !stopRequested && !Task.isCancelled {
                    if let latest = self.room, latest.roomID == currentRoom.roomID {
                        currentRoom = latest
                        if !currentRoom.isLive { break }
                    }
                    sessionState = try await continueHeartbeatSession(client: client, room: currentRoom, state: sessionState)
                    recordHeartbeatSuccess()
                    setWorkerStatus(
                        workerID,
                        .normal,
                        interval: sessionState.interval,
                        message: "挂机中"
                    )
                    try await sleepFn(TimeInterval(sessionState.interval))
                }
            } catch {
                if error is CancellationError || stopRequested { return }
                let msg = friendlyError(error)
                setWorkerStatus(workerID, .temporaryFailure, message: msg)
                if options.watchThreads <= 5 {
                    emit("挂宝", "通道 #\(workerID) 连接中断：\(msg)，稍后自动重连")
                }
                if let client = routeClient { await client.close() }
                routeClient = nil
                try? await sleepFn(timing.reconnectBackoff)
            }
        }
    }

    private func startHeartbeatSession(client: any BilibiliWatchClient, room: RoomInfo) async throws -> HeartbeatSessionState {
        // Strictly match upstream order: roomEntryAction -> getInfoByRoom -> x25Kn/E
        try await client.roomEntryAction(room: room)
        let traceRoom = try await client.getRoomInfo(roomID: String(room.roomID))
        guard traceRoom.roomID > 0 else {
            throw BilibiliAPIError.invalidResponse(traceRoom.message.isEmpty ? "获取直播间信息失败" : traceRoom.message)
        }
        guard traceRoom.isLive else {
            throw BilibiliAPIError.invalidResponse("房间 \(traceRoom.roomID) 当前未开播")
        }
        guard traceRoom.anchorUID > 0, traceRoom.parentAreaID > 0, traceRoom.areaID > 0 else {
            throw BilibiliAPIError.invalidResponse("直播间信息暂不完整，稍后重试")
        }
        let response = try await client.enterRoomHeartbeat(room: traceRoom)
        return try validateHeartbeatValues(response, fallback: nil, sequence: 1)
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
        heartbeatCount += 1
    }

    // MARK: - Decoupled Task Monitor

    private func runTaskMonitorLoop() async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }

        while !stopRequested && !Task.isCancelled {
            if let upID = lastUpID, upID > 0 {
                await pollTaskFeatures(client: client, upID: upID)
            }
            try? await sleepFn(TimeInterval(options.checkInterval))
        }
    }

    private func pollTaskFeatures(client: any BilibiliWatchClient, upID: Int64) async {
        let foundActivity = await checkActivityTaskProgress(client: client, announceClaimable: true)
        let activityAvailable = lastActivityProgressAvailable
        let hasActivityTasks = !activityTrackingIDs.isEmpty

        let shouldCheckGeneric = !hasActivityTasks || !activityAvailable
        var foundGeneric = false
        if shouldCheckGeneric {
            foundGeneric = await checkGenericUserTasks(client: client, upID: upID, announceClaimable: true)
        }
        let genericAvailable = shouldCheckGeneric ? lastGenericProgressAvailable : false
        let foundExplicit = await checkExplicitManualTaskIDs(client: client, upID: upID, announceClaimable: true)
        recordTaskMonitorHealth(available: activityAvailable || (!hasActivityTasks && genericAvailable) || foundExplicit)

        if options.autoClaim && (foundActivity || foundGeneric || foundExplicit) {
            if autoClaimHasPendingTasks == true {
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
        taskMonitorFailures += 1
        if taskMonitorFailures >= timing.taskMonitorFailureThreshold && !taskMonitorDegraded {
            taskMonitorDegraded = true
            emit("奖励", "活动进度接口暂不可用，后台挂宝仍在继续，可先在活动页手动查看或领奖")
        }
    }

    private func discoverActivityTaskIDsIfDue(client: any BilibiliWatchClient, force: Bool) async -> [String] {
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
            activityTrackingIDs = discovery.trackingTaskIDs
            var meta: [String: ActivityTaskNode] = [:]
            for node in discovery.tasks {
                meta[node.id] = node
                if let p = node.parentTaskID, meta[p] == nil {
                    meta[p] = node
                }
            }
            activityMetaByID = meta
            if Set(discovery.trackingTaskIDs) != previousIDs && !discovery.trackingTaskIDs.isEmpty {
                emit("奖励", "已识别到活动奖励（共 \(discovery.tasks.count) 项），将自动同步进度")
            }
            nextDiscoveryAt = timing.clockOffsetNow() + (discovery.trackingTaskIDs.isEmpty ? timing.discoveryRetryTTL : timing.discoverySuccessTTL)
            return discovery.trackingTaskIDs
        } catch {
            if error is CancellationError { return activityTrackingIDs }
            emit("奖励", "暂未读取到活动任务，稍后会自动重试：\(friendlyError(error))")
            nextDiscoveryAt = timing.clockOffsetNow() + timing.discoveryRetryTTL
            return activityTrackingIDs
        }
    }

    private func checkActivityTaskProgress(client: any BilibiliWatchClient, announceClaimable: Bool) async -> Bool {
        lastActivityProgressAvailable = false
        let discovered = await discoverActivityTaskIDsIfDue(client: client, force: false)
        var taskIDs: [String] = []
        var seen = Set<String>()
        for id in (discovered.isEmpty ? options.manualTaskIDs : discovered) + options.manualTaskIDs {
            if !id.isEmpty && seen.insert(id).inserted { taskIDs.append(id) }
        }
        guard !taskIDs.isEmpty else { return false }

        do {
            let (rawNodes, trackingIDs, serverTime) = try await client.getActivityTaskProgress(taskIDs: taskIDs)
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
            if !(error is CancellationError) {
                emit("奖励", "同步活动进度失败：\(friendlyError(error))")
            }
            return false
        }
    }

    private func checkGenericUserTasks(
        client: any BilibiliWatchClient,
        upID: Int64,
        announceClaimable: Bool
    ) async -> Bool {
        lastGenericProgressAvailable = false
        do {
            let nodes = try await client.getUserTaskProgress(upID: upID, taskID: nil)
            guard !nodes.isEmpty else { return false }
            let nowTs = currentBilibiliTimestamp()
            let focus = ActivityParser.focusTaskNodes(nodes, nowTimestamp: nowTs)
            lastGenericProgressAvailable = focus.hasReportedProgress
            if !activityTrackingIDs.isEmpty || allTasks.contains(where: \.isActivityTask) {
                let activityIDs = Set(allTasks.filter(\.isActivityTask).map(\.id))
                return updateClaimableTasks(
                    from: nodes.filter { !activityIDs.contains($0.id) },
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
            if !(error is CancellationError) {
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
                claimableGeneral = false
                generalClaimSuppressed = false
            }
            progressDay = day
            lastTaskSync = nil
            lastTaskSummarySignature = ""
            lastProgressSignature = ""
            serverProgressSamples.removeAll()
            serverProgressMaxScore = nil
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
        let newlyCompletedUnreceived = Set(rewardCandidates.filter { $0.isProgressFull && !$0.isReceived }.map(\.id))
        let appearedIDs = Set(rewardCandidates.map(\.id))
        completedUnreceivedTaskIDs.subtract(appearedIDs)
        completedUnreceivedTaskIDs.formUnion(newlyCompletedUnreceived)

        let previousClaimable = claimableTaskIDs
        let claimableNodes = rewardCandidates.filter { $0.isClaimable && (upKeyPrefix.isEmpty || !claimedMarkers.contains("\(upKeyPrefix)\($0.id)")) }
        let newClaimableIDs = Set(claimableNodes.map(\.id))
        claimableTaskIDs.subtract(appearedIDs.subtracting(newClaimableIDs))
        claimableTaskIDs.formUnion(newClaimableIDs)
        for node in claimableNodes where node.isActivityTask {
            claimableIsActivity.insert(node.id)
        }

        let newlyClaimable = claimableNodes.filter { !previousClaimable.contains($0.id) }
        if announceClaimable && !newlyClaimable.isEmpty {
            let count = newlyClaimable.count
            if options.autoClaim {
                if autoClaimHasPendingTasks == true {
                    emit("领奖", "检测到 \(count) 个奖励可以领取；自动领取将等待所有观看任务完成后统一进行", notify: true)
                } else {
                    emit("领奖", "检测到 \(count) 个奖励可以领取，正在排队领取", notify: true)
                }
            } else {
                emit("领奖", "检测到 \(count) 个奖励可以领取；自动领取已关闭，请点击“立即领奖”", notify: true)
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

    // MARK: - Reward Claiming

    private enum ClaimRequest {
        case batch
        case single(id: String, isActivity: Bool?)
    }

    private func startAutoClaimIfNeeded() {
        startClaimTask(.batch, logIfRunning: false)
    }

    @discardableResult
    private func startClaimTask(_ request: ClaimRequest, logIfRunning: Bool) -> Task<Void, Never>? {
        guard !stopRequested, !Task.isCancelled else { return nil }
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
        guard !stopRequested, !Task.isCancelled else { return }
        switch request {
        case .batch:
            await runBatchClaim()
        case let .single(id, isActivity):
            await runSingleClaim(taskID: id, isActivityTask: isActivity)
        }
    }

    public func awaitClaimForTest() async {
        await claimTask?.value
    }

    private func runBatchClaim() async {
        let client = clientFactory(options.cookie, false)
        defer { Task { await client.close() } }

        var upID = lastUpID
        if upID == nil || upID == 0 {
            if let info = try? await client.getRoomInfo(roomID: options.roomID), info.anchorUID > 0 {
                self.room = info
                upID = info.anchorUID
                self.lastUpID = upID
            }
        }
        guard let upID, upID > 0 else {
            emit("领奖", "缺少主播 UID，暂时无法领取")
            return
        }

        guard !stopRequested, !Task.isCancelled else { return }
        let progressAvailable = await refreshClaimableTasks(client: client, upID: upID, announceClaimable: false, logRefresh: true)
        var attempted = Set<String>()
        var generalAttempted = false
        var started = false
        var newClaimed = 0
        var alreadyClaimed = 0
        var failed = 0
        var pass = 0

        while pass < 100 && !stopRequested && !Task.isCancelled {
            let pendingIDs = claimableTaskIDs.subtracting(attempted).sorted()
            let claimGeneral = claimableGeneral && !generalAttempted
            guard !pendingIDs.isEmpty || claimGeneral else { break }

            if !started {
                emit("领奖", "开始批量领奖")
                started = true
            }

            if claimGeneral {
                generalAttempted = true
                do {
                    try await client.claimUserTaskRewards(upID: upID, taskID: nil)
                    claimableGeneral = false
                    generalClaimSuppressed = true
                    newClaimed += 1
                } catch let err as BilibiliAPIError where err.isAlreadyClaimed {
                    claimableGeneral = false
                    generalClaimSuppressed = true
                    alreadyClaimed += 1
                } catch {
                    failed += 1
                    emit("领奖", "领取失败：通用奖励：\(friendlyError(error))")
                }
            }

            for (index, taskID) in pendingIDs.enumerated() {
                if stopRequested || Task.isCancelled { break }
                attempted.insert(taskID)
                let label = claimTaskLabel(taskID)
                do {
                    let wasAlready = try await claimOneTask(client: client, upID: upID, taskID: taskID, label: label)
                    if wasAlready { alreadyClaimed += 1 } else { newClaimed += 1 }
                } catch {
                    failed += 1
                    emit("领奖", "领取失败：\(label)：\(friendlyError(error))")
                }
                if index < pendingIDs.count - 1 && timing.claimSubmitDelay > 0 {
                    try? await sleepFn(timing.claimSubmitDelay)
                }
            }

            pass += 1
            if stopRequested || Task.isCancelled { break }

            var mayUnlockMore = completedUnreceivedTaskIDs.contains { id in
                !attempted.contains(id) && !claimedMarkers.contains("\(upID):\(id)")
            }
            let attempts = mayUnlockMore ? 3 : 1
            for _ in 0..<attempts {
                if mayUnlockMore && timing.claimSubmitDelay > 0 {
                    try? await sleepFn(timing.claimSubmitDelay)
                }
                _ = await refreshClaimableTasks(client: client, upID: upID, announceClaimable: false, logRefresh: false)
                if !claimableTaskIDs.subtracting(attempted).isEmpty { break }
                mayUnlockMore = completedUnreceivedTaskIDs.contains { id in
                    !attempted.contains(id) && !claimedMarkers.contains("\(upID):\(id)")
                }
                if !mayUnlockMore { break }
            }
        }

        if !started {
            if !progressAvailable {
                emit("领奖", "自动识别领奖暂不可用；观看计时不受影响，请打开 B 站活动页面手动领取")
            } else {
                emit("领奖", "已刷新任务进度，但仍未检测到可领取任务；如果 B 站页面显示已完成，请稍后再点领取")
            }
            return
        }

        let summary = "批量领取完成：新领取 \(newClaimed) 个，已领取过 \(alreadyClaimed) 个，失败 \(failed) 个"
        lastClaimSummary = summary
        emit("领奖", summary, level: failed > 0 ? "warning" : "info", notify: true)
    }

    private func claimOneTask(client: any BilibiliWatchClient, upID: Int64, taskID: String, label: String) async throws -> Bool {
        let marker = "\(upID):\(taskID)"
        let claimDay = ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: currentBilibiliTimestamp()))
        if claimedMarkers.contains(marker) {
            claimableTaskIDs.remove(taskID)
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
        announceClaimable: Bool
    ) async -> Bool {
        let manual = options.manualTaskIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !manual.isEmpty else { return false }

        let coveredIDs = Set(allTasks.flatMap { [$0.id, $0.parentTaskID].compactMap { $0 } })
        let uncovered = manual.filter { !coveredIDs.contains($0) && !claimableTaskIDs.contains($0) }
        guard !uncovered.isEmpty else { return false }

        var anyClaimable = false
        var mergedNodes = allTasks
        var newlyClaimableCount = 0

        for taskID in uncovered {
            if stopRequested || Task.isCancelled { break }
            do {
                let nodes = try await client.getUserTaskProgress(upID: upID, taskID: taskID)
                guard !nodes.isEmpty else { continue }
                for node in nodes {
                    if let idx = mergedNodes.firstIndex(where: { $0.id == node.id }) {
                        mergedNodes[idx] = node
                    } else {
                        mergedNodes.append(node)
                    }
                    if node.isClaimable && !claimedMarkers.contains("\(upID):\(node.id)") {
                        let targetID = node.id.isEmpty ? taskID : node.id
                        if claimableTaskIDs.insert(targetID).inserted {
                            newlyClaimableCount += 1
                        }
                        anyClaimable = true
                    }
                }
            } catch {
                if !(error is CancellationError) {
                    emit("奖励", "手动任务 \(taskID) 查询失败：\(friendlyError(error))")
                }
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
        _ = await checkGenericUserTasks(client: client, upID: upID, announceClaimable: announceClaimable)
        let explicitFound = await checkExplicitManualTaskIDs(client: client, upID: upID, announceClaimable: announceClaimable)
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
        if let node = allTasks.first(where: { $0.id == taskID }) {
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
        rate: Double?
    ) -> String {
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
        if starting > 0 { parts.append("\(starting) 路连接中") }
        if reconnecting > 0 { parts.append("\(reconnecting) 路重连中") }
        if retrying > 0 { parts.append("\(retrying) 路重试中") }
        if waiting > 0 { parts.append("等待开播") }
        if failed > 0 { parts.append("\(failed) 路异常") }
        return parts.joined(separator: " · ")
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

    private func friendlyError(_ error: Error) -> String {
        if let api = error as? BilibiliAPIError { return api.friendlyDescription }
        if let urlErr = error as? URLError, urlErr.code == .timedOut {
            return "网络超时，程序稍后会自动重试"
        }
        return error.localizedDescription
    }

    private func emit(_ category: String, _ message: String, level: String = "info", notify: Bool = false) {
        events.append(WatchLogEvent(category: category, message: message, level: level, notify: notify))
        if events.count > 500 { events.removeFirst(events.count - 500) }
    }
}

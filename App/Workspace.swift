import AppKit
import Darwin
import DropsCore
import SwiftUI
import UserNotifications
import WebKit

enum SectionPage: String, CaseIterable, Identifiable {
    case activity = "挂宝"
    case accounts = "账号"
    case logs = "日志"

    var id: Self { self }
    var icon: String {
        switch self {
        case .activity: "sparkles"
        case .accounts: "person.2"
        case .logs: "text.alignleft"
        }
    }
}

struct RecentRoom: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var anchor: String
    var coverURL: URL?
}

struct OverallWatchProgress: Equatable {
    let current: Double
    let hasConfirmedProgress: Bool
    let target: Double
    let nextTarget: Double?
    let remaining: Double?
    let allCompleted: Bool
    let allClaimed: Bool
    let claimableCount: Int
    let receivedCount: Int
    let totalCount: Int

    static let empty = OverallWatchProgress(
        current: 0,
        hasConfirmedProgress: false,
        target: 0,
        nextTarget: nil,
        remaining: nil,
        allCompleted: false,
        allClaimed: false,
        claimableCount: 0,
        receivedCount: 0,
        totalCount: 0
    )
}

struct LogEntry: Identifiable, Sendable {
    let id = UUID()
    let date = Date()
    let category: String
    let message: String
    let level: String
    let accountID: Int64?
    let accountName: String?

    init(
        category: String,
        message: String,
        level: String = "info",
        accountID: Int64? = nil,
        accountName: String? = nil
    ) {
        self.category = category
        self.message = message
        self.level = level
        self.accountID = accountID
        self.accountName = accountName
    }
}

struct LastSessionSummary: Equatable, Sendable {
    let roomScopeKey: String
    let averageRate: Double
    let rateRange: ClosedRange<Double>?
    let activeMinutes: Double
    let accountCount: Int
    let completedAllRewards: Bool
    let finishedAt: Date

    var formattedRateText: String {
        String(format: "本轮均 %.1fx", averageRate)
    }

    var formattedSentenceText: String {
        if let range = rateRange, accountCount > 1, range.upperBound - range.lowerBound >= 0.15 {
            return String(format: "本轮平均约 %.1fx（各号 %.1f–%.1fx）", averageRate, range.lowerBound, range.upperBound)
        }
        return String(format: "本轮平均约 %.1fx", averageRate)
    }
}

struct AccountGuardSummary: Equatable, Sendable {
    let accountID: Int64
    let running: Bool
    let loginExpired: Bool
    let waitingForLive: Bool
    let networkOffline: Bool
    let activeWorkerCount: Int
    let targetWorkerCount: Int
    let claimableCount: Int
    let allClaimed: Bool
    let lastClaimSummary: String?
}

/// High-frequency watch-session telemetry isolated in its own `@Observable` so 1s heartbeats never re-render the rewards grid.
@MainActor @Observable
final class GuardTelemetryModel {
    var totalAccepted: Int = 0
    var totalConfiguredRoutes: Int = 0
    var activeAccountCount: Int = 0
    var perAccountConfiguredRoutes: Int? = nil
    var expiredAccountCount: Int = 0
    var networkBadgeText: String = "准备中"
    var summaryText: String = ""
    var maxLocalElapsedMinutes: Double = 0
    var maxActiveWatchMinutes: Double = 0
    var anyTaskMonitorDegraded: Bool = false
    var hasWorkers: Bool = false
    var isWaitingForLive: Bool = false
    var lastRoomCheckAt: Date? = nil
    var networkOffline: Bool = false
    var averageServerCreditRate: Double? = nil
    var sessionAverageCreditRate: Double? = nil
    var sessionAverageCreditRateRange: ClosedRange<Double>? = nil
    var accountSummaries: [Int64: String] = [:]
    var snapshotsByID: [Int64: AccountWatchSnapshot] = [:]

    var formattedSessionAverageTileDetail: String? {
        guard let avg = sessionAverageCreditRate, avg > 0 else { return nil }
        return String(format: "本轮均 %.1fx", avg)
    }

    var formattedSessionAverageTooltip: String? {
        guard let avg = sessionAverageCreditRate, avg > 0 else { return nil }
        if let range = sessionAverageCreditRateRange,
           range.upperBound - range.lowerBound >= 0.15 {
            return String(format: "当前为近 3 分钟实时速度；本轮整体平均 %.1fx（各号 %.1f–%.1fx，已排除等待开播与断网时长）", avg, range.lowerBound, range.upperBound)
        }
        return String(format: "当前为近 3 分钟实时速度；本轮整体平均 %.1fx（已排除等待开播与断网时长）", avg)
    }

    func seedConfigured(
        accountCount: Int,
        perAccountThreads: Int,
        isWaitingForLive: Bool = false,
        networkOffline: Bool = false
    ) {
        let safeCount = max(0, accountCount)
        let safeThreads = max(1, perAccountThreads)
        let total = safeCount * safeThreads
        if totalConfiguredRoutes != total { totalConfiguredRoutes = total }
        if activeAccountCount != safeCount { activeAccountCount = safeCount }
        let perAccount: Int? = safeCount > 0 ? safeThreads : nil
        if perAccountConfiguredRoutes != perAccount { perAccountConfiguredRoutes = perAccount }
        if expiredAccountCount != 0 { expiredAccountCount = 0 }
        if self.isWaitingForLive != isWaitingForLive { self.isWaitingForLive = isWaitingForLive }
        if self.networkOffline != networkOffline { self.networkOffline = networkOffline }
        if networkOffline {
            if networkBadgeText != "网络已断开" { networkBadgeText = "网络已断开" }
            if summaryText != "网络已断开，等待恢复后自动重连" { summaryText = "网络已断开，等待恢复后自动重连" }
        } else if isWaitingForLive {
            if networkBadgeText != "等待开播" { networkBadgeText = "等待开播" }
        }
    }

    func apply(_ snap: MultiAccountWatchSnapshot, preserveWaitingForLive: Bool = false) {
        if totalAccepted != snap.totalAccepted { totalAccepted = snap.totalAccepted }
        if totalConfiguredRoutes != snap.totalConfiguredRoutes { totalConfiguredRoutes = snap.totalConfiguredRoutes }
        if activeAccountCount != snap.activeAccountCount { activeAccountCount = snap.activeAccountCount }
        if perAccountConfiguredRoutes != snap.perAccountConfiguredRoutes { perAccountConfiguredRoutes = snap.perAccountConfiguredRoutes }
        if expiredAccountCount != snap.expiredAccountCount { expiredAccountCount = snap.expiredAccountCount }
        let effectiveWaiting = snap.isWaitingForLive || preserveWaitingForLive
        let effectiveBadge = (preserveWaitingForLive && !snap.networkOffline && snap.totalAccepted == 0)
            ? "等待开播"
            : snap.networkBadgeText
        if networkBadgeText != effectiveBadge { networkBadgeText = effectiveBadge }
        if summaryText != snap.summaryText { summaryText = snap.summaryText }
        let roundedElapsed = (snap.maxLocalElapsedMinutes * 10).rounded() / 10
        if maxLocalElapsedMinutes != roundedElapsed { maxLocalElapsedMinutes = roundedElapsed }
        let roundedActive = (snap.maxActiveWatchMinutes * 10).rounded() / 10
        if maxActiveWatchMinutes != roundedActive { maxActiveWatchMinutes = roundedActive }
        if anyTaskMonitorDegraded != snap.anyTaskMonitorDegraded { anyTaskMonitorDegraded = snap.anyTaskMonitorDegraded }
        let workersPresent = snap.totalConfiguredRoutes > 0 || !snap.accounts.isEmpty
        if hasWorkers != workersPresent { hasWorkers = workersPresent }
        if isWaitingForLive != effectiveWaiting { isWaitingForLive = effectiveWaiting }
        if lastRoomCheckAt != snap.lastRoomCheckAt { lastRoomCheckAt = snap.lastRoomCheckAt }
        if networkOffline != snap.networkOffline { networkOffline = snap.networkOffline }
        if averageServerCreditRate != snap.averageServerCreditRate { averageServerCreditRate = snap.averageServerCreditRate }
        if sessionAverageCreditRate != snap.sessionAverageCreditRate { sessionAverageCreditRate = snap.sessionAverageCreditRate }
        if sessionAverageCreditRateRange != snap.sessionAverageCreditRateRange { sessionAverageCreditRateRange = snap.sessionAverageCreditRateRange }

        var nextSummaries: [Int64: String] = [:]
        nextSummaries.reserveCapacity(snap.accounts.count)
        for acc in snap.accounts {
            if acc.loginExpired {
                nextSummaries[acc.accountID] = "登录已过期"
                continue
            }
            if acc.networkOffline {
                nextSummaries[acc.accountID] = "网络已断开"
                continue
            }
            if acc.isWaitingForLive {
                nextSummaries[acc.accountID] = "等待开播"
                continue
            }
            let ready = acc.allTasks.filter { !$0.isUtilityTimer && $0.isClaimable }.count
            if ready > 0 {
                nextSummaries[acc.accountID] = "挂宝中 · \(ready) 项可领"
            } else if let rate = acc.serverCreditRate, rate > 0 {
                if let avg = acc.sessionAverageCreditRate, avg > 0, abs(avg - rate) >= 0.05 {
                    nextSummaries[acc.accountID] = String(format: "在线 %d/%d · %.1fx（均 %.1fx）", acc.acceptedCount, acc.configuredThreads, rate, avg)
                } else {
                    nextSummaries[acc.accountID] = String(format: "在线 %d/%d · %.1fx", acc.acceptedCount, acc.configuredThreads, rate)
                }
            } else if let avg = acc.sessionAverageCreditRate, avg > 0 {
                nextSummaries[acc.accountID] = String(format: "在线 %d/%d · 均 %.1fx", acc.acceptedCount, acc.configuredThreads, avg)
            } else {
                nextSummaries[acc.accountID] = "在线 \(acc.acceptedCount)/\(acc.configuredThreads)"
            }
        }
        if accountSummaries != nextSummaries { accountSummaries = nextSummaries }
    }

    func reset() {
        if totalAccepted != 0 { totalAccepted = 0 }
        if totalConfiguredRoutes != 0 { totalConfiguredRoutes = 0 }
        if activeAccountCount != 0 { activeAccountCount = 0 }
        if perAccountConfiguredRoutes != nil { perAccountConfiguredRoutes = nil }
        if expiredAccountCount != 0 { expiredAccountCount = 0 }
        if networkBadgeText != "准备中" { networkBadgeText = "准备中" }
        if !summaryText.isEmpty { summaryText = "" }
        if maxLocalElapsedMinutes != 0 { maxLocalElapsedMinutes = 0 }
        if maxActiveWatchMinutes != 0 { maxActiveWatchMinutes = 0 }
        if anyTaskMonitorDegraded { anyTaskMonitorDegraded = false }
        if hasWorkers { hasWorkers = false }
        if isWaitingForLive { isWaitingForLive = false }
        if lastRoomCheckAt != nil { lastRoomCheckAt = nil }
        if networkOffline { networkOffline = false }
        if averageServerCreditRate != nil { averageServerCreditRate = nil }
        if sessionAverageCreditRate != nil { sessionAverageCreditRate = nil }
        if sessionAverageCreditRateRange != nil { sessionAverageCreditRateRange = nil }
        if !accountSummaries.isEmpty { accountSummaries = [:] }
        if !snapshotsByID.isEmpty { snapshotsByID = [:] }
    }
}

struct AccountSync: Equatable {
    var allTasks: [ActivityTaskNode] = []
    var focusedGroup: FocusedTaskGroup?
    var roomScopeKey: String = ""
    var lastSync: Date?
    var lastAttemptAt: Date?
    var issue: String?
    var syncing = false
    var claiming = false
    var taskMonitorDegraded = false

    // Cached derived reward models recomputed only when underlying tasks/focus change.
    var rewardTasks: [ActivityTaskNode] = []
    var stageGroups: [TaskStageGroup] = []
    var claimableCount: Int = 0
    var overallProgress: OverallWatchProgress = .empty

    mutating func applyTasks(_ newTasks: [ActivityTaskNode], focused: FocusedTaskGroup?, scopeKey: String) {
        if roomScopeKey == scopeKey && allTasks == newTasks && focusedGroup == focused {
            return
        }
        allTasks = newTasks
        focusedGroup = focused
        roomScopeKey = scopeKey

        let filteredRewards = ActivityParser.rewardNodes(from: newTasks)
        rewardTasks = filteredRewards
        stageGroups = ActivityParser.stageGroups(from: filteredRewards, focusedGroupLabel: focused?.groupLabel)
        let readyCount = filteredRewards.filter(\.isClaimable).count
        claimableCount = readyCount

        let activeTasks = focused?.nodes ?? filteredRewards
        let watchNodes = ActivityParser.watchProgressNodes(from: activeTasks)
        let pool = watchNodes.isEmpty ? activeTasks : watchNodes
        let confirmed = pool.compactMap(\.current).max()
        let current = confirmed ?? 0
        let targets = pool.compactMap(\.target).filter { $0 > 0 }.sorted()
        let maxTarget = targets.last ?? 0
        let nextTarget = targets.first { $0 > current }
        let remaining = confirmed.flatMap { value in nextTarget.map { max(0, $0 - value) } }
        let receivedCount = activeTasks.filter(\.isReceived).count
        let totalCount = activeTasks.count
        let allClaimed = !activeTasks.isEmpty && (focused?.allReceived == true || activeTasks.allSatisfy(\.isReceived))
        let allCompleted = maxTarget > 0 && current >= maxTarget
        overallProgress = OverallWatchProgress(
            current: current,
            hasConfirmedProgress: confirmed != nil,
            target: maxTarget,
            nextTarget: nextTarget,
            remaining: remaining,
            allCompleted: allCompleted,
            allClaimed: allClaimed,
            claimableCount: readyCount,
            receivedCount: receivedCount,
            totalCount: totalCount
        )
    }
}

@MainActor @Observable
final class Workspace {
    static let bilibiliCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ActivityParser.bilibiliTimeZone
        return calendar
    }()

    enum AutoStartMonitorMode: Equatable {
        case pollingForLive(scopeKey: String)
        case waitingForBoundary(key: String, targetDate: Date, stageLabel: String?)
    }

    @ObservationIgnored private var isInitializing = true
    @ObservationIgnored private var didPerformInitialStartup = false
    @ObservationIgnored var onActivateMainWindow: (() -> Void)?
    var page: SectionPage? = .activity
    var accounts: [Account] = []
    var selectedID: Int64? { didSet { if !isInitializing, selectedID != oldValue { switchAccount() } } }
    var roomInput = Bilibili.defaultRoom { didSet { if !isInitializing { prefs.set(roomInput, forKey: "room") } } }
    var taskInput = "" { didSet { if !isInitializing { prefs.set(taskInput, forKey: "taskIDs") } } }
    var activityInput = "" { didSet { if !isInitializing { prefs.set(activityInput, forKey: "activityURL") } } }
    let defaultPollSeconds = 10
    var watchThreads = 1 { didSet { if !isInitializing { prefs.set(watchThreads, forKey: "watchThreads") } } }
    var autoClaim = true {
        didSet {
            guard !isInitializing else { return }
            prefs.set(autoClaim, forKey: "autoClaim")
            autoClaimAttentionAccountIDs.removeAll()
            if let watcher = multiWatcher {
                let enabled = autoClaim
                Task { await watcher.setAutoClaim(enabled) }
            }
        }
    }
    let autoClaimPolicy: AutoClaimPolicy = .immediate
    var notificationPrefs = NotificationPreferences() {
        didSet {
            guard !isInitializing else { return }
            let enabledTurnedOn = notificationPrefs.enabled && !oldValue.enabled
            notificationPrefs.save(to: prefs)
            if enabledTurnedOn {
                requestNotificationAuthorization()
            }
        }
    }
    let autoStopWhenCompleted = true
    var autoStartOnLive = false {
        didSet {
            guard !isInitializing else { return }
            prefs.set(autoStartOnLive, forKey: "autoStartOnLive")
            prefs.set(autoStartOnLive, forKey: "autoStartNextStage")
            if autoStartOnLive {
                manuallyPausedAutoStartKey = nil
                if !guarding {
                    roomInfoStale = true
                }
                reconcileAutoStartMonitor(forceReschedule: true, checkImmediately: true)
            } else {
                manuallyPausedAutoStartKey = nil
                cancelAutoStartMonitor()
            }
        }
    }

    var roomInfo: RoomInfo?
    var recentRooms: [RecentRoom] = []
    private(set) var roomProfiles: [String: RoomActivityProfile] = [:]
    var isNetworkOffline = false
    private(set) var isNotificationDenied = false
    var syncedAccounts: Set<Int64> = []
    var accountSync: [Int64: AccountSync] = [:]
    var cookieHealthByID: [Int64: CookieHealth] = [:]
    var guarding = false
    var isMainWindowVisible = true
    private(set) var isMainWindowClosed = false
    let telemetry = GuardTelemetryModel()
    var guardStatusByID: [Int64: AccountGuardSummary] = [:]
    var lastSessionSummary: LastSessionSummary?
    var selectedRewardStage: String? = nil
    var manualStageSelection: (scope: String, label: String)?
    var oneShotClaiming = false
    var claimingAccountIDs: Set<Int64> = []
    var autoClaimAttentionAccountIDs: Set<Int64> = []
    var accountsClaimingSingle: Set<Int64> = []
    var accountsBeingRemoved: Set<Int64> = []
    var helpSheetPresented = false
    var aboutSheetPresented = false
    let updater = UpdateChecker()
    var logAccountFilterID: Int64? = nil

    var actionMessage: String?
    var message: String? {
        get { actionMessage ?? selectedAccountSync?.issue }
        set { actionMessage = newValue }
    }
    var refreshing = false

    // Optional in-app player & sheets
    var playback: SiteView?
    var mediaState: WKMediaPlaybackState = .none
    var mediaWaited = false
    var videoReadiness: Int?
    var playbackRoomID: String?
    var playerSheetPresented = false
    var reloginTargetAccountID: Int64?
    var login: LoginFlow? {
        didSet {
            guard !isInitializing, oldValue !== login else { return }
            if let oldFlow = oldValue {
                oldFlow.cancel()
                teardownSiteView(oldFlow.site)
            }
            if login == nil {
                reloginTargetAccountID = nil
            }
        }
    }
    var activity: SiteView? {
        didSet {
            guard !isInitializing, oldValue !== activity else { return }
            activityLoadTask?.cancel()
            activityLoadTask = nil
            teardownSiteView(oldValue)
        }
    }

    var logs: [LogEntry] = []
    var detectedIDs: [String] = []
    var statusByID: [Int64: String] = [:]
    var accountsNeedingLogin: Set<Int64> = []

    // Internal state shared across Workspace+*.swift extensions
    let prefs = UserDefaults.standard
    private let networkMonitor = NetworkPathMonitor()
    private let wakeObserver = SystemWakeObserver()
    @ObservationIgnored private let notificationDelegate = NotificationCenterDelegate()
    var multiWatcher: MultiAccountWatcher?
    var activeGuardAccountIDs: Set<Int64> = []
    var activeGuardRoomID: String?
    var activeGuardActivityURL: URL?
    var activeGuardManualTaskIDs: [String] = []
    var activeGuardStageLabel: String?
    var activeGuardThreads: Int = 1
    var accountGuardMutationTasks: [Int64: Task<Void, Never>] = [:]
    var accountGuardMutationTokens: [Int64: UInt64] = [:]
    var completedInSessionAccountIDs: Set<Int64> = []
    var guardSessionToken: UInt64 = 0
    var startGuardTask: Task<Void, Never>?
    private var sleepActivity: NSObjectProtocol?
    var consecutiveCompletedPollsByAccount: [Int64: Int] = [:]
    var sessionSuppressAutoStop = false

    var snapshotPollTask: Task<Void, Never>?
    @ObservationIgnored var snapshotPollWakeContinuation: (id: UUID, continuation: CheckedContinuation<Void, Never>)?
    @ObservationIgnored private var dayBoundaryTask: Task<Void, Never>?
    @ObservationIgnored var activityLoadTask: Task<Void, Never>?
    @ObservationIgnored var idleBatchClaimTask: Task<Void, Never>?
    @ObservationIgnored var singleClaimTasks: [Int64: Task<Void, Never>] = [:]
    @ObservationIgnored var claimingAccountPendingUntil: [Int64: ContinuousClock.Instant] = [:]
    private var backgroundMemoryTrimTask: Task<Void, Never>?
    var autoStartMonitorTask: Task<Void, Never>?
    var autoStartMonitorMode: AutoStartMonitorMode?
    var autoStartMonitorToken: UInt64 = 0
    var manuallyPausedAutoStartKey: String?
    var cookieHealthRefreshToken: UInt64 = 0
    @ObservationIgnored var cookieHealthTransientFailedIDs: Set<Int64> = []
    var refreshTask: Task<Void, Never>?
    var refreshToken: UInt64 = 0
    @ObservationIgnored var pendingRefreshAfterCurrent = false
    @ObservationIgnored var inFlightRefreshAccountIDs: Set<Int64> = []
    @ObservationIgnored var inFlightRefreshScopeKey: String = ""
    @ObservationIgnored var inFlightRefreshStartedAt: Date?
    @ObservationIgnored var roomInfoStale = false
    @ObservationIgnored var forceRescheduleMonitorAfterRefresh = false
    @ObservationIgnored var invalidateDiscoveryOnNextRefresh = false
    @ObservationIgnored var idleRefreshRetryTask: Task<Void, Never>?
    @ObservationIgnored var idleRefreshRetryAttempt = 0
    var loadTask: Task<Void, Never>?
    var mediaMonitor: Task<Void, Never>?
    var discoveredAt: Date?
    var discoveredAtURL: URL?
    var cachedDiscovery: ActivityDiscoveryResult?
    var refreshedRoomID: String?
    var refreshedActivityURL: URL?
    var refreshedTaskIDs: [String] = []

    init() {
        URLCache.shared = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 8 * 1024 * 1024)
        if let data = prefs.data(forKey: "accounts"),
           let value = try? JSONDecoder().decode([Account].self, from: data) { accounts = value }
        roomProfiles = RoomActivityProfile.loadAll(from: prefs)
        roomInput = prefs.string(forKey: "room") ?? Bilibili.defaultRoom
        let legacyTaskInput = prefs.string(forKey: "taskIDs") ?? ""
        let legacyActivityInput = prefs.string(forKey: "activityURL") ?? ""
        if let initialRoomID = Bilibili.roomID(roomInput) {
            if let profile = roomProfiles[initialRoomID] {
                activityInput = profile.activityURL
                taskInput = profile.taskIDs
                manualStageSelection = profile.manualStageLabel.map { (scope: currentRoomScopeKey, label: $0) }
            } else if !legacyActivityInput.isEmpty || !legacyTaskInput.isEmpty {
                activityInput = legacyActivityInput
                taskInput = legacyTaskInput
                let migrated = RoomActivityProfile(
                    roomID: initialRoomID,
                    activityURL: legacyActivityInput,
                    taskIDs: legacyTaskInput
                )
                roomProfiles[initialRoomID] = migrated
                RoomActivityProfile.saveAll(roomProfiles, to: prefs)
            } else {
                activityInput = ""
                taskInput = ""
            }
        } else {
            activityInput = legacyActivityInput
            taskInput = legacyTaskInput
        }
        watchThreads = (prefs.object(forKey: "watchThreads") as? Int ?? 1).clamped(to: 1...WatchOptions.maxWatchThreads)
        if prefs.object(forKey: "autoClaim") != nil {
            autoClaim = prefs.bool(forKey: "autoClaim")
        } else {
            autoClaim = true
        }
        if prefs.object(forKey: "autoStartOnLive") != nil {
            autoStartOnLive = prefs.bool(forKey: "autoStartOnLive")
        } else {
            autoStartOnLive = prefs.bool(forKey: "autoStartNextStage")
        }
        if let data = prefs.data(forKey: "recentRooms"),
           let rooms = try? JSONDecoder().decode([RecentRoom].self, from: data) {
            recentRooms = rooms
        }
        notificationPrefs = NotificationPreferences.load(from: prefs)

        let savedSelectedID = (prefs.object(forKey: "selected") as? NSNumber)?.int64Value
        let initialSelectedID = accounts.first { $0.id == savedSelectedID }?.id ?? accounts.first?.id
        if let saved = prefs.stringArray(forKey: "syncedAccounts") {
            syncedAccounts = Set(saved.compactMap(Int64.init)).intersection(accounts.map(\.id))
        } else if let initialSelectedID {
            syncedAccounts = [initialSelectedID]
        }
        selectedID = initialSelectedID

        networkMonitor.start { [weak self] isConnected in
            self?.handleNetworkStatusChanged(isConnected: isConnected)
        }
        wakeObserver.start(
            onWake: { [weak self] in
                self?.handleSystemWake()
            },
            onSleep: { [weak self] in
                self?.handleSystemWillSleep()
            }
        )
        isInitializing = false
    }

    // MARK: - App Lifecycle & Window Visibility

    func performInitialStartupIfNeeded() {
        guard !didPerformInitialStartup else { return }
        didPerformInitialStartup = true
        notificationDelegate.setOnActivateMainWindow { [weak self] in
            self?.handleNotificationActivated()
        }
        notificationDelegate.install()
        refreshNotificationAuthorizationStatus()
        refreshAllCookieHealth()
        if roomID != nil {
            forceRescheduleMonitorAfterRefresh = true
            refresh()
        } else {
            roomInfo = nil
            roomInfoStale = false
            reconcileAutoStartMonitor()
        }
        dayBoundaryTask?.cancel()
        dayBoundaryTask = Task { [weak self] in
            await self?.refreshAtBilibiliDayBoundary()
        }
    }

    private func handleNotificationActivated() {
        setMainWindowVisible(true)
        onActivateMainWindow?()
    }

    func setMainWindowVisible(_ visible: Bool, windowClosed: Bool = false) {
        let nextClosed = !visible && windowClosed
        let visibilityChanged = isMainWindowVisible != visible
        let closedChanged = isMainWindowClosed != nextClosed
        guard visibilityChanged || closedChanged else { return }

        isMainWindowVisible = visible
        if isMainWindowClosed != nextClosed {
            isMainWindowClosed = nextClosed
        }
        backgroundMemoryTrimTask?.cancel()
        backgroundMemoryTrimTask = nil
        if visible {
            if guarding {
                wakeSnapshotPoller()
            }
            refreshNotificationAuthorizationStatus()
            refreshIdleProgressIfStale()
            return
        }
        guard windowClosed else { return }
        stopPlayback()
        activity = nil
        login = nil
        URLCache.shared.removeAllCachedResponses()
        backgroundMemoryTrimTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.isMainWindowClosed else { return }
            URLCache.shared.removeAllCachedResponses()
            Darwin.malloc_zone_pressure_relief(nil, 0)
        }
    }

    func stop() {
        backgroundMemoryTrimTask?.cancel()
        backgroundMemoryTrimTask = nil
        dayBoundaryTask?.cancel()
        dayBoundaryTask = nil
        forceRescheduleMonitorAfterRefresh = false
        invalidateDiscoveryOnNextRefresh = false
        cancelIdleRefresh()
        cancelAutoStartMonitor()
        cancelIdleClaimTasks()
        networkMonitor.stop()
        wakeObserver.stop()
        stopGuard(reconcileAutoStart: false)
        endPreventSleep()
        stopPlayback()
        activity = nil
        login = nil
    }

    func beginPreventSleep() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "\(AppMetadata.appName) 正在后台挂宝"
        )
    }

    func endPreventSleep() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    // MARK: - Shared Cookie Helpers

    nonisolated static func loadCookieHeaderWithHealth(for uid: Int64) async throws -> (header: String, health: CookieHealth) {
        let cookies = try await CredentialStore.shared.load(uid)
        let header = SessionCookie.header(cookies)
        let health = BilibiliSigning.inspectCookieHealth(header)
        return (header, health)
    }

    nonisolated static func loadValidatedCookieHeader(for uid: Int64) async throws -> (header: String, health: CookieHealth) {
        let loaded = try await loadCookieHeaderWithHealth(for: uid)
        guard !loaded.header.isEmpty, loaded.health.hasSessdata else {
            throw BiliError.signedOut
        }
        return loaded
    }

    // MARK: - Derived State & UI Presenters

    var account: Account? { accounts.first { $0.id == selectedID } }
    var roomID: String? { Bilibili.roomID(roomInput) }
    var roomURL: URL? { roomID.map(Bilibili.roomURL) }
    var activityURL: URL? { Bilibili.officialURL(activityInput) ?? roomURL }

    var currentRoomScopeKey: String {
        "\(roomID ?? "")|\(activityURL?.absoluteString ?? "")"
    }

    var selectedAccountSync: AccountSync? {
        guard let selectedID, let sync = accountSync[selectedID] else { return nil }
        let scope = currentRoomScopeKey
        guard sync.roomScopeKey.isEmpty || sync.roomScopeKey == scope else { return nil }
        return sync
    }

    var allRewardTasks: [ActivityTaskNode] {
        selectedAccountSync?.rewardTasks ?? []
    }

    var rewardStageGroups: [TaskStageGroup] {
        selectedAccountSync?.stageGroups ?? []
    }

    var manualStageLabel: String? {
        guard manualStageSelection?.scope == currentRoomScopeKey else { return nil }
        return manualStageSelection?.label
    }

    var canSelectCurrentStage: Bool {
        rewardStageGroups.count > 1 && rewardStageGroups.allSatisfy { $0.activeStart == nil }
    }

    func setCurrentStage(_ label: String?) {
        guard !guarding, canSelectCurrentStage else { return }
        let scope = currentRoomScopeKey
        manualStageSelection = label.map { (scope, $0) }
        selectedRewardStage = nil
        saveCurrentRoomProfile()
        for (uid, existing) in accountSync where existing.roomScopeKey == scope {
            var sync = existing
            let focused = ActivityParser.focusTaskNodes(sync.allTasks, manualStageLabel: label)
            sync.applyTasks(sync.allTasks, focused: focused, scopeKey: scope)
            accountSync[uid] = sync
        }
        reconcileAutoStartMonitor()
    }

    var activeSelectedStageGroup: TaskStageGroup? {
        let stages = rewardStageGroups
        if let selectedRewardStage, let matched = stages.first(where: { $0.label == selectedRewardStage }) {
            return matched
        }
        return stages.first(where: \.isFocused) ?? stages.first
    }

    var displayedTasks: [ActivityTaskNode] {
        if let stage = activeSelectedStageGroup {
            return stage.nodes
        }
        return currentFocusedGroup?.nodes ?? allRewardTasks
    }

    var currentFocusedGroup: FocusedTaskGroup? {
        selectedAccountSync?.focusedGroup
    }

    var currentLastSync: Date? {
        selectedAccountSync?.lastSync
    }

    var selectedAccountTaskMonitorDegraded: Bool {
        selectedAccountSync?.taskMonitorDegraded == true
    }

    var participatingAccounts: [Account] {
        let selected = accounts.filter { syncedAccounts.contains($0.id) && !accountsBeingRemoved.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let current = account, !accountsBeingRemoved.contains(current.id) { return [current] }
        return []
    }

    var batchClaimAccounts: [Account] {
        guard guarding else { return participatingAccounts }
        return accounts.filter { activeGuardAccountIDs.contains($0.id) && !accountsBeingRemoved.contains($0.id) }
    }

    var claimableCount: Int {
        let scope = currentRoomScopeKey
        return batchClaimAccounts.reduce(0) { sum, acc in
            guard let sync = accountSync[acc.id],
                  sync.roomScopeKey.isEmpty || sync.roomScopeKey == scope else { return sum }
            return sum + sync.claimableCount
        }
    }

    private func participatingEligibleSyncs(now: Date = Date()) -> (fresh: [AccountSync], stale: [AccountSync]) {
        let scope = currentRoomScopeKey
        let eligible = participatingAccounts
            .filter { !accountsNeedingLogin.contains($0.id) }
            .sorted { $0.id < $1.id }
        var fresh: [AccountSync] = []
        var stale: [AccountSync] = []
        for acc in eligible {
            guard let sync = accountSync[acc.id],
                  sync.roomScopeKey.isEmpty || sync.roomScopeKey == scope else {
                continue
            }
            if isSyncFreshForCurrentDay(sync, now: now) {
                fresh.append(sync)
            } else if sync.lastSync != nil || !sync.stageGroups.isEmpty || sync.focusedGroup != nil {
                stale.append(sync)
            }
        }
        return (fresh, stale)
    }

    var participatingFocusedGroupLabel: String? {
        let buckets = participatingEligibleSyncs()
        for bucket in [buckets.fresh, buckets.stale] where !bucket.isEmpty {
            if let label = bucket.compactMap({ $0.focusedGroup?.groupLabel }).first(where: { !$0.isEmpty }) {
                return label
            }
            if let focused = bucket.compactMap(\.focusedGroup).first {
                return focused.groupLabel
            }
        }
        return currentFocusedGroup?.groupLabel
    }

    func participatingUpcomingStage(now: Date = Date()) -> UpcomingStageInfo? {
        let nowTs = now.timeIntervalSince1970
        let buckets = participatingEligibleSyncs(now: now)
        let freshWithStages = buckets.fresh.filter { !$0.stageGroups.isEmpty }
        let staleWithStages = buckets.stale.filter { !$0.stageGroups.isEmpty }

        let pickEarliest: ([AccountSync]) -> UpcomingStageInfo? = { syncs in
            syncs
                .compactMap { GuardActionResolver.nextUpcomingStage(from: $0.stageGroups, now: nowTs) }
                .min { lhs, rhs in
                    if abs(lhs.startTimestamp - rhs.startTimestamp) > 1e-6 {
                        return lhs.startTimestamp < rhs.startTimestamp
                    }
                    return lhs.label < rhs.label
                }
        }

        if !freshWithStages.isEmpty {
            return pickEarliest(freshWithStages)
        }
        if !staleWithStages.isEmpty {
            return pickEarliest(staleWithStages)
        }
        return GuardActionResolver.nextUpcomingStage(from: rewardStageGroups, now: nowTs)
    }

    var nextUpcomingStage: UpcomingStageInfo? {
        participatingUpcomingStage()
    }

    var isManuallyPausedForAutoStart: Bool {
        guard let pausedKey = manuallyPausedAutoStartKey else { return false }
        return pausedKey == currentAutoStartPauseKey
    }

    var reloginTargetAccount: Account? {
        guard let id = reloginTargetAccountID else { return nil }
        return accounts.first { $0.id == id }
    }

    var isAutoStartStandby: Bool {
        !guarding && autoStartOnLive && !isNetworkOffline && roomID != nil && autoStartMonitorMode != nil
    }

    var nonDefaultStrategyBadges: [String] {
        var badges: [String] = []
        if !autoClaim {
            badges.append("自动领奖已关")
        }
        if !activityInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            badges.append("自定义活动")
        }
        if !taskInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            badges.append("自定义任务")
        }
        return badges
    }

    func guardStatus(for uid: Int64) -> AccountGuardSummary? {
        guard guarding else { return nil }
        return guardStatusByID[uid]
    }

    func filteredLogs(
        category: String = "全部",
        alertsOnly: Bool = false,
        searchText: String = ""
    ) -> [LogEntry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return logs.filter { entry in
            (category == "全部" || entry.category == category)
                && (logAccountFilterID == nil || entry.accountID == logAccountFilterID)
                && (!alertsOnly || entry.level == "warning" || entry.level == "error")
                && (keyword.isEmpty
                    || entry.message.localizedCaseInsensitiveContains(keyword)
                    || (entry.accountName?.localizedCaseInsensitiveContains(keyword) ?? false))
        }
    }

    var autoStartStatusText: String {
        guard autoStartOnLive else {
            return "直播间开播且当前场次未领完时自动开始挂宝"
        }
        if guarding {
            return "已开启 · 下一场开播后也会自动开始"
        }
        if isNetworkOffline {
            return "已开启 · 等待网络恢复"
        }
        if roomID == nil {
            return "已开启 · 请先设置有效直播间"
        }
        if accounts.isEmpty {
            return "已开启 · 登录账号后生效"
        }
        let participating = participatingAccounts
        if !participating.isEmpty && participating.allSatisfy({ accountsNeedingLogin.contains($0.id) }) {
            return "已开启 · 账号重新登录后生效"
        }
        if isClaiming {
            return "已开启 · 领奖完成后恢复守候"
        }
        if isManuallyPausedForAutoStart {
            if let next = nextUpcomingStage {
                return "本场已手动暂停 · \(next.label)（\(next.formattedStartTime)）起恢复自动"
            }
            return "本场已手动暂停 · 下一场自动恢复"
        }
        if multiAccountSummary.allParticipatingClaimed {
            if let next = nextUpcomingStage {
                return "本场已领完 · \(next.label)（\(next.formattedStartTime)）后开播自动开始"
            }
            return "本场已领完 · 等待新场次开放"
        }
        return "后台守候中 · 每分钟检测开播（不阻止休眠）"
    }

    var isAutoClaimingInBackground: Bool {
        guarding && autoClaim && isClaiming
    }

    var hasAutoClaimFailureAttention: Bool {
        let scope = currentRoomScopeKey
        return batchClaimAccounts.contains { acc in
            guard let sync = accountSync[acc.id],
                  sync.roomScopeKey.isEmpty || sync.roomScopeKey == scope,
                  sync.claimableCount > 0 else { return false }
            if autoClaimAttentionAccountIDs.contains(acc.id) { return true }
            if let health = cookieHealthByID[acc.id], !health.hasCSRF { return true }
            return false
        }
    }

    /// True when claimable rewards require user action (idle, auto-claim off, or auto-claim failed with leftover rewards).
    var needsManualClaimAttention: Bool {
        guard claimableCount > 0 else { return false }
        if !guarding { return true }
        return !autoClaim || hasAutoClaimFailureAttention
    }

    /// True when background auto-claim is actively handling rewards during guarding so the hero CTA stays steady.
    var suppressSecondaryClaimButton: Bool {
        guarding && autoClaim && !hasAutoClaimFailureAttention
    }

    var heroActionState: GuardActionPresentation {
        let summary = multiAccountSummary
        let selectedInput = selectedAccountProgressInput
        let selectedNeedsLogin = selectedID.map { accountsNeedingLogin.contains($0) } ?? false
        let selectedAllClaimed = selectedInput.map {
            $0.synced && $0.isSyncFreshForCurrentDay && $0.allClaimed && $0.claimableCount == 0
        } ?? false
        let participating = participatingAccounts
        let allParticipatingNeedLogin = !participating.isEmpty
            && participating.allSatisfy { accountsNeedingLogin.contains($0.id) }
        let roomIsOffline = (roomInfo?.roomID ?? 0) > 0 && (roomInfo?.isLive == false)

        return GuardActionResolver.resolve(GuardActionInput(
            accountCount: accounts.count,
            guarding: guarding,
            selectedAccountNeedsLogin: selectedNeedsLogin,
            selectedAccountAllClaimed: selectedAllClaimed,
            allParticipatingClaimed: summary.allParticipatingClaimed,
            allParticipatingWatchCompleted: summary.allParticipatingWatchCompleted,
            unfinishedParticipatingCount: summary.unfinishedCount,
            claimableCount: claimableCount,
            isClaiming: isClaiming,
            autoStopWhenCompleted: autoStopWhenCompleted,
            allParticipatingNeedLogin: allParticipatingNeedLogin,
            roomIsOffline: roomIsOffline,
            suppressSecondaryClaimButton: suppressSecondaryClaimButton
        ))
    }

    var hasClaimableRewards: Bool {
        claimableCount > 0
    }

    var isClaiming: Bool {
        if oneShotClaiming || !accountsClaimingSingle.isEmpty || !claimingAccountIDs.isEmpty { return true }
        return selectedAccountSync?.claiming == true
            || (guarding && accountSync.values.contains(where: \.claiming))
    }

    var isSelectedAccountClaiming: Bool {
        oneShotClaiming || selectedAccountSync?.claiming == true
            || selectedID.map { accountsClaimingSingle.contains($0) || claimingAccountIDs.contains($0) } == true
    }

    func isAccountClaiming(_ uid: Int64) -> Bool {
        oneShotClaiming
            || accountsClaimingSingle.contains(uid)
            || claimingAccountIDs.contains(uid)
            || accountSync[uid]?.claiming == true
    }

    func isAccountActivelyGuarding(_ uid: Int64) -> Bool {
        guarding && activeGuardAccountIDs.contains(uid)
    }

    private func effectiveCreditRate(for uid: Int64) -> Double? {
        if let rate = telemetry.snapshotsByID[uid]?.serverCreditRate,
           WatchETACalculator.isValidRate(rate) {
            return rate
        }
        if let avg = telemetry.averageServerCreditRate,
           WatchETACalculator.isValidRate(avg) {
            return avg
        }
        return nil
    }

    var selectedAccountETA: WatchETAEstimate? {
        guard guarding,
              !telemetry.isWaitingForLive,
              !(telemetry.networkOffline || isNetworkOffline),
              let uid = selectedID,
              !completedInSessionAccountIDs.contains(uid),
              !accountsNeedingLogin.contains(uid) else {
            return nil
        }
        if guardStatusByID[uid]?.loginExpired == true { return nil }
        guard activeGuardAccountIDs.contains(uid) || guardStatusByID[uid]?.running == true else {
            return nil
        }
        let progress = overallWatchProgress
        guard progress.hasConfirmedProgress,
              progress.target > 0,
              !progress.allCompleted,
              !progress.allClaimed else {
            return nil
        }
        return WatchETACalculator.estimate(
            currentMinutes: progress.current,
            targetMinutes: progress.target,
            serverCreditRate: effectiveCreditRate(for: uid),
            allowBaselineFallback: telemetry.totalAccepted > 0
        )
    }

    var overallSessionETA: WatchETAEstimate? {
        guard guarding,
              !telemetry.isWaitingForLive,
              !(telemetry.networkOffline || isNetworkOffline) else {
            return nil
        }
        let activeInputs = participatingAccountInputs.filter { activeGuardAccountIDs.contains($0.accountID) }
        let summary = MultiAccountProgressEvaluator.summarize(activeInputs)
        guard let bottleneck = summary.bottleneckAccount,
              bottleneck.hasConfirmedProgress,
              bottleneck.targetMinutes > 0,
              !bottleneck.allWatchCompleted,
              !bottleneck.allClaimed else {
            return nil
        }
        return WatchETACalculator.estimate(
            currentMinutes: bottleneck.currentMinutes,
            targetMinutes: bottleneck.targetMinutes,
            serverCreditRate: effectiveCreditRate(for: bottleneck.accountID),
            allowBaselineFallback: telemetry.totalAccepted > 0
        )
    }

    var selectedAccountCookieHealth: CookieHealth? {
        selectedID.flatMap { cookieHealthByID[$0] }
    }

    var anyParticipatingMissingClaimPermission: Bool {
        var participating = accounts.filter { syncedAccounts.contains($0.id) }
        if participating.isEmpty, let current = account { participating = [current] }
        return participating.contains { acc in
            if let health = cookieHealthByID[acc.id] { return !health.isComplete }
            return false
        }
    }

    var participatingAccountInputs: [AccountProgressInput] {
        let now = Date()
        return participatingAccounts.map { progressInput(for: $0, participating: true, now: now) }
    }

    var multiAccountSummary: MultiAccountProgressSummary {
        MultiAccountProgressEvaluator.summarize(participatingAccountInputs)
    }

    private var selectedAccountProgressInput: AccountProgressInput? {
        guard let acc = account else { return nil }
        let isParticipating = participatingAccounts.contains { $0.id == acc.id }
        return progressInput(for: acc, participating: isParticipating)
    }

    var idleRoutePresentation: IdleRoutePresentation {
        let threads = watchThreads.clamped(to: 1...WatchOptions.maxWatchThreads)
        return RouteCountFormatter.formatIdle(perAccountThreads: threads, accountCount: participatingAccounts.count)
    }

    var activeRoutePresentation: ActiveRoutePresentation {
        let total: Int
        if telemetry.totalConfiguredRoutes > 0 || telemetry.hasWorkers {
            total = telemetry.totalConfiguredRoutes
        } else {
            total = watchThreads.clamped(to: 1...WatchOptions.maxWatchThreads) * max(1, telemetry.activeAccountCount)
        }
        return RouteCountFormatter.formatActive(
            accepted: telemetry.totalAccepted,
            total: total,
            accountCount: telemetry.activeAccountCount,
            perAccountConfigured: telemetry.perAccountConfiguredRoutes
        )
    }

    var menuBarStatusText: String? {
        multiAccountSummary.menuBarStatusText(
            guarding: guarding,
            selected: selectedAccountProgressInput,
            isWaitingForLive: telemetry.isWaitingForLive,
            networkOffline: telemetry.networkOffline || isNetworkOffline,
            suppressClaimableHighlight: suppressSecondaryClaimButton
        )
    }

    func accountQuickSummary(for uid: Int64) -> String {
        guard let acc = accounts.first(where: { $0.id == uid }) else { return "" }
        let isParticipating = participatingAccounts.contains { $0.id == uid }
        let input = progressInput(for: acc, participating: isParticipating)
        return MultiAccountProgressSummary.quickSummary(
            for: input,
            guarding: guarding,
            suppressClaimableHighlight: suppressSecondaryClaimButton
        )
    }

    var currentRoomLastSessionSummary: LastSessionSummary? {
        guard let summary = lastSessionSummary,
              summary.roomScopeKey == currentRoomScopeKey else {
            return nil
        }
        return summary
    }

    var activeGuardingAccountsSummary: String {
        let total = participatingAccounts.count
        guard guarding, total > 1 else { return participatingAccountsSummary }
        let active = activeGuardAccountIDs.count
        let finished = completedInSessionAccountIDs.count
        if finished > 0 && active > 0 {
            return "\(active)/\(total) 个账号运行中（\(finished) 个已完成）"
        }
        if active > 0 && active != total {
            return "\(active)/\(total) 个账号运行中"
        }
        return participatingAccountsSummary
    }

    var participatingAccountsSummary: String {
        let participating = participatingAccounts
        guard !participating.isEmpty else { return "暂无可用账号" }
        if participating.count == 1 {
            return "1 个账号 · \(participating[0].displayName)"
        }
        return "\(participating.count) 个账号并行"
    }

    var overallWatchProgress: OverallWatchProgress {
        selectedAccountSync?.overallProgress ?? .empty
    }

    var menuBarDisplayAccountName: String? {
        guard accounts.count > 1 else { return nil }
        let summary = multiAccountSummary
        if guarding, summary.unfinishedCount > 0, let bottleneck = summary.bottleneckAccount {
            return accounts.first(where: { $0.id == bottleneck.accountID })?.displayName ?? bottleneck.accountName
        }
        return account?.displayName
    }

    var menuBarProgress: OverallWatchProgress {
        let summary = multiAccountSummary
        if guarding, summary.unfinishedCount > 0, let bottleneck = summary.bottleneckAccount {
            let scope = currentRoomScopeKey
            if let sync = accountSync[bottleneck.accountID],
               sync.roomScopeKey.isEmpty || sync.roomScopeKey == scope {
                return sync.overallProgress
            }
            let remaining: Double? = (bottleneck.hasConfirmedProgress && bottleneck.targetMinutes > bottleneck.currentMinutes)
                ? max(0, bottleneck.targetMinutes - bottleneck.currentMinutes)
                : nil
            return OverallWatchProgress(
                current: bottleneck.currentMinutes,
                hasConfirmedProgress: bottleneck.hasConfirmedProgress,
                target: bottleneck.targetMinutes,
                nextTarget: nil,
                remaining: remaining,
                allCompleted: bottleneck.allWatchCompleted,
                allClaimed: bottleneck.allClaimed,
                claimableCount: bottleneck.claimableCount,
                receivedCount: bottleneck.receivedCount,
                totalCount: bottleneck.totalCount
            )
        }
        return overallWatchProgress
    }

    func isSyncFreshForCurrentDay(_ sync: AccountSync, now: Date = Date()) -> Bool {
        guard let lastSync = sync.lastSync,
              sync.roomScopeKey == currentRoomScopeKey else {
            return false
        }
        guard ActivityParser.bilibiliDay(containing: lastSync) == ActivityParser.bilibiliDay(containing: now) else {
            return false
        }
        if let focusedLabel = sync.focusedGroup?.groupLabel,
           !focusedLabel.isEmpty,
           let focusedStage = sync.stageGroups.first(where: { $0.label == focusedLabel }) {
            let nowTs = now.timeIntervalSince1970
            let lastSyncTs = lastSync.timeIntervalSince1970
            let focusedEnded = focusedStage.activeEnd.map { nowTs >= $0 } ?? false
            let hasNewerActiveStage = sync.stageGroups.contains { stage in
                guard stage.label != focusedLabel, let start = stage.activeStart else { return false }
                let isActiveNow = stage.activeEnd.map { start <= nowTs && nowTs < $0 } ?? (start <= nowTs)
                guard isActiveNow else { return false }
                return focusedEnded || lastSyncTs < start
            }
            if hasNewerActiveStage {
                return false
            }
        }
        return true
    }

    func progressInput(for acc: Account, participating: Bool, now: Date = Date()) -> AccountProgressInput {
        let scope = currentRoomScopeKey
        let rawSync = accountSync[acc.id]
        let scopedSync = rawSync.flatMap { ($0.roomScopeKey.isEmpty || $0.roomScopeKey == scope) ? $0 : nil }
        let synced = (scopedSync?.lastSync != nil) && (scopedSync?.roomScopeKey == scope)
        let fresh = synced ? isSyncFreshForCurrentDay(scopedSync!, now: now) : false
        let progress = scopedSync?.overallProgress ?? .empty
        let status = guarding ? guardStatusByID[acc.id] : nil
        let completedAutoStopped = completedInSessionAccountIDs.contains(acc.id)
        let needsLogin = accountsNeedingLogin.contains(acc.id)
        let loginExpired = (guarding ? (status?.loginExpired == true) : false) || needsLogin
        let running = guarding
            ? (status?.running ?? (!completedAutoStopped && activeGuardAccountIDs.contains(acc.id)))
            : false
        let configuredThreads = guarding
            ? (status?.targetWorkerCount ?? ((!completedAutoStopped && activeGuardAccountIDs.contains(acc.id)) ? watchThreads : 0))
            : 0
        let acceptedThreads = guarding ? (status?.activeWorkerCount ?? 0) : 0
        let cookieMissing = cookieHealthByID[acc.id].flatMap {
            $0.isComplete ? nil : ($0.missingSummary ?? "凭据不完整")
        }
        let claiming = (scopedSync?.claiming == true)
            || accountsClaimingSingle.contains(acc.id)
            || claimingAccountIDs.contains(acc.id)
            || (oneShotClaiming && participating)

        return AccountProgressInput(
            accountID: acc.id,
            accountName: acc.displayName,
            participating: participating,
            synced: synced,
            isSyncFreshForCurrentDay: fresh,
            running: running,
            loginExpired: loginExpired,
            needsLogin: needsLogin,
            claiming: claiming,
            syncing: scopedSync?.syncing == true,
            taskMonitorDegraded: scopedSync?.taskMonitorDegraded == true,
            issue: scopedSync?.issue,
            cookieMissingSummary: cookieMissing,
            currentMinutes: progress.current,
            targetMinutes: progress.target,
            hasConfirmedProgress: progress.hasConfirmedProgress,
            claimableCount: scopedSync?.claimableCount ?? 0,
            receivedCount: progress.receivedCount,
            totalCount: progress.totalCount,
            allWatchCompleted: progress.allCompleted,
            allClaimed: progress.allClaimed,
            configuredThreads: configuredThreads,
            acceptedThreads: acceptedThreads,
            serverCreditRate: nil,
            completedAutoStopped: completedAutoStopped
        )
    }

    // MARK: - Per-Room Profiles & Pinning

    var sortedRecentRooms: [RecentRoom] {
        let pinned = recentRooms.filter { isRoomPinned($0.id) }
        let unpinned = recentRooms.filter { !isRoomPinned($0.id) }
        return pinned + unpinned
    }

    func togglePinRoom(_ roomID: String) {
        let key = Bilibili.roomID(roomID) ?? roomID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var profile = roomProfiles[key] ?? RoomActivityProfile(roomID: key)
        profile.pinned.toggle()
        if profile.isDefaultEmpty {
            roomProfiles.removeValue(forKey: key)
        } else {
            roomProfiles[key] = profile
        }
        RoomActivityProfile.saveAll(roomProfiles, to: prefs)
    }

    func isRoomPinned(_ roomID: String) -> Bool {
        let key = Bilibili.roomID(roomID) ?? roomID
        return roomProfiles[key]?.pinned == true
    }

    func hasCustomConfig(for roomID: String) -> Bool {
        let key = Bilibili.roomID(roomID) ?? roomID
        if key == self.roomID {
            let currentHasConfig = !activityInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !taskInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if currentHasConfig { return true }
        }
        return roomProfiles[key]?.hasCustomConfig == true
    }

    func saveCurrentRoomProfile() {
        guard let id = roomID else { return }
        saveProfile(
            for: id,
            activityURL: activityInput,
            taskIDs: taskInput,
            manualStageLabel: manualStageLabel
        )
    }

    func saveProfile(
        for roomID: String,
        activityURL: String,
        taskIDs: String,
        manualStageLabel: String?
    ) {
        var profile = roomProfiles[roomID] ?? RoomActivityProfile(roomID: roomID)
        profile.activityURL = activityURL
        profile.taskIDs = taskIDs
        profile.manualStageLabel = manualStageLabel
        if profile.isDefaultEmpty {
            roomProfiles.removeValue(forKey: roomID)
        } else {
            roomProfiles[roomID] = profile
        }
        RoomActivityProfile.saveAll(roomProfiles, to: prefs)
    }

    func selectRoom(_ id: String) {
        guard !guarding else { return }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetRoomID = Bilibili.roomID(trimmed) else {
            message = "请输入有效的直播间号或链接"
            return
        }
        if let outgoingRoomID = roomID {
            saveProfile(
                for: outgoingRoomID,
                activityURL: activityInput,
                taskIDs: taskInput,
                manualStageLabel: manualStageLabel
            )
        }
        stopPlayback()
        activity = nil
        cancelIdleClaimTasks()
        selectedRewardStage = nil
        lastSessionSummary = nil
        roomInput = targetRoomID
        if let profile = roomProfiles[targetRoomID] {
            activityInput = profile.activityURL
            taskInput = profile.taskIDs
            manualStageSelection = profile.manualStageLabel.map { (scope: currentRoomScopeKey, label: $0) }
        } else {
            activityInput = ""
            taskInput = ""
            manualStageSelection = nil
        }
        manuallyPausedAutoStartKey = nil
        autoClaimAttentionAccountIDs.removeAll()
        forceRescheduleMonitorAfterRefresh = false
        invalidateDiscoveryOnNextRefresh = false
        roomInfoStale = true
        cancelAutoStartMonitor()
        rediscover()
    }

    func recordRecentRoom(_ info: RoomInfo) {
        guard info.roomID > 0 else { return }
        let idStr = String(info.roomID)
        var list = recentRooms.filter { $0.id != idStr }
        list.insert(
            RecentRoom(id: idStr, title: info.title, anchor: info.anchor, coverURL: info.coverURL),
            at: 0
        )
        let maxUnpinned = 8
        let unpinnedIDs = list.filter { !isRoomPinned($0.id) }.prefix(maxUnpinned).map(\.id)
        let allowedUnpinned = Set(unpinnedIDs)
        let trimmed = list.filter { isRoomPinned($0.id) || allowedUnpinned.contains($0.id) }
        recentRooms = trimmed
        if let data = try? JSONEncoder().encode(trimmed) {
            prefs.set(data, forKey: "recentRooms")
        }
    }

    // MARK: - Logging & Notifications

    func recordLoginIssue(_ error: Error, for uid: Int64) {
        if case CredentialError.signInAgain = error {
            accountsNeedingLogin.insert(uid)
        } else if case BiliError.signedOut = error {
            accountsNeedingLogin.insert(uid)
        } else if case BilibiliAPIError.notLoggedIn = error {
            accountsNeedingLogin.insert(uid)
        } else if case BilibiliAPIError.missingCSRF = error {
            accountsNeedingLogin.insert(uid)
        }
    }

    func notificationKind(for event: WatchLogEvent) -> NotificationKind {
        switch event.category {
        case "领奖", "奖励", "活动":
            return .reward
        case "账号":
            return .accountIssue
        case "挂宝", "直播", "计时":
            if (event.level == "warning" || event.level == "error") && event.message.contains("登录") {
                return .accountIssue
            }
            return .liveStart
        default:
            return (event.level == "warning" || event.level == "error") ? .accountIssue : .general
        }
    }

    func log(
        _ category: String,
        _ text: String,
        level: String = "info",
        accountID: Int64? = nil,
        accountName: String? = nil
    ) {
        let normalized: String
        switch category {
        case "直播", "计时", "网络": normalized = "挂宝"
        case "活动": normalized = "奖励"
        default: normalized = category
        }
        logs.append(LogEntry(
            category: normalized,
            message: text,
            level: level,
            accountID: accountID,
            accountName: accountName
        ))
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    func setLocalNotificationsEnabled(_ enabled: Bool) {
        notificationPrefs.enabled = enabled
    }

    private nonisolated static func currentNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    func refreshNotificationAuthorizationStatus() {
        Task { [weak self] in
            let status = await Self.currentNotificationAuthorizationStatus()
            guard let self else { return }
            let denied = status == .denied
            if self.isNotificationDenied != denied {
                self.isNotificationDenied = denied
            }
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func requestNotificationAuthorization() {
        Task { [weak self] in
            let granted = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            let status = await Self.currentNotificationAuthorizationStatus()
            guard let self else { return }
            let denied = status == .denied
            if self.isNotificationDenied != denied {
                self.isNotificationDenied = denied
            }
            if granted != true {
                self.notificationPrefs.enabled = false
                self.log("通知", "系统未授予通知权限，请在系统设置中允许通知", level: "warning")
            }
        }
    }

    func notify(_ text: String, kind: NotificationKind = .general, level: String = "info") {
        guard notificationPrefs.shouldNotify(kind) else { return }
        Task {
            let content = UNMutableNotificationContent()
            content.title = AppMetadata.appName
            content.body = text
            if level == "warning" || level == "error" || kind == .reward || kind == .liveStart {
                content.sound = .default
            }
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            )
        }
    }
}

enum LoginError: LocalizedError {
    case differentAccount
    var errorDescription: String? { "扫码账号与要更新的账号不同，已重置登录页，请使用目标账号重新扫码" }
}

enum CookieImportError: LocalizedError {
    case empty, missingSessdata
    var errorDescription: String? {
        switch self {
        case .empty: "请粘贴完整的 B 站 Cookie"
        case .missingSessdata: "Cookie 中缺少 SESSDATA，无法验证登录状态"
        }
    }
}

extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

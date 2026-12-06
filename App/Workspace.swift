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
    @ObservationIgnored private var isInitializing = true
    var page: SectionPage? = .activity
    var accounts: [Account] = []
    var selectedID: Int64? { didSet { if !isInitializing, selectedID != oldValue { switchAccount() } } }
    var roomInput = Bilibili.defaultRoom { didSet { if !isInitializing { prefs.set(roomInput, forKey: "room") } } }
    private(set) var taskInput = "" { didSet { if !isInitializing { prefs.set(taskInput, forKey: "taskIDs") } } }
    private(set) var activityInput = "" { didSet { if !isInitializing { prefs.set(activityInput, forKey: "activityURL") } } }
    private let defaultPollSeconds = 10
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
    private let autoClaimPolicy: AutoClaimPolicy = .immediate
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
                reconcileAutoStartMonitor(forceReschedule: true)
            } else {
                manuallyPausedAutoStartKey = nil
                cancelAutoStartMonitor()
            }
        }
    }

    var roomInfo: RoomInfo?
    var recentRooms: [RecentRoom] = []
    private(set) var roomProfiles: [String: RoomActivityProfile] = [:]
    private(set) var isNetworkOffline = false
    var syncedAccounts: Set<Int64> = []
    var accountSync: [Int64: AccountSync] = [:]
    var cookieHealthByID: [Int64: CookieHealth] = [:]
    var guarding = false
    var isMainWindowVisible = true
    let telemetry = GuardTelemetryModel()
    private(set) var lastSessionSummary: LastSessionSummary?
    var selectedRewardStage: String? = nil
    private var manualStageSelection: (scope: String, label: String)?
    var oneShotClaiming = false
    private(set) var autoClaimAttentionAccountIDs: Set<Int64> = []
    private var accountsClaimingSingle: Set<Int64> = []
    private var accountsBeingRemoved: Set<Int64> = []
    var helpSheetPresented = false
    var aboutSheetPresented = false
    let updater = UpdateChecker()

    private var actionMessage: String?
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
    var login: LoginFlow?
    var activity: SiteView?

    var logs: [LogEntry] = []
    var detectedIDs: [String] = []
    var statusByID: [Int64: String] = [:]
    var accountsNeedingLogin: Set<Int64> = []

    private let prefs = UserDefaults.standard
    private let networkMonitor = NetworkPathMonitor()
    private let wakeObserver = SystemWakeObserver()
    private var multiWatcher: MultiAccountWatcher?
    private var activeGuardAccountIDs: Set<Int64> = []
    private var activeGuardRoomID: String?
    private var activeGuardActivityURL: URL?
    private var activeGuardManualTaskIDs: [String] = []
    private var activeGuardStageLabel: String?
    private var activeGuardThreads: Int = 1
    private var accountGuardMutationTasks: [Int64: Task<Void, Never>] = [:]
    private var accountGuardMutationTokens: [Int64: UInt64] = [:]
    private(set) var completedInSessionAccountIDs: Set<Int64> = []
    private var guardSnapshotsByID: [Int64: AccountWatchSnapshot] = [:]
    private var guardSessionToken: UInt64 = 0
    private var startGuardTask: Task<Void, Never>?
    private var sleepActivity: NSObjectProtocol?
    private var consecutiveCompletedPollsByAccount: [Int64: Int] = [:]
    private var sessionSuppressAutoStop = false
    private enum AutoStartMonitorMode: Equatable {
        case pollingForLive(scopeKey: String)
        case waitingForBoundary(key: String, targetDate: Date, stageLabel: String?)
    }

    private var snapshotPollTask: Task<Void, Never>?
    private var backgroundMemoryTrimTask: Task<Void, Never>?
    private var autoStartMonitorTask: Task<Void, Never>?
    private var autoStartMonitorMode: AutoStartMonitorMode?
    private var autoStartMonitorToken: UInt64 = 0
    private var manuallyPausedAutoStartKey: String?
    private var cookieHealthRefreshToken: UInt64 = 0
    @ObservationIgnored private var cookieHealthTransientFailedIDs: Set<Int64> = []
    private var refreshTask: Task<Void, Never>?
    private var refreshToken: UInt64 = 0
    @ObservationIgnored private var pendingRefreshAfterCurrent = false
    @ObservationIgnored private var inFlightRefreshAccountIDs: Set<Int64> = []
    @ObservationIgnored private var inFlightRefreshScopeKey: String = ""
    @ObservationIgnored private var idleRefreshRetryTask: Task<Void, Never>?
    @ObservationIgnored private var idleRefreshRetryAttempt = 0
    private var loadTask: Task<Void, Never>?
    private var mediaMonitor: Task<Void, Never>?
    private var discoveredAt: Date?
    private var discoveredAtURL: URL?
    private var cachedDiscovery: ActivityDiscoveryResult?
    private var refreshedRoomID: String?
    private var refreshedActivityURL: URL?
    private var refreshedTaskIDs: [String] = []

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

    private var batchClaimAccounts: [Account] {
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

    var nextUpcomingStage: UpcomingStageInfo? {
        GuardActionResolver.nextUpcomingStage(from: rewardStageGroups)
    }

    var isManuallyPausedForAutoStart: Bool {
        guard let pausedKey = manuallyPausedAutoStartKey else { return false }
        return pausedKey == currentAutoStartPauseKey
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
        if accounts.isEmpty {
            return "已开启 · 登录账号后生效"
        }
        let participating = participatingAccounts
        if !participating.isEmpty && participating.allSatisfy({ accountsNeedingLogin.contains($0.id) }) {
            return "已开启 · 账号重新登录后生效"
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
        if oneShotClaiming || !accountsClaimingSingle.isEmpty { return true }
        return selectedAccountSync?.claiming == true
            || (guarding && accountSync.values.contains(where: \.claiming))
    }

    var isSelectedAccountClaiming: Bool {
        oneShotClaiming || selectedAccountSync?.claiming == true
            || selectedID.map { accountsClaimingSingle.contains($0) } == true
    }

    func isAccountClaiming(_ uid: Int64) -> Bool {
        oneShotClaiming
            || accountsClaimingSingle.contains(uid)
            || accountSync[uid]?.claiming == true
    }

    func isAccountActivelyGuarding(_ uid: Int64) -> Bool {
        guarding && activeGuardAccountIDs.contains(uid)
    }

    private func effectiveCreditRate(for uid: Int64) -> Double? {
        if let rate = guardSnapshotsByID[uid]?.serverCreditRate,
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
        if guardSnapshotsByID[uid]?.loginExpired == true { return nil }
        guard activeGuardAccountIDs.contains(uid) || guardSnapshotsByID[uid]?.running == true else {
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

    private func isSyncFreshForCurrentDay(_ sync: AccountSync, now: Date = Date()) -> Bool {
        guard let lastSync = sync.lastSync,
              sync.roomScopeKey == currentRoomScopeKey else {
            return false
        }
        guard ActivityParser.bilibiliDay(containing: lastSync) == ActivityParser.bilibiliDay(containing: now) else {
            return false
        }
        if let focusedLabel = sync.focusedGroup?.groupLabel,
           !focusedLabel.isEmpty,
           let focusedStage = sync.stageGroups.first(where: { $0.label == focusedLabel }),
           let activeEnd = focusedStage.activeEnd {
            let nowTs = now.timeIntervalSince1970
            if nowTs >= activeEnd {
                let hasNewerActiveStage = sync.stageGroups.contains { stage in
                    guard stage.label != focusedLabel, let start = stage.activeStart else { return false }
                    if let end = stage.activeEnd {
                        return start <= nowTs && nowTs < end
                    }
                    return start <= nowTs
                }
                if hasNewerActiveStage {
                    return false
                }
            }
        }
        return true
    }

    private func progressInput(for acc: Account, participating: Bool, now: Date = Date()) -> AccountProgressInput {
        let scope = currentRoomScopeKey
        let rawSync = accountSync[acc.id]
        let scopedSync = rawSync.flatMap { ($0.roomScopeKey.isEmpty || $0.roomScopeKey == scope) ? $0 : nil }
        let synced = (scopedSync?.lastSync != nil) && (scopedSync?.roomScopeKey == scope)
        let fresh = synced ? isSyncFreshForCurrentDay(scopedSync!, now: now) : false
        let progress = scopedSync?.overallProgress ?? .empty
        let snap = guarding ? guardSnapshotsByID[acc.id] : nil
        let completedAutoStopped = completedInSessionAccountIDs.contains(acc.id)
        let needsLogin = accountsNeedingLogin.contains(acc.id)
        let loginExpired = (guarding ? (snap?.loginExpired == true) : false) || needsLogin
        let running = guarding
            ? (snap?.running ?? (!completedAutoStopped && activeGuardAccountIDs.contains(acc.id)))
            : false
        let configuredThreads = guarding
            ? (snap?.configuredThreads ?? ((!completedAutoStopped && activeGuardAccountIDs.contains(acc.id)) ? watchThreads : 0))
            : 0
        let acceptedThreads = guarding ? (snap?.acceptedCount ?? 0) : 0
        let serverCreditRate = guarding ? snap?.serverCreditRate : nil
        let cookieMissing = cookieHealthByID[acc.id].flatMap {
            $0.isComplete ? nil : ($0.missingSummary ?? "凭据不完整")
        }
        let claiming = (scopedSync?.claiming == true)
            || accountsClaimingSingle.contains(acc.id)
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
            serverCreditRate: serverCreditRate,
            completedAutoStopped: completedAutoStopped
        )
    }

    // MARK: - Auth & Account Management

    private enum CookieVerificationOutcome: Sendable {
        case verified(health: CookieHealth, matchedID: Bool)
        case failed(health: CookieHealth?, error: Error)
    }

    func beginLogin(replacing: Int64? = nil) {
        let flow = LoginFlow()
        flow.onSuccess = { [weak self, weak flow] account, cookies in
            guard let self, login === flow else { return }
            if let replacing, account.id != replacing { throw LoginError.differentAccount }
            try await CredentialStore.shared.save(cookies, for: account.id)
            guard login === flow else { return }
            let header = SessionCookie.header(cookies)
            upsertAccount(account)
            cookieHealthByID[account.id] = BilibiliSigning.inspectCookieHealth(header)
            statusByID[account.id] = "已验证"
            accountsNeedingLogin.remove(account.id)
            log("账号", "已登录 \(account.displayName)", accountID: account.id, accountName: account.displayName)
            notify("账号登录成功：\(account.displayName)", kind: .general)
            login = nil
            if guarding && syncedAccounts.contains(account.id) {
                hotRecoverAccountInGuard(account, cookieHeader: header)
            } else {
                refresh()
            }
        }
        login = flow
        flow.start()
    }

    func importCookie(_ rawHeader: String, alias: String) async throws {
        let trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CookieImportError.empty }
        let cookies = SessionCookie.fromRawHeader(trimmed)
        let header = SessionCookie.header(cookies)
        guard header.contains("SESSDATA=") else { throw CookieImportError.missingSessdata }

        var account = try await Bilibili.account(cookie: header)
        let customAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customAlias.isEmpty { account.alias = customAlias }
        try await CredentialStore.shared.save(cookies, for: account.id)
        upsertAccount(account)
        cookieHealthByID[account.id] = BilibiliSigning.inspectCookieHealth(header)
        statusByID[account.id] = "已验证"
        accountsNeedingLogin.remove(account.id)
        log("账号", "已手动导入账号 \(account.displayName)", accountID: account.id, accountName: account.displayName)
        notify("账号导入成功：\(account.displayName)", kind: .general)
        if guarding && syncedAccounts.contains(account.id) {
            hotRecoverAccountInGuard(account, cookieHeader: header)
        } else {
            refresh()
        }
    }

    func openLoginInBrowser() {
        NSWorkspace.shared.open(Bilibili.loginURL)
        log("账号", "已在系统浏览器打开 B 站登录页")
    }

    private func upsertAccount(_ account: Account) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            var updated = account
            if updated.alias.isEmpty { updated.alias = accounts[index].alias }
            accounts[index] = updated
        } else {
            accounts.append(account)
        }
        if accounts.count == 1 || syncedAccounts.isEmpty {
            setSync(true, for: account.id)
        }
        saveAccounts()
        selectedID = account.id
    }

    func refreshAllCookieHealth(only targetIDs: Set<Int64>? = nil) {
        let accountIDs = accounts
            .map(\.id)
            .filter { uid in
                !accountsBeingRemoved.contains(uid) && (targetIDs?.contains(uid) ?? true)
            }
        guard !accountIDs.isEmpty else { return }
        if targetIDs == nil {
            cookieHealthTransientFailedIDs.removeAll()
        } else {
            cookieHealthTransientFailedIDs.subtract(accountIDs)
        }
        cookieHealthRefreshToken &+= 1
        let token = cookieHealthRefreshToken
        Task { [weak self] in
            await AccountPolling.run(accounts: accountIDs, limit: 4, fetch: { uid -> CookieVerificationOutcome in
                var health: CookieHealth?
                do {
                    let cookies = try await CredentialStore.shared.load(uid)
                    let header = SessionCookie.header(cookies)
                    let inspected = BilibiliSigning.inspectCookieHealth(header)
                    health = inspected
                    guard inspected.hasSessdata, !header.isEmpty else {
                        return .failed(health: inspected, error: BiliError.signedOut)
                    }
                    let verified = try await Bilibili.account(cookie: header)
                    return .verified(health: inspected, matchedID: verified.id == uid)
                } catch {
                    return .failed(health: health, error: error)
                }
            }, receive: { [weak self] uid, outcome in
                guard let self,
                      self.cookieHealthRefreshToken == token,
                      let acc = self.accounts.first(where: { $0.id == uid }),
                      !self.accountsBeingRemoved.contains(uid) else { return }
                switch outcome {
                case let .verified(health, matchedID):
                    self.cookieHealthTransientFailedIDs.remove(uid)
                    self.cookieHealthByID[uid] = health
                    if matchedID {
                        self.statusByID[uid] = "已验证"
                        self.accountsNeedingLogin.remove(uid)
                    } else {
                        self.statusByID[uid] = "账号不匹配"
                        self.accountsNeedingLogin.insert(uid)
                    }
                case let .failed(health, error):
                    if let health {
                        self.cookieHealthByID[uid] = health
                    }
                    let hadIssue = self.accountsNeedingLogin.contains(uid)
                    if let health, !health.hasSessdata {
                        self.accountsNeedingLogin.insert(uid)
                    }
                    self.statusByID[uid] = error.localizedDescription
                    self.recordLoginIssue(error, for: uid)
                    if BilibiliNetworkRetry.isTransientTransportError(error) && !self.accountsNeedingLogin.contains(uid) {
                        self.cookieHealthTransientFailedIDs.insert(uid)
                    } else {
                        self.cookieHealthTransientFailedIDs.remove(uid)
                    }
                    if !hadIssue && self.accountsNeedingLogin.contains(uid) {
                        self.log(
                            "账号",
                            "登录已过期或凭据失效，请重新登录",
                            level: "warning",
                            accountID: uid,
                            accountName: acc.displayName
                        )
                        self.notify(
                            "[\(acc.displayName)] 登录已过期，请重新登录",
                            kind: .accountIssue,
                            level: "warning"
                        )
                    }
                }
            })
        }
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

    private func saveCurrentRoomProfile() {
        guard let id = roomID else { return }
        saveProfile(
            for: id,
            activityURL: activityInput,
            taskIDs: taskInput,
            manualStageLabel: manualStageLabel
        )
    }

    private func saveProfile(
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
        if let outgoingRoomID = roomID {
            saveProfile(
                for: outgoingRoomID,
                activityURL: activityInput,
                taskIDs: taskInput,
                manualStageLabel: manualStageLabel
            )
        }
        selectedRewardStage = nil
        lastSessionSummary = nil
        roomInput = id
        if let targetRoomID = Bilibili.roomID(id), let profile = roomProfiles[targetRoomID] {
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
        cancelAutoStartMonitor()
        rediscover()
    }

    private func recordRecentRoom(_ info: RoomInfo) {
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

    func verify(_ account: Account) {
        guard statusByID[account.id] != "验证中" else { return }
        statusByID[account.id] = "验证中"
        Task {
            do {
                let cookies = try await CredentialStore.shared.load(account.id)
                let header = SessionCookie.header(cookies)
                let health = BilibiliSigning.inspectCookieHealth(header)
                cookieHealthByID[account.id] = health
                guard !header.isEmpty, health.hasSessdata else { throw BiliError.signedOut }
                let verified = try await Bilibili.account(cookie: header)
                guard accounts.contains(where: { $0.id == account.id }) else { return }
                statusByID[account.id] = verified.id == account.id ? "已验证" : "账号不匹配"
                if verified.id == account.id { accountsNeedingLogin.remove(account.id) }
            } catch {
                guard accounts.contains(where: { $0.id == account.id }) else { return }
                statusByID[account.id] = error.localizedDescription
                recordLoginIssue(error, for: account.id)
            }
        }
    }

    func rename(_ uid: Int64, to name: String) {
        guard let index = accounts.firstIndex(where: { $0.id == uid }) else { return }
        accounts[index].alias = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saveAccounts()
    }

    func remove(_ uid: Int64) {
        guard accountsBeingRemoved.insert(uid).inserted else { return }
        accountGuardMutationTokens[uid] = (accountGuardMutationTokens[uid] ?? 0) &+ 1
        accountGuardMutationTasks.removeValue(forKey: uid)?.cancel()
        Task {
            defer { accountsBeingRemoved.remove(uid) }
            if let coordinator = multiWatcher, guarding {
                let remainingActive = await coordinator.stopAccount(uid)
                let residualEvents = await coordinator.drainEvents()
                for item in residualEvents {
                    let isAccountEvent = item.accountID > 0
                    log(
                        item.event.category,
                        item.event.message,
                        level: item.event.level,
                        accountID: isAccountEvent ? item.accountID : nil,
                        accountName: isAccountEvent ? item.accountName : nil
                    )
                }
                if !remainingActive && self.multiWatcher === coordinator {
                    stopGuard()
                }
            }
            do { try await CredentialStore.shared.remove(uid) }
            catch { message = "无法从钥匙串移除账号"; return }
            accounts.removeAll { $0.id == uid }
            statusByID[uid] = nil
            cookieHealthByID[uid] = nil
            accountsNeedingLogin.remove(uid)
            cookieHealthTransientFailedIDs.remove(uid)
            autoClaimAttentionAccountIDs.remove(uid)
            accountSync[uid] = nil
            completedInSessionAccountIDs.remove(uid)
            consecutiveCompletedPollsByAccount.removeValue(forKey: uid)
            guardSnapshotsByID.removeValue(forKey: uid)
            activeGuardAccountIDs.remove(uid)
            setSync(false, for: uid)
            if selectedID == uid { selectedID = accounts.first?.id }
            saveAccounts()
            reconcileAutoStartMonitor()
        }
    }

    private func saveAccounts() {
        if let data = try? JSONEncoder().encode(accounts) { prefs.set(data, forKey: "accounts") }
    }

    private func switchAccount() {
        prefs.set(selectedID.map { NSNumber(value: $0) }, forKey: "selected")
        selectedRewardStage = nil
        stopPlayback()
        activity = nil
        actionMessage = nil
        if let account { verify(account) }
        if !guarding { refreshIdleProgressIfStale() }
    }

    func setSync(_ enabled: Bool, for uid: Int64) {
        let wasSynced = syncedAccounts.contains(uid)
        if enabled { syncedAccounts.insert(uid) } else { syncedAccounts.remove(uid) }
        prefs.set(syncedAccounts.sorted().map(String.init), forKey: "syncedAccounts")
        guard !accountsBeingRemoved.contains(uid) else { return }
        if !guarding {
            if enabled && !wasSynced {
                refreshIdleProgressIfStale()
            }
            return
        }
        if enabled {
            if !activeGuardAccountIDs.contains(uid) {
                joinGuardingAccount(uid)
            }
        } else if wasSynced || activeGuardAccountIDs.contains(uid) || guardSnapshotsByID[uid] != nil {
            stopGuardingAccount(uid)
        }
    }

    private func makeSessionWatchOptions(for acc: Account, cookieHeader: String) -> WatchOptions? {
        guard let targetRoomID = activeGuardRoomID ?? roomID else { return nil }
        let threads = guarding ? activeGuardThreads : watchThreads.clamped(to: 1...WatchOptions.maxWatchThreads)
        return WatchOptions(
            accountID: acc.id,
            accountName: acc.displayName,
            cookie: cookieHeader,
            roomID: targetRoomID,
            activityURL: guarding ? activeGuardActivityURL : Bilibili.officialURL(activityInput),
            checkInterval: defaultPollSeconds,
            autoClaim: autoClaim,
            manualTaskIDs: guarding ? activeGuardManualTaskIDs : Bilibili.taskIDs(taskInput),
            watchThreads: threads,
            manualStageLabel: guarding ? activeGuardStageLabel : manualStageLabel,
            autoClaimPolicy: autoClaimPolicy
        )
    }

    private func enqueueAccountGuardMutation(
        for uid: Int64,
        operation: @escaping @MainActor (UInt64, UInt64) async -> Void
    ) {
        let sessionToken = guardSessionToken
        let nextToken = (accountGuardMutationTokens[uid] ?? 0) &+ 1
        accountGuardMutationTokens[uid] = nextToken
        let previous = accountGuardMutationTasks[uid]
        accountGuardMutationTasks[uid] = Task { [weak self] in
            if let previous {
                await previous.value
            }
            guard let self,
                  self.guardSessionToken == sessionToken,
                  self.accountGuardMutationTokens[uid] == nextToken else {
                return
            }
            await operation(sessionToken, nextToken)
        }
    }

    func joinGuardingAccount(_ uid: Int64) {
        guard guarding,
              accounts.contains(where: { $0.id == uid }),
              !accountsBeingRemoved.contains(uid) else {
            return
        }
        if !syncedAccounts.contains(uid) {
            syncedAccounts.insert(uid)
            prefs.set(syncedAccounts.sorted().map(String.init), forKey: "syncedAccounts")
        }
        completedInSessionAccountIDs.remove(uid)
        consecutiveCompletedPollsByAccount.removeValue(forKey: uid)

        enqueueAccountGuardMutation(for: uid) { [weak self] sessionToken, _ in
            guard let self else { return }
            if self.multiWatcher == nil, let startTask = self.startGuardTask {
                await startTask.value
            }
            guard self.guardSessionToken == sessionToken,
                  self.guarding,
                  let coordinator = self.multiWatcher,
                  let acc = self.accounts.first(where: { $0.id == uid }),
                  !self.accountsBeingRemoved.contains(uid) else {
                return
            }
            do {
                let cookies = try await CredentialStore.shared.load(uid)
                guard self.guardSessionToken == sessionToken,
                      self.guarding,
                      self.multiWatcher === coordinator,
                      !self.accountsBeingRemoved.contains(uid) else {
                    return
                }
                let header = SessionCookie.header(cookies)
                let inspected = BilibiliSigning.inspectCookieHealth(header)
                self.cookieHealthByID[uid] = inspected
                guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                guard let options = self.makeSessionWatchOptions(for: acc, cookieHeader: header) else { return }
                let added = await coordinator.addAccount(options)
                guard self.guardSessionToken == sessionToken,
                      self.multiWatcher === coordinator else {
                    return
                }
                let residualEvents = await coordinator.drainEvents()
                self.handleDrainedEvents(residualEvents, multiAccount: self.activeGuardAccountIDs.count > 1 || added)
                if added {
                    self.activeGuardAccountIDs.insert(uid)
                    self.accountsNeedingLogin.remove(uid)
                    let snap = await coordinator.snapshot(includeWorkers: false)
                    guard self.guardSessionToken == sessionToken,
                          self.multiWatcher === coordinator else {
                        return
                    }
                    self.applyTelemetrySnapshot(snap)
                    if let accSnap = snap.accounts.first(where: { $0.accountID == uid }) {
                        self.guardSnapshotsByID[uid] = accSnap
                    }
                }
            } catch {
                guard self.guardSessionToken == sessionToken else { return }
                self.recordLoginIssue(error, for: uid)
                self.log(
                    "账号",
                    "加入当前挂宝失败：\(error.localizedDescription)",
                    level: "warning",
                    accountID: uid,
                    accountName: acc.displayName
                )
                self.message = "\(acc.displayName)：\(error.localizedDescription)"
            }
        }
    }

    func stopGuardingAccount(_ uid: Int64) {
        guard guarding else { return }
        if syncedAccounts.count > 1, syncedAccounts.remove(uid) != nil {
            prefs.set(syncedAccounts.sorted().map(String.init), forKey: "syncedAccounts")
        }
        enqueueAccountGuardMutation(for: uid) { [weak self] sessionToken, _ in
            guard let self else { return }
            if self.multiWatcher == nil, let startTask = self.startGuardTask {
                await startTask.value
            }
            guard self.guardSessionToken == sessionToken,
                  self.guarding,
                  let coordinator = self.multiWatcher else {
                return
            }
            let name = self.accounts.first(where: { $0.id == uid })?.displayName
                ?? self.guardSnapshotsByID[uid]?.accountName
                ?? String(uid)
            let remainingActive = await coordinator.stopAccount(uid)
            guard self.guardSessionToken == sessionToken,
                  self.multiWatcher === coordinator else {
                return
            }
            let residualEvents = await coordinator.drainEvents()
            self.handleDrainedEvents(residualEvents, multiAccount: self.activeGuardAccountIDs.count > 1)
            self.activeGuardAccountIDs.remove(uid)
            self.guardSnapshotsByID.removeValue(forKey: uid)
            self.consecutiveCompletedPollsByAccount.removeValue(forKey: uid)
            self.completedInSessionAccountIDs.remove(uid)
            if self.accountSync[uid]?.claiming == true {
                self.accountSync[uid]?.claiming = false
            }
            self.log("账号", "已停止该账号当前挂宝", accountID: uid, accountName: name)
            if !remainingActive {
                self.stopGuard(userInitiated: true)
                return
            }
            let snap = await coordinator.snapshot(includeWorkers: false)
            guard self.guardSessionToken == sessionToken,
                  self.multiWatcher === coordinator else {
                return
            }
            self.applyTelemetrySnapshot(snap)
        }
    }

    private func hotRecoverAccountInGuard(_ account: Account, cookieHeader: String) {
        guard guarding, syncedAccounts.contains(account.id), !accountsBeingRemoved.contains(account.id) else { return }
        let uid = account.id
        enqueueAccountGuardMutation(for: uid) { [weak self] sessionToken, _ in
            guard let self else { return }
            if self.multiWatcher == nil, let startTask = self.startGuardTask {
                await startTask.value
            }
            guard self.guardSessionToken == sessionToken,
                  self.guarding,
                  let coordinator = self.multiWatcher,
                  self.syncedAccounts.contains(uid),
                  !self.accountsBeingRemoved.contains(uid),
                  let freshAcc = self.accounts.first(where: { $0.id == uid }),
                  let options = self.makeSessionWatchOptions(for: freshAcc, cookieHeader: cookieHeader) else {
                return
            }
            self.completedInSessionAccountIDs.remove(uid)
            self.consecutiveCompletedPollsByAccount.removeValue(forKey: uid)
            let replaced = await coordinator.replaceAccount(options)
            guard self.guardSessionToken == sessionToken,
                  self.multiWatcher === coordinator else {
                return
            }
            let residualEvents = await coordinator.drainEvents()
            self.handleDrainedEvents(residualEvents, multiAccount: self.activeGuardAccountIDs.count > 1 || replaced)
            if replaced {
                self.activeGuardAccountIDs.insert(uid)
                let snap = await coordinator.snapshot(includeWorkers: false)
                guard self.guardSessionToken == sessionToken,
                      self.multiWatcher === coordinator else {
                    return
                }
                self.applyTelemetrySnapshot(snap)
                if let accSnap = snap.accounts.first(where: { $0.accountID == uid }) {
                    self.guardSnapshotsByID[uid] = accSnap
                }
            }
        }
    }

    // MARK: - Multi-Threaded Headless Guarding

    func toggleGuard() {
        if guarding {
            stopGuard(userInitiated: true)
        } else {
            startGuard()
        }
    }

    func startGuard(ignoreAutoStopForSession: Bool = false) {
        guard !guarding else { return }
        guard !isClaiming else {
            message = "领奖完成后即可开始挂宝"
            return
        }
        guard let targetRoomID = roomID else {
            message = "请输入有效的直播间号或链接"
            return
        }

        var participating = accounts.filter { syncedAccounts.contains($0.id) && !accountsBeingRemoved.contains($0.id) }
        if participating.isEmpty, let current = account, !accountsBeingRemoved.contains(current.id) {
            participating = [current]
            setSync(true, for: current.id)
        }
        guard !participating.isEmpty else {
            message = "请先登录并勾选至少一个参与挂宝的账号"
            return
        }

        guardSessionToken &+= 1
        let sessionToken = guardSessionToken
        let scopeKey = currentRoomScopeKey

        startGuardTask?.cancel()
        snapshotPollTask?.cancel()
        actionMessage = nil
        lastSessionSummary = nil
        completedInSessionAccountIDs.removeAll()
        consecutiveCompletedPollsByAccount.removeAll()
        guardSnapshotsByID.removeAll()
        sessionSuppressAutoStop = ignoreAutoStopForSession

        let inputs = participating.map { progressInput(for: $0, participating: true) }
        let plan = MultiAccountProgressEvaluator.accountsToStart(
            inputs,
            autoStopWhenCompleted: autoStopWhenCompleted,
            ignoreAutoStopForSession: ignoreAutoStopForSession
        )
        let startIDs = Set(plan.toStart)
        let accountsToLaunch = participating.filter { startIDs.contains($0.id) }
        let skippedAccounts = participating.filter { !startIDs.contains($0.id) }
        if !skippedAccounts.isEmpty {
            let names = skippedAccounts.map(\.displayName).joined(separator: "、")
            log("挂宝", "以下账号本场奖励已全部领完，本次自动跳过：\(names)")
        }
        let healthyToLaunch = accountsToLaunch.filter { !accountsNeedingLogin.contains($0.id) }
        let expiredSkipped = accountsToLaunch.filter { accountsNeedingLogin.contains($0.id) }
        if !healthyToLaunch.isEmpty && !expiredSkipped.isEmpty {
            let names = expiredSkipped.map(\.displayName).joined(separator: "、")
            log("账号", "以下账号登录已过期，本次自动跳过：\(names)", level: "warning")
        }
        let launchTargets = healthyToLaunch.isEmpty ? accountsToLaunch : healthyToLaunch

        let threads = watchThreads.clamped(to: 1...WatchOptions.maxWatchThreads)
        let interval = defaultPollSeconds
        let autoClaimEnabled = autoClaim
        let claimPolicy = autoClaimPolicy
        let manualIDs = Bilibili.taskIDs(taskInput)
        let stageLabel = manualStageLabel
        let customActivityURL = Bilibili.officialURL(activityInput)
        let initialWaitingForLive = (roomInfo?.roomID ?? 0) > 0 && (roomInfo?.isLive == false)
        let initialOffline = isNetworkOffline

        cancelIdleRefresh()
        cancelAutoStartMonitor()
        manuallyPausedAutoStartKey = nil
        autoClaimAttentionAccountIDs.removeAll()
        activeGuardRoomID = targetRoomID
        activeGuardActivityURL = customActivityURL
        activeGuardManualTaskIDs = manualIDs
        activeGuardStageLabel = stageLabel
        activeGuardThreads = threads
        activeGuardAccountIDs = Set(launchTargets.map(\.id))
        guarding = true
        beginPreventSleep()
        telemetry.reset()
        telemetry.seedConfigured(
            accountCount: launchTargets.count,
            perAccountThreads: threads,
            isWaitingForLive: initialWaitingForLive,
            networkOffline: initialOffline
        )

        startGuardTask = Task { [weak self] in
            var optionsList: [WatchOptions] = []
            for acc in launchTargets {
                guard !Task.isCancelled else { return }
                do {
                    let cookies = try await CredentialStore.shared.load(acc.id)
                    let header = SessionCookie.header(cookies)
                    let inspected = BilibiliSigning.inspectCookieHealth(header)
                    guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                    optionsList.append(WatchOptions(
                        accountID: acc.id,
                        accountName: acc.displayName,
                        cookie: header,
                        roomID: targetRoomID,
                        activityURL: customActivityURL,
                        checkInterval: interval,
                        autoClaim: autoClaimEnabled,
                        manualTaskIDs: manualIDs,
                        watchThreads: threads,
                        manualStageLabel: stageLabel,
                        autoClaimPolicy: claimPolicy
                    ))
                } catch {
                    guard let self, self.guardSessionToken == sessionToken else { return }
                    self.recordLoginIssue(error, for: acc.id)
                    self.log(
                        "账号",
                        error.localizedDescription,
                        level: "warning",
                        accountID: acc.id,
                        accountName: acc.displayName
                    )
                }
            }

            guard let self, !Task.isCancelled, self.guardSessionToken == sessionToken, self.guarding else {
                return
            }

            optionsList.removeAll { opt in
                self.accountsBeingRemoved.contains(opt.accountID)
                    || !self.syncedAccounts.contains(opt.accountID)
                    || !self.accounts.contains { $0.id == opt.accountID }
            }
            guard !optionsList.isEmpty else {
                self.guardSessionToken &+= 1
                self.guarding = false
                self.startGuardTask = nil
                self.clearActiveGuardSessionMetadata()
                self.activeGuardAccountIDs.removeAll()
                self.telemetry.reset()
                self.endPreventSleep()
                self.message = "所选账号的登录凭据不可用，请重新登录"
                self.reconcileAutoStartMonitor()
                return
            }

            let coordinator = MultiAccountWatcher(optionsList: optionsList)
            self.multiWatcher = coordinator
            self.activeGuardAccountIDs = Set(optionsList.map(\.accountID))
            let roomKnownOffline = self.roomInfo != nil && self.roomInfo?.isLive == false
            let currentlyOffline = self.isNetworkOffline
            self.telemetry.seedConfigured(
                accountCount: optionsList.count,
                perAccountThreads: threads,
                isWaitingForLive: roomKnownOffline,
                networkOffline: currentlyOffline
            )
            if currentlyOffline {
                await coordinator.setNetworkAvailable(false)
            }
            await coordinator.start()
            if self.isNetworkOffline != currentlyOffline {
                await coordinator.setNetworkAvailable(!self.isNetworkOffline)
            }

            guard !Task.isCancelled, self.guardSessionToken == sessionToken, self.guarding else {
                if self.multiWatcher === coordinator { self.multiWatcher = nil }
                _ = await coordinator.stop()
                return
            }

            self.startGuardTask = nil
            if self.roomInfo != nil && self.roomInfo?.isLive == false {
                let waitingSummary: String
                if optionsList.count > 1 {
                    waitingSummary = "开始等待开播：房间 \(targetRoomID)（\(optionsList.count) 个账号，开播后自动启动每号 \(threads) 路）"
                } else {
                    waitingSummary = "开始等待开播：房间 \(targetRoomID)（开播后自动启动 \(threads) 路并发）"
                }
                self.log("挂宝", waitingSummary)
                self.notify(waitingSummary, kind: .liveStart)
            } else if optionsList.count > 1 {
                let totalRoutes = optionsList.count * threads
                let startSummary = "开始挂宝：房间 \(targetRoomID)（\(optionsList.count) 个账号，每号 \(threads) 路，共 \(totalRoutes) 路）"
                self.log("挂宝", startSummary)
                self.notify(startSummary, kind: .liveStart)
            } else {
                let startSummary = "开始挂宝：房间 \(targetRoomID)（\(threads) 路并发）"
                self.log("挂宝", startSummary)
                self.notify(startSummary, kind: .liveStart)
            }
            self.startSnapshotPolling(for: coordinator, sessionToken: sessionToken, scopeKey: scopeKey)
        }
    }

    private func startSnapshotPolling(for coordinator: MultiAccountWatcher, sessionToken: UInt64, scopeKey: String) {
        snapshotPollTask?.cancel()
        snapshotPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.guardSessionToken == sessionToken,
                      self.multiWatcher === coordinator else { break }

                let snap = await coordinator.snapshot(includeWorkers: false)
                let events = await coordinator.drainEvents()

                guard !Task.isCancelled,
                      self.guardSessionToken == sessionToken,
                      self.multiWatcher === coordinator else { break }

                self.applyTelemetrySnapshot(snap)
                let liveSnapAccounts = snap.accounts.filter { accSnap in
                    self.accounts.contains(where: { $0.id == accSnap.accountID })
                        && !self.accountsBeingRemoved.contains(accSnap.accountID)
                }
                var nextSnapshotsByID: [Int64: AccountWatchSnapshot] = [:]
                nextSnapshotsByID.reserveCapacity(liveSnapAccounts.count)
                for accSnap in liveSnapAccounts {
                    nextSnapshotsByID[accSnap.accountID] = accSnap
                }
                self.guardSnapshotsByID = nextSnapshotsByID
                let activeIDs = Set(liveSnapAccounts.filter { !$0.loginExpired }.map(\.accountID))
                if self.activeGuardAccountIDs != activeIDs { self.activeGuardAccountIDs = activeIDs }

                if let firstRoom = snap.accounts.compactMap(\.room).first(where: { $0.roomID > 0 }) {
                    if self.roomInfo != firstRoom {
                        self.roomInfo = firstRoom
                        self.recordRecentRoom(firstRoom)
                    }
                }
                for accSnap in snap.accounts {
                    guard self.accounts.contains(where: { $0.id == accSnap.accountID }),
                          !self.accountsBeingRemoved.contains(accSnap.accountID) else { continue }
                    let existing = self.accountSync[accSnap.accountID, default: AccountSync()]
                    var updated = existing
                    if !accSnap.allTasks.isEmpty || accSnap.lastTaskSync != nil {
                        updated.applyTasks(accSnap.allTasks, focused: accSnap.focusedGroup, scopeKey: scopeKey)
                        if let taskSync = accSnap.lastTaskSync {
                            updated.lastSync = taskSync
                            updated.lastAttemptAt = taskSync
                        } else if existing.roomScopeKey != scopeKey || !self.isSyncFreshForCurrentDay(existing) {
                            updated.lastSync = nil
                        }
                    }
                    updated.issue = accSnap.issue
                    updated.claiming = accSnap.claiming
                    updated.taskMonitorDegraded = accSnap.taskMonitorDegraded
                    updated.syncing = false
                    if updated != existing {
                        self.accountSync[accSnap.accountID] = updated
                    }
                    if updated.claimableCount == 0 {
                        self.autoClaimAttentionAccountIDs.remove(accSnap.accountID)
                    }
                    if accSnap.loginExpired {
                        self.accountsNeedingLogin.insert(accSnap.accountID)
                        self.statusByID[accSnap.accountID] = "登录已过期"
                    }
                }
                self.handleDrainedEvents(events, multiAccount: snap.accounts.count > 1)
                if !snap.running {
                    if !snap.accounts.isEmpty && snap.accounts.allSatisfy(\.loginExpired) && self.completedInSessionAccountIDs.isEmpty {
                        self.log("挂宝", "所有参与账号登录已过期，挂宝已自动停止", level: "warning")
                        self.notify("所有参与账号登录已过期，挂宝已自动停止", kind: .accountIssue, level: "warning")
                    }
                    self.captureLastSessionSummary(completedAllRewards: false)
                    self.guardSessionToken &+= 1
                    self.guarding = false
                    self.sessionSuppressAutoStop = false
                    self.multiWatcher = nil
                    self.snapshotPollTask = nil
                    self.clearActiveGuardSessionMetadata()
                    self.completedInSessionAccountIDs.removeAll()
                    self.consecutiveCompletedPollsByAccount.removeAll()
                    self.guardSnapshotsByID.removeAll()
                    self.activeGuardAccountIDs.removeAll()
                    self.telemetry.reset()
                    self.endPreventSleep()
                    self.reconcileAutoStartMonitor()
                    break
                }
                if self.autoStopWhenCompleted && !self.sessionSuppressAutoStop && self.guarding && !liveSnapAccounts.isEmpty {
                    let now = Date()
                    let pollInputs: [AccountProgressInput] = liveSnapAccounts.map { accSnap in
                        let sync = self.accountSync[accSnap.accountID]
                        let synced = sync?.lastSync != nil && sync?.roomScopeKey == scopeKey
                        let fresh = synced ? (sync.map { self.isSyncFreshForCurrentDay($0, now: now) } ?? false) : false
                        let progress = sync?.overallProgress ?? .empty
                        let claimable = sync?.claimableCount ?? accSnap.allTasks.filter { !$0.isUtilityTimer && $0.isClaimable }.count
                        let completedAutoStopped = self.completedInSessionAccountIDs.contains(accSnap.accountID)
                        let allClaimed = progress.allClaimed
                        let isActive = !accSnap.loginExpired && !completedAutoStopped && accSnap.running
                        let completedThisPoll = isActive
                            && synced
                            && fresh
                            && !accSnap.taskMonitorDegraded
                            && allClaimed
                            && claimable == 0
                            && !accSnap.claiming
                        if completedThisPoll {
                            self.consecutiveCompletedPollsByAccount[accSnap.accountID, default: 0] += 1
                        } else {
                            self.consecutiveCompletedPollsByAccount[accSnap.accountID] = 0
                        }
                        let streakMet = (self.consecutiveCompletedPollsByAccount[accSnap.accountID] ?? 0) >= 2
                        return AccountProgressInput(
                            accountID: accSnap.accountID,
                            accountName: accSnap.accountName,
                            participating: true,
                            synced: synced,
                            isSyncFreshForCurrentDay: fresh,
                            running: accSnap.running,
                            loginExpired: accSnap.loginExpired,
                            needsLogin: self.accountsNeedingLogin.contains(accSnap.accountID),
                            claiming: accSnap.claiming,
                            syncing: false,
                            taskMonitorDegraded: accSnap.taskMonitorDegraded,
                            issue: accSnap.issue,
                            cookieMissingSummary: nil,
                            currentMinutes: progress.current,
                            targetMinutes: progress.target,
                            hasConfirmedProgress: progress.hasConfirmedProgress,
                            claimableCount: claimable,
                            receivedCount: progress.receivedCount,
                            totalCount: progress.totalCount,
                            allWatchCompleted: progress.allCompleted,
                            allClaimed: allClaimed && streakMet,
                            configuredThreads: accSnap.configuredThreads,
                            acceptedThreads: accSnap.acceptedCount,
                            serverCreditRate: accSnap.serverCreditRate,
                            completedAutoStopped: completedAutoStopped
                        )
                    }

                    let completionAction = MultiAccountProgressEvaluator.evaluateActiveSession(
                        pollInputs,
                        autoStopWhenCompleted: true,
                        ignoreAutoStopForSession: false
                    )
                    var shouldExitPollLoop = false
                    switch completionAction {
                    case .none:
                        break
                    case .stopEntireSession:
                        self.captureLastSessionSummary(completedAllRewards: true)
                        let avgSuffix = self.currentRoomLastSessionSummary.map { "（\($0.formattedSentenceText)）" } ?? ""
                        let msg = "当前场次奖励已全部领完，已自动停止挂宝\(avgSuffix)"
                        self.log("挂宝", msg)
                        self.notify(msg, kind: .reward)
                        self.stopGuard(preserveCapturedSummary: true)
                        shouldExitPollLoop = true
                    case .stopCompletedAccounts(let accountIDs):
                        for id in accountIDs {
                            let remainingActive = await coordinator.stopAccount(id)
                            guard !Task.isCancelled,
                                  self.guardSessionToken == sessionToken,
                                  self.multiWatcher === coordinator else {
                                shouldExitPollLoop = true
                                break
                            }
                            let residualEvents = await coordinator.drainEvents()
                            guard !Task.isCancelled,
                                  self.guardSessionToken == sessionToken,
                                  self.multiWatcher === coordinator else {
                                shouldExitPollLoop = true
                                break
                            }
                            self.handleDrainedEvents(residualEvents, multiAccount: snap.accounts.count > 1)
                            self.consecutiveCompletedPollsByAccount.removeValue(forKey: id)
                            self.guardSnapshotsByID.removeValue(forKey: id)
                            self.activeGuardAccountIDs.remove(id)
                            if self.accounts.contains(where: { $0.id == id }) && !self.accountsBeingRemoved.contains(id) {
                                self.completedInSessionAccountIDs.insert(id)
                                let name = self.accounts.first(where: { $0.id == id })?.displayName
                                    ?? snap.accounts.first(where: { $0.accountID == id })?.accountName
                                    ?? String(id)
                                self.log("挂宝", "当前场次奖励已全部领完，已自动停止该账号挂宝", accountID: id, accountName: name)
                                self.notify("[\(name)] 当前场次奖励已全部领完，已自动停止该账号挂宝", kind: .reward)
                            }
                            if !remainingActive {
                                self.captureLastSessionSummary(completedAllRewards: true)
                                let avgSuffix = self.currentRoomLastSessionSummary.map { "（\($0.formattedSentenceText)）" } ?? ""
                                let msg = "当前场次奖励已全部领完，已自动停止挂宝\(avgSuffix)"
                                self.log("挂宝", msg)
                                self.notify(msg, kind: .reward)
                                self.stopGuard(preserveCapturedSummary: true)
                                shouldExitPollLoop = true
                                break
                            }
                        }
                        if !shouldExitPollLoop {
                            let refreshedSnap = await coordinator.snapshot(includeWorkers: false)
                            guard !Task.isCancelled,
                                  self.guardSessionToken == sessionToken,
                                  self.multiWatcher === coordinator else {
                                break
                            }
                            self.applyTelemetrySnapshot(refreshedSnap)
                        }
                    }
                    if shouldExitPollLoop { break }
                } else {
                    self.consecutiveCompletedPollsByAccount.removeAll()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func applyTelemetrySnapshot(_ snap: MultiAccountWatchSnapshot) {
        let preserveInitialWaiting = snap.lastRoomCheckAt == nil
            && snap.totalAccepted == 0
            && !snap.networkOffline
            && roomInfo != nil
            && roomInfo?.isLive == false
        telemetry.apply(snap, preserveWaitingForLive: preserveInitialWaiting)
    }

    private func clearActiveGuardSessionMetadata() {
        activeGuardRoomID = nil
        activeGuardActivityURL = nil
        activeGuardManualTaskIDs = []
        activeGuardStageLabel = nil
        for (_, task) in accountGuardMutationTasks {
            task.cancel()
        }
        accountGuardMutationTasks.removeAll()
        accountGuardMutationTokens.removeAll()
    }

    private func captureLastSessionSummary(completedAllRewards: Bool) {
        guard let avg = telemetry.sessionAverageCreditRate, avg > 0 else { return }
        let accountCount = max(
            telemetry.activeAccountCount + completedInSessionAccountIDs.count,
            max(1, participatingAccounts.count)
        )
        let minutes = telemetry.maxActiveWatchMinutes > 0
            ? telemetry.maxActiveWatchMinutes
            : telemetry.maxLocalElapsedMinutes
        lastSessionSummary = LastSessionSummary(
            roomScopeKey: currentRoomScopeKey,
            averageRate: avg,
            rateRange: telemetry.sessionAverageCreditRateRange,
            activeMinutes: minutes,
            accountCount: accountCount,
            completedAllRewards: completedAllRewards,
            finishedAt: Date()
        )
    }

    func stopGuard(
        preserveCapturedSummary: Bool = false,
        userInitiated: Bool = false,
        reconcileAutoStart: Bool = true
    ) {
        if !preserveCapturedSummary {
            captureLastSessionSummary(completedAllRewards: false)
        }
        if userInitiated && guarding {
            manuallyPausedAutoStartKey = currentAutoStartPauseKey
        }
        guardSessionToken &+= 1
        startGuardTask?.cancel()
        startGuardTask = nil
        snapshotPollTask?.cancel()
        snapshotPollTask = nil
        clearActiveGuardSessionMetadata()
        completedInSessionAccountIDs.removeAll()
        consecutiveCompletedPollsByAccount.removeAll()
        guardSnapshotsByID.removeAll()
        activeGuardAccountIDs.removeAll()
        autoClaimAttentionAccountIDs.removeAll()
        sessionSuppressAutoStop = false
        endPreventSleep()
        let coordinator = multiWatcher
        multiWatcher = nil
        guarding = false
        telemetry.reset()
        for uid in accountSync.keys {
            if accountSync[uid]?.claiming == true {
                accountSync[uid]?.claiming = false
            }
        }
        if let coordinator {
            Task {
                _ = await coordinator.stop()
                let remaining = await coordinator.drainEvents()
                for item in remaining {
                    let isAccountEvent = item.accountID > 0
                    log(
                        item.event.category,
                        item.event.message,
                        level: item.event.level,
                        accountID: isAccountEvent ? item.accountID : nil,
                        accountName: isAccountEvent ? item.accountName : nil
                    )
                }
                log("挂宝", "挂宝已停止")
            }
        }
        if reconcileAutoStart {
            reconcileAutoStartMonitor()
        }
    }

    func fetchWorkerStatuses() async -> [WatchWorkerStatus] {
        guard let coordinator = multiWatcher, guarding else { return [] }
        return await coordinator.fetchAllWorkers()
    }

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        backgroundMemoryTrimTask?.cancel()
        backgroundMemoryTrimTask = nil
        if visible {
            refreshIdleProgressIfStale()
            return
        }
        stopPlayback()
        activity = nil
        if let flow = login {
            flow.cancel()
            login = nil
        }
        URLCache.shared.removeAllCachedResponses()
        backgroundMemoryTrimTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, !self.isMainWindowVisible else { return }
            URLCache.shared.removeAllCachedResponses()
            Darwin.malloc_zone_pressure_relief(nil, 0)
        }
    }

    func stop() {
        backgroundMemoryTrimTask?.cancel()
        backgroundMemoryTrimTask = nil
        cancelIdleRefresh()
        cancelAutoStartMonitor()
        networkMonitor.stop()
        wakeObserver.stop()
        stopGuard(reconcileAutoStart: false)
        endPreventSleep()
        stopPlayback()
    }

    // MARK: - Network, Wake & Auto-Start On Live Monitor

    private func handleNetworkStatusChanged(isConnected: Bool) {
        let offline = !isConnected
        if isNetworkOffline != offline {
            isNetworkOffline = offline
        }
        if offline {
            cancelIdleRefreshRetry()
            cancelAutoStartMonitor()
            log("挂宝", "检测到网络连接已断开，等待网络恢复", level: "warning")
            if guarding {
                telemetry.networkOffline = true
                telemetry.networkBadgeText = "网络已断开"
                telemetry.summaryText = "网络已断开，等待恢复后自动重连"
                if let watcher = multiWatcher {
                    Task { await watcher.setNetworkAvailable(false) }
                }
            }
        } else {
            log("挂宝", "网络连接已恢复")
            if !cookieHealthTransientFailedIDs.isEmpty {
                refreshAllCookieHealth(only: cookieHealthTransientFailedIDs)
            }
            if guarding {
                if let watcher = multiWatcher {
                    Task { await watcher.setNetworkAvailable(true) }
                }
            } else {
                refresh()
                reconcileAutoStartMonitor(forceReschedule: true)
            }
        }
    }

    private func handleSystemWillSleep() {
        if guarding {
            log("挂宝", "系统即将休眠")
        }
    }

    private func handleSystemWake() {
        log("挂宝", "系统已从休眠唤醒，正在同步状态")
        if !cookieHealthTransientFailedIDs.isEmpty && !isNetworkOffline {
            refreshAllCookieHealth(only: cookieHealthTransientFailedIDs)
        }
        if guarding {
            if let watcher = multiWatcher {
                Task { await watcher.handleSystemWake() }
            }
        } else {
            refresh()
            reconcileAutoStartMonitor(forceReschedule: true)
        }
    }

    private var currentAutoStartPauseKey: String {
        let dayEpoch = Int(ActivityParser.bilibiliDay(containing: Date()).timeIntervalSince1970)
        let stage = currentFocusedGroup?.groupLabel ?? ""
        return "\(currentRoomScopeKey)|\(dayEpoch)|\(stage)"
    }

    private func nextAutoStartBoundary(now: Date = Date()) -> (date: Date, label: String?)? {
        if let upcoming = nextUpcomingStage {
            return (Date(timeIntervalSince1970: upcoming.startTimestamp + 5.0), upcoming.label)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ActivityParser.bilibiliTimeZone
        if let nextDay = calendar.dateInterval(of: .day, for: now)?.end {
            return (nextDay.addingTimeInterval(5.0), nil)
        }
        return nil
    }

    private var hasConfirmedUnfinishedParticipatingAccount: Bool {
        participatingAccountInputs.contains { input in
            !input.loginExpired
                && !input.needsLogin
                && input.synced
                && input.isSyncFreshForCurrentDay
                && !input.allClaimed
        }
    }

    private func cancelAutoStartMonitor() {
        autoStartMonitorToken &+= 1
        autoStartMonitorTask?.cancel()
        autoStartMonitorTask = nil
        autoStartMonitorMode = nil
    }

    func reconcileAutoStartMonitor(forceReschedule: Bool = false) {
        let participating = participatingAccounts
        let hasEligible = participating.contains { !accountsNeedingLogin.contains($0.id) }
        let roomLive: Bool? = {
            guard let info = roomInfo, info.roomID > 0 else { return nil }
            return info.isLive
        }()
        let boundary = nextAutoStartBoundary()
        let action = AutoStartMonitorPlanner.decide(AutoStartMonitorInput(
            enabled: autoStartOnLive,
            guarding: guarding,
            claiming: isClaiming,
            networkOffline: isNetworkOffline,
            hasRoom: roomID != nil,
            hasEligibleAccounts: hasEligible,
            roomIsLive: roomLive,
            hasConfirmedUnfinished: hasConfirmedUnfinishedParticipatingAccount,
            allParticipatingClaimed: multiAccountSummary.allParticipatingClaimed,
            manuallyPausedCurrentStage: isManuallyPausedForAutoStart,
            nextBoundaryDate: boundary?.date,
            nextStageLabel: boundary?.label
        ))

        switch action {
        case .idle:
            cancelAutoStartMonitor()

        case .startNow:
            cancelAutoStartMonitor()
            let stageSuffix = currentFocusedGroup.flatMap { $0.groupLabel.isEmpty ? nil : "（\($0.groupLabel)）" } ?? ""
            let text = "检测到直播间已开播且当前场次未领完\(stageSuffix)，已自动开始挂宝"
            log("挂宝", text)
            notify(text, kind: .liveStart)
            startGuard()

        case .pollForLive(let interval):
            guard let targetRoomID = roomID else {
                cancelAutoStartMonitor()
                return
            }
            let scopeKey = currentRoomScopeKey
            let mode = AutoStartMonitorMode.pollingForLive(scopeKey: scopeKey)
            if !forceReschedule && autoStartMonitorMode == mode && autoStartMonitorTask != nil {
                return
            }
            autoStartMonitorToken &+= 1
            let token = autoStartMonitorToken
            autoStartMonitorTask?.cancel()
            autoStartMonitorMode = mode
            let checkImmediately = roomInfo == nil
            autoStartMonitorTask = Task { [weak self] in
                await self?.runLightweightLivePollLoop(
                    token: token,
                    roomID: targetRoomID,
                    expectedScopeKey: scopeKey,
                    interval: interval,
                    checkImmediately: checkImmediately
                )
            }

        case let .waitForNextBoundary(targetDate, stageLabel):
            let scopeKey = currentRoomScopeKey
            let key = "\(scopeKey)|\(stageLabel ?? "day")|\(Int(targetDate.timeIntervalSince1970))"
            let mode = AutoStartMonitorMode.waitingForBoundary(key: key, targetDate: targetDate, stageLabel: stageLabel)
            if !forceReschedule && autoStartMonitorMode == mode && autoStartMonitorTask != nil {
                return
            }
            autoStartMonitorToken &+= 1
            let token = autoStartMonitorToken
            autoStartMonitorTask?.cancel()
            autoStartMonitorMode = mode
            autoStartMonitorTask = Task { [weak self] in
                await self?.runBoundaryWaitLoop(
                    token: token,
                    expectedScopeKey: scopeKey,
                    targetDate: targetDate,
                    stageLabel: stageLabel
                )
            }
        }
    }

    private func runLightweightLivePollLoop(
        token: UInt64,
        roomID targetRoomID: String,
        expectedScopeKey: String,
        interval: TimeInterval,
        checkImmediately: Bool
    ) async {
        let client = LiveBilibiliClient(cookieHeader: "")
        defer {
            Task { await client.close() }
            if autoStartMonitorToken == token {
                autoStartMonitorTask = nil
                autoStartMonitorMode = nil
            }
        }

        var skipInitialSleep = checkImmediately
        while !Task.isCancelled && autoStartMonitorToken == token {
            if !skipInitialSleep {
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
            }
            skipInitialSleep = false

            guard !Task.isCancelled,
                  autoStartMonitorToken == token,
                  autoStartOnLive,
                  !guarding,
                  !isNetworkOffline,
                  currentRoomScopeKey == expectedScopeKey else {
                return
            }

            do {
                let info = try await client.getRoomInfo(roomID: targetRoomID)
                guard !Task.isCancelled,
                      autoStartMonitorToken == token,
                      autoStartOnLive,
                      !guarding,
                      !isNetworkOffline,
                      currentRoomScopeKey == expectedScopeKey else {
                    return
                }
                if info.roomID > 0 {
                    let wasLive = roomInfo?.isLive == true
                    if roomInfo != info {
                        roomInfo = info
                        recordRecentRoom(info)
                    }
                    if wasLive && !info.isLive {
                        manuallyPausedAutoStartKey = nil
                    }
                    if info.isLive {
                        if refreshing, let inFlight = refreshTask {
                            await inFlight.value
                        }
                        guard !Task.isCancelled,
                              autoStartMonitorToken == token,
                              autoStartOnLive,
                              !guarding,
                              !isNetworkOffline,
                              currentRoomScopeKey == expectedScopeKey else {
                            return
                        }
                        let needsProgressCheck = !hasConfirmedUnfinishedParticipatingAccount
                            || participatingAccounts.contains { acc in
                                guard !accountsNeedingLogin.contains(acc.id) else { return false }
                                guard let sync = accountSync[acc.id],
                                      sync.roomScopeKey == expectedScopeKey,
                                      let lastSync = sync.lastSync,
                                      isSyncFreshForCurrentDay(sync) else {
                                    return true
                                }
                                return Date().timeIntervalSince(lastSync) > 30
                            }
                        if needsProgressCheck {
                            refresh()
                            if let pending = refreshTask {
                                await pending.value
                            }
                            if Task.isCancelled || guarding || !autoStartOnLive || autoStartMonitorToken != token {
                                return
                            }
                            continue
                        }
                        reconcileAutoStartMonitor()
                        if Task.isCancelled || guarding || !autoStartOnLive || autoStartMonitorToken != token {
                            return
                        }
                    }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return }
            }
        }
    }

    private func runBoundaryWaitLoop(
        token: UInt64,
        expectedScopeKey: String,
        targetDate: Date,
        stageLabel: String?
    ) async {
        defer {
            if autoStartMonitorToken == token {
                autoStartMonitorTask = nil
                autoStartMonitorMode = nil
            }
        }

        while !Task.isCancelled && autoStartMonitorToken == token {
            let remaining = targetDate.timeIntervalSinceNow
            if remaining <= 0 { break }
            // Sleep in coarse chunks (up to 30m) far from target to minimize idle wakeups;
            // SystemWakeObserver reschedules immediately after sleep/wake.
            let chunk: TimeInterval = remaining > 600
                ? min(remaining - 60, 1800)
                : remaining
            do {
                try await Task.sleep(for: .seconds(chunk))
            } catch {
                return
            }
        }

        guard !Task.isCancelled,
              autoStartMonitorToken == token,
              autoStartOnLive,
              !guarding,
              !isNetworkOffline,
              currentRoomScopeKey == expectedScopeKey else {
            return
        }

        manuallyPausedAutoStartKey = nil
        if let stageLabel {
            log("挂宝", "下一场 \(stageLabel) 已到开放时间，正在检查直播间与奖励进度")
        } else {
            log("挂宝", "已进入新的一天，正在检查直播间与奖励进度")
        }

        if refreshing, let existingRefresh = refreshTask {
            await existingRefresh.value
        }
        guard !Task.isCancelled,
              autoStartMonitorToken == token,
              autoStartOnLive,
              !guarding,
              !isNetworkOffline,
              currentRoomScopeKey == expectedScopeKey else {
            return
        }
        autoStartMonitorTask = nil
        autoStartMonitorMode = nil
        if refreshing {
            pendingRefreshAfterCurrent = true
        } else {
            refresh()
        }
    }

    private func beginPreventSleep() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "\(AppMetadata.appName) 正在后台挂宝"
        )
    }

    private func endPreventSleep() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    // MARK: - Claiming & Manual Refresh

    func claimNow() {
        let candidateAccounts = batchClaimAccounts
        let scope = currentRoomScopeKey
        let hasAnySynced = candidateAccounts.contains { acc in
            guard let sync = accountSync[acc.id] else { return false }
            return sync.lastSync != nil && sync.roomScopeKey == scope
        }
        let filteredTargets: [Account]
        if hasAnySynced {
            let withClaimable = candidateAccounts.filter { acc in
                guard let sync = accountSync[acc.id],
                      sync.lastSync != nil,
                      sync.roomScopeKey == scope else { return false }
                return sync.claimableCount > 0
            }
            if !withClaimable.isEmpty {
                filteredTargets = withClaimable
            } else {
                let unsynced = candidateAccounts.filter { acc in
                    guard let sync = accountSync[acc.id] else { return true }
                    return sync.lastSync == nil || sync.roomScopeKey != scope
                }
                filteredTargets = unsynced.isEmpty ? candidateAccounts : unsynced
            }
        } else {
            filteredTargets = candidateAccounts
        }

        if guarding {
            let targetIDs = Set(filteredTargets.map(\.id))
            guard !targetIDs.isEmpty, let coordinator = multiWatcher else { return }
            Task {
                await coordinator.claimCompletedTasks(accountIDs: targetIDs)
                log("领奖", "已触发批量领奖")
            }
            return
        }

        guard !oneShotClaiming, accountsClaimingSingle.isEmpty else { return }
        guard let targetRoomID = roomID else { return }
        let targets = filteredTargets
        guard !targets.isEmpty else {
            message = "请先登录 B 站账号"
            return
        }

        oneShotClaiming = true
        let scopeKey = currentRoomScopeKey
        let manualIDs = Bilibili.taskIDs(taskInput)
        let stageLabel = manualStageLabel
        let customActivityURL = Bilibili.officialURL(activityInput)
        let claimPolicy = autoClaimPolicy

        Task {
            defer {
                oneShotClaiming = false
                reconcileAutoStartMonitor()
            }
            for acc in targets {
                do {
                    let cookies = try await CredentialStore.shared.load(acc.id)
                    guard accounts.contains(where: { $0.id == acc.id }), !accountsBeingRemoved.contains(acc.id) else { continue }
                    let header = SessionCookie.header(cookies)
                    let inspected = BilibiliSigning.inspectCookieHealth(header)
                    guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                    let watcher = LiveWatcher(options: WatchOptions(
                        accountID: acc.id,
                        accountName: acc.displayName,
                        cookie: header,
                        roomID: targetRoomID,
                        activityURL: customActivityURL,
                        autoClaim: false,
                        manualTaskIDs: manualIDs,
                        watchThreads: 1,
                        manualStageLabel: stageLabel,
                        autoClaimPolicy: claimPolicy
                    ))
                    await watcher.claimCompletedTasks()
                    await watcher.awaitClaimForTest()
                    let snap = await watcher.snapshot(includeWorkers: false)
                    if !snap.allTasks.isEmpty, currentRoomScopeKey == scopeKey, accounts.contains(where: { $0.id == acc.id }) {
                        var sync = accountSync[acc.id, default: AccountSync()]
                        sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                        sync.lastSync = snap.lastTaskSync ?? sync.lastSync
                        sync.lastAttemptAt = sync.lastSync ?? Date()
                        accountSync[acc.id] = sync
                        if sync.claimableCount == 0 {
                            autoClaimAttentionAccountIDs.remove(acc.id)
                        }
                    }
                    for ev in await watcher.drainEvents() {
                        log(ev.category, ev.message, level: ev.level, accountID: acc.id, accountName: acc.displayName)
                        if ev.notify {
                            notify("[\(acc.displayName)] \(ev.message)", kind: notificationKind(for: ev), level: ev.level)
                        }
                    }
                } catch {
                    recordLoginIssue(error, for: acc.id)
                    log(
                        "领奖",
                        "领奖失败：\(error.localizedDescription)",
                        level: "warning",
                        accountID: acc.id,
                        accountName: acc.displayName
                    )
                }
            }
        }
    }

    func claimAccountNow(_ uid: Int64) {
        guard let acc = accounts.first(where: { $0.id == uid }),
              !accountsBeingRemoved.contains(uid),
              !isAccountClaiming(uid),
              let targetRoomID = activeGuardRoomID ?? roomID else {
            return
        }
        accountsClaimingSingle.insert(uid)
        let scopeKey = currentRoomScopeKey
        let manualIDs = guarding ? activeGuardManualTaskIDs : Bilibili.taskIDs(taskInput)
        let stageLabel = guarding ? activeGuardStageLabel : manualStageLabel
        let customActivityURL = guarding ? activeGuardActivityURL : Bilibili.officialURL(activityInput)
        let claimPolicy = autoClaimPolicy

        Task {
            defer {
                accountsClaimingSingle.remove(uid)
                reconcileAutoStartMonitor()
            }
            if let coordinator = multiWatcher, guarding,
               activeGuardAccountIDs.contains(uid) || guardSnapshotsByID[uid] != nil {
                await coordinator.claimCompletedTasks(accountIDs: [uid])
                log("领奖", "已触发单账号领奖", accountID: acc.id, accountName: acc.displayName)
                return
            }

            do {
                let cookies = try await CredentialStore.shared.load(acc.id)
                guard accounts.contains(where: { $0.id == acc.id }), !accountsBeingRemoved.contains(acc.id) else { return }
                let header = SessionCookie.header(cookies)
                let inspected = BilibiliSigning.inspectCookieHealth(header)
                guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                let watcher = LiveWatcher(options: WatchOptions(
                    accountID: acc.id,
                    accountName: acc.displayName,
                    cookie: header,
                    roomID: targetRoomID,
                    activityURL: customActivityURL,
                    autoClaim: false,
                    manualTaskIDs: manualIDs,
                    watchThreads: 1,
                    manualStageLabel: stageLabel,
                    autoClaimPolicy: claimPolicy
                ))
                await watcher.claimCompletedTasks()
                await watcher.awaitClaimForTest()
                let snap = await watcher.snapshot(includeWorkers: false)
                if !snap.allTasks.isEmpty, currentRoomScopeKey == scopeKey, accounts.contains(where: { $0.id == acc.id }) {
                    var sync = accountSync[acc.id, default: AccountSync()]
                    sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                    sync.lastSync = snap.lastTaskSync ?? sync.lastSync
                    sync.lastAttemptAt = sync.lastSync ?? Date()
                    accountSync[acc.id] = sync
                }
                for ev in await watcher.drainEvents() {
                    log(ev.category, ev.message, level: ev.level, accountID: acc.id, accountName: acc.displayName)
                    if ev.notify {
                        notify("[\(acc.displayName)] \(ev.message)", kind: notificationKind(for: ev), level: ev.level)
                    }
                }
            } catch {
                recordLoginIssue(error, for: acc.id)
                log(
                    "领奖",
                    "领奖失败：\(error.localizedDescription)",
                    level: "warning",
                    accountID: acc.id,
                    accountName: acc.displayName
                )
            }
        }
    }

    func claimSingleReward(_ node: ActivityTaskNode) {
        guard let acc = account, let targetRoomID = roomID, !isSelectedAccountClaiming,
              !accountsBeingRemoved.contains(acc.id), !guarding || multiWatcher != nil else {
            return
        }
        accountsClaimingSingle.insert(acc.id)
        let scopeKey = currentRoomScopeKey
        let manualIDs = Bilibili.taskIDs(taskInput)
        let stageLabel = manualStageLabel
        let customActivityURL = Bilibili.officialURL(activityInput)
        let claimPolicy = autoClaimPolicy

        Task {
            defer {
                accountsClaimingSingle.remove(acc.id)
                reconcileAutoStartMonitor()
            }
            if let coordinator = multiWatcher, guarding {
                let handled = await coordinator.claimSingleTask(
                    accountID: acc.id,
                    taskID: node.id,
                    isActivityTask: node.isActivityTask
                )
                if handled {
                    let snap = await coordinator.snapshot(includeWorkers: false)
                    if currentRoomScopeKey == scopeKey, accounts.contains(where: { $0.id == acc.id }),
                       let accSnap = snap.accounts.first(where: { $0.accountID == acc.id }) {
                        var sync = accountSync[acc.id, default: AccountSync()]
                        sync.applyTasks(accSnap.allTasks, focused: accSnap.focusedGroup, scopeKey: scopeKey)
                        sync.lastSync = accSnap.lastTaskSync ?? sync.lastSync
                        sync.lastAttemptAt = sync.lastSync ?? Date()
                        accountSync[acc.id] = sync
                        if sync.claimableCount == 0 {
                            autoClaimAttentionAccountIDs.remove(acc.id)
                        }
                    }
                    return
                }
            }

            do {
                let cookies = try await CredentialStore.shared.load(acc.id)
                guard accounts.contains(where: { $0.id == acc.id }), !accountsBeingRemoved.contains(acc.id) else { return }
                let header = SessionCookie.header(cookies)
                let inspected = BilibiliSigning.inspectCookieHealth(header)
                guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                let watcher = LiveWatcher(options: WatchOptions(
                    accountID: acc.id,
                    accountName: acc.displayName,
                    cookie: header,
                    roomID: targetRoomID,
                    activityURL: customActivityURL,
                    autoClaim: false,
                    manualTaskIDs: manualIDs,
                    watchThreads: 1,
                    manualStageLabel: stageLabel,
                    autoClaimPolicy: claimPolicy
                ))
                await watcher.claimSingleTask(taskID: node.id, isActivityTask: node.isActivityTask)
                let snap = await watcher.snapshot(includeWorkers: false)
                if !snap.allTasks.isEmpty, currentRoomScopeKey == scopeKey,
                   accounts.contains(where: { $0.id == acc.id }) {
                    var sync = accountSync[acc.id, default: AccountSync()]
                    sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                    sync.lastSync = snap.lastTaskSync ?? Date()
                    sync.lastAttemptAt = sync.lastSync
                    accountSync[acc.id] = sync
                    if sync.claimableCount == 0 {
                        autoClaimAttentionAccountIDs.remove(acc.id)
                    }
                }
                for ev in await watcher.drainEvents() {
                    log(ev.category, ev.message, level: ev.level, accountID: acc.id, accountName: acc.displayName)
                    if ev.notify {
                        notify("[\(acc.displayName)] \(ev.message)", kind: notificationKind(for: ev), level: ev.level)
                    }
                }
            } catch {
                recordLoginIssue(error, for: acc.id)
                log(
                    "领奖",
                    "领取失败：\(node.rewardDisplayTitle)：\(error.localizedDescription)",
                    level: "warning",
                    accountID: acc.id,
                    accountName: acc.displayName
                )
            }
        }
    }

    private var refreshTargetAccounts: [Account] {
        var targets = accounts.filter {
            !accountsBeingRemoved.contains($0.id) && (syncedAccounts.contains($0.id) || $0.id == selectedID)
        }
        if targets.isEmpty, let current = account, !accountsBeingRemoved.contains(current.id) {
            targets = [current]
        }
        return targets
    }

    private func cancelIdleRefreshRetry(resetAttempt: Bool = true) {
        idleRefreshRetryTask?.cancel()
        idleRefreshRetryTask = nil
        if resetAttempt {
            idleRefreshRetryAttempt = 0
        }
    }

    private func scheduleIdleRefreshRetry(expectedScopeKey: String) {
        let retryDelays: [TimeInterval] = [2.0, 5.0, 12.0]
        guard idleRefreshRetryAttempt < retryDelays.count,
              !guarding,
              !isNetworkOffline,
              roomID != nil,
              currentRoomScopeKey == expectedScopeKey else {
            return
        }
        let delay = retryDelays[idleRefreshRetryAttempt]
        idleRefreshRetryAttempt += 1
        idleRefreshRetryTask?.cancel()
        idleRefreshRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.guarding,
                  !self.isNetworkOffline,
                  self.currentRoomScopeKey == expectedScopeKey else {
                return
            }
            self.idleRefreshRetryTask = nil
            if !self.cookieHealthTransientFailedIDs.isEmpty {
                self.refreshAllCookieHealth(only: self.cookieHealthTransientFailedIDs)
            }
            if !self.refreshing {
                self.performRefresh(isAutomaticRetry: true)
            }
        }
    }

    private func cancelIdleRefresh() {
        cancelIdleRefreshRetry()
        refreshToken &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        pendingRefreshAfterCurrent = false
        inFlightRefreshAccountIDs.removeAll()
        inFlightRefreshScopeKey = ""
        refreshing = false
        for uid in accountSync.keys {
            if accountSync[uid]?.syncing == true {
                accountSync[uid]?.syncing = false
            }
        }
    }

    func refreshIdleProgressIfStale() {
        guard !guarding, roomID != nil else { return }
        if !cookieHealthTransientFailedIDs.isEmpty && !isNetworkOffline {
            refreshAllCookieHealth(only: cookieHealthTransientFailedIDs)
        }
        let targets = refreshTargetAccounts
        guard !targets.isEmpty else { return }
        let scope = currentRoomScopeKey
        let now = Date()
        var states: [Int64: IdleSyncAccountState] = [:]
        states.reserveCapacity(targets.count)
        for acc in targets {
            let needsLogin = accountsNeedingLogin.contains(acc.id)
            if let sync = accountSync[acc.id], sync.roomScopeKey == scope {
                let syncedInScope = sync.lastSync != nil
                let fresh = syncedInScope ? isSyncFreshForCurrentDay(sync, now: now) : false
                states[acc.id] = IdleSyncAccountState(
                    syncedInCurrentScope: syncedInScope,
                    isFreshForCurrentDay: fresh,
                    lastSync: sync.lastSync,
                    lastAttemptAt: sync.lastAttemptAt ?? sync.lastSync,
                    hasIssue: sync.issue?.isEmpty == false,
                    needsLogin: needsLogin
                )
            } else if needsLogin {
                states[acc.id] = IdleSyncAccountState(
                    syncedInCurrentScope: false,
                    isFreshForCurrentDay: false,
                    lastSync: nil,
                    lastAttemptAt: nil,
                    hasIssue: true,
                    needsLogin: true
                )
            }
        }

        switch IdleRefreshPlanner.decide(
            targetAccountIDs: targets.map(\.id),
            states: states,
            now: now,
            staleInterval: Double(defaultPollSeconds),
            refreshing: refreshing,
            inFlightAccountIDs: inFlightRefreshAccountIDs,
            inFlightScopeMatches: inFlightRefreshScopeKey == scope,
            roomInfoAvailable: roomInfo != nil
        ) {
        case .none:
            return
        case .startNow:
            refresh()
        case .queueFollowUp:
            pendingRefreshAfterCurrent = true
        }
    }

    func refreshAtBilibiliDayBoundary() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ActivityParser.bilibiliTimeZone
        while !Task.isCancelled {
            let now = Date()
            guard let nextDay = calendar.dateInterval(of: .day, for: now)?.end else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, nextDay.timeIntervalSince(now))))
            } catch {
                return
            }
            if !guarding, account != nil { refresh() }
        }
    }

    func refresh() {
        performRefresh(isAutomaticRetry: false)
    }

    private func performRefresh(isAutomaticRetry: Bool) {
        if let coordinator = multiWatcher, guarding {
            Task { await coordinator.refreshProgressOnce() }
            return
        }
        guard let id = roomID else { return }
        if refreshing {
            pendingRefreshAfterCurrent = true
            return
        }
        cancelIdleRefreshRetry(resetAttempt: !isAutomaticRetry)
        refreshToken &+= 1
        let token = refreshToken
        refreshing = true
        pendingRefreshAfterCurrent = false
        actionMessage = nil
        let typed = Bilibili.taskIDs(taskInput)
        let discoveryURL = activityURL ?? Bilibili.roomURL(id)
        let scopeKey = currentRoomScopeKey
        if refreshedRoomID != id || refreshedActivityURL != discoveryURL || refreshedTaskIDs != typed {
            if refreshedRoomID != id { roomInfo = nil }
            refreshedRoomID = id
            refreshedActivityURL = discoveryURL
            refreshedTaskIDs = typed
            accountSync.removeAll()
        }

        let uids = refreshTargetAccounts.map(\.id)
        inFlightRefreshAccountIDs = Set(uids)
        inFlightRefreshScopeKey = scopeKey

        refreshTask = Task {
            var hadTransientError = false
            defer {
                if self.refreshToken == token {
                    for uid in uids { accountSync[uid]?.syncing = false }
                    refreshing = false
                    inFlightRefreshAccountIDs.removeAll()
                    inFlightRefreshScopeKey = ""
                    let shouldFollowUp = pendingRefreshAfterCurrent && !Task.isCancelled && !guarding && roomID != nil
                    pendingRefreshAfterCurrent = false
                    if shouldFollowUp {
                        performRefresh(isAutomaticRetry: false)
                    } else if !Task.isCancelled {
                        reconcileAutoStartMonitor()
                        if hadTransientError {
                            scheduleIdleRefreshRetry(expectedScopeKey: scopeKey)
                        } else {
                            cancelIdleRefreshRetry(resetAttempt: true)
                        }
                    }
                }
            }

            let anonClient = LiveBilibiliClient(cookieHeader: "")
            defer { Task { await anonClient.close() } }

            do {
                let info = try await anonClient.getRoomInfo(roomID: id)
                guard self.refreshToken == token && !Task.isCancelled else { return }
                if info.roomID > 0 {
                    self.roomInfo = info
                    self.recordRecentRoom(info)
                }
            } catch {
                if BilibiliNetworkRetry.isTransientTransportError(error) {
                    hadTransientError = true
                }
            }
            guard self.refreshToken == token && !Task.isCancelled, !uids.isEmpty else { return }

            let discovery: ActivityDiscoveryResult?
            let taskIDs: [String]
            if !typed.isEmpty {
                discovery = cachedDiscovery
                taskIDs = typed
            } else {
                let fresh = discoveredAt.map { Date().timeIntervalSince($0) < 300 } == true
                if discoveredAtURL == discoveryURL, fresh, let cached = cachedDiscovery, !cached.trackingTaskIDs.isEmpty {
                    discovery = cached
                    taskIDs = cached.trackingTaskIDs
                } else {
                    do {
                        let fetched = try await anonClient.discoverLiveActivityTasks(roomID: id, activityURL: Bilibili.officialURL(activityInput))
                        guard self.refreshToken == token && !Task.isCancelled else { return }
                        cachedDiscovery = fetched
                        discoveredAt = Date()
                        discoveredAtURL = discoveryURL
                        detectedIDs = fetched.trackingTaskIDs
                        discovery = fetched
                        taskIDs = fetched.trackingTaskIDs
                    } catch {
                        guard self.refreshToken == token && !Task.isCancelled else { return }
                        if BilibiliNetworkRetry.isTransientTransportError(error) {
                            hadTransientError = true
                        }
                        let issue = (error as? LocalizedError)?.errorDescription ?? "暂时未读取到活动信息，稍后重试"
                        let attemptAt = Date()
                        if uids.contains(where: { accountSync[$0]?.issue != issue }) {
                            log("奖励", issue)
                        }
                        for uid in uids {
                            var sync = accountSync[uid, default: AccountSync()]
                            sync.roomScopeKey = scopeKey
                            sync.lastAttemptAt = attemptAt
                            sync.issue = issue
                            accountSync[uid] = sync
                        }
                        return
                    }
                }
            }

            guard self.refreshToken == token && !Task.isCancelled else { return }

            var metaByID: [String: ActivityTaskNode] = [:]
            if let discovery {
                for node in discovery.tasks {
                    metaByID[node.id] = node
                    if let p = node.parentTaskID, metaByID[p] == nil { metaByID[p] = node }
                }
            }

            for uid in uids {
                accountSync[uid, default: AccountSync()].syncing = true
            }

            await AccountPolling.run(accounts: uids, fetch: { uid -> Result<(nodes: [ActivityTaskNode], serverTime: TimeInterval?), Error> in
                do {
                    let cookies = try await CredentialStore.shared.load(uid)
                    let header = SessionCookie.header(cookies)
                    let inspected = BilibiliSigning.inspectCookieHealth(header)
                    guard !header.isEmpty, inspected.hasSessdata else { throw BiliError.signedOut }
                    let client = LiveBilibiliClient(cookieHeader: header)
                    defer { Task { await client.close() } }
                    let result = try await client.getActivityTaskProgress(taskIDs: taskIDs)
                    return .success((result.nodes, result.serverTime))
                } catch {
                    return .failure(error)
                }
            }, receive: { [weak self] uid, result in
                guard let self,
                      self.refreshToken == token,
                      !Task.isCancelled,
                      !self.guarding,
                      scopeKey == currentRoomScopeKey,
                      self.accounts.contains(where: { $0.id == uid }),
                      !self.accountsBeingRemoved.contains(uid) else { return }
                var sync = accountSync[uid, default: AccountSync()]
                sync.syncing = false
                let attemptAt = Date()
                sync.lastAttemptAt = attemptAt
                let name = accounts.first { $0.id == uid }?.displayName ?? String(uid)
                switch result {
                case .success(let payload):
                    let enriched = ActivityParser.activityProgressNodes(payload.nodes, metadataByID: metaByID)
                    let nowTs = payload.serverTime ?? Date().timeIntervalSince1970
                    let focused = ActivityParser.focusTaskNodes(enriched, nowTimestamp: nowTs, manualStageLabel: manualStageLabel)
                    if focused.hasReportedProgress {
                        if statusByID[uid] != "账号不匹配" {
                            accountsNeedingLogin.remove(uid)
                        }
                        sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                        sync.lastSync = attemptAt
                        sync.issue = nil
                        log("奖励", "已更新 \(focused.nodes.count) 项奖励进度", accountID: uid, accountName: name)
                    } else {
                        let today = ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: nowTs))
                        let previousDay = sync.lastSync.map(ActivityParser.bilibiliDay(containing:))
                        let keepConfirmed = sync.roomScopeKey == scopeKey && previousDay == today
                            && (focused.nodes.isEmpty || sync.focusedGroup?.groupLabel == focused.groupLabel)
                        if !keepConfirmed {
                            sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                            sync.roomScopeKey = scopeKey
                            sync.lastSync = nil
                        }
                        let issue = "B 站暂未返回当前场次进度"
                        if sync.issue != issue {
                            log("奖励", issue, accountID: uid, accountName: name)
                        }
                        sync.issue = issue
                    }
                case .failure(let error):
                    if BilibiliNetworkRetry.isTransientTransportError(error) {
                        hadTransientError = true
                    }
                    let issue = (error as? LocalizedError)?.errorDescription ?? "同步失败，请稍后重试"
                    let knownTasks = sync.roomScopeKey == scopeKey ? sync.allTasks : []
                    let enriched = ActivityParser.activityProgressNodes(knownTasks, metadataByID: metaByID)
                    if !enriched.isEmpty {
                        let focused = ActivityParser.focusTaskNodes(enriched, manualStageLabel: manualStageLabel)
                        sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                    }
                    sync.roomScopeKey = scopeKey
                    if sync.issue != issue {
                        log("奖励", issue, level: "warning", accountID: uid, accountName: name)
                    }
                    sync.issue = issue
                    recordLoginIssue(error, for: uid)
                }
                accountSync[uid] = sync
                if sync.claimableCount == 0 {
                    autoClaimAttentionAccountIDs.remove(uid)
                }
            })
        }
    }

    func rediscover() {
        selectedRewardStage = nil
        if let coordinator = multiWatcher, guarding {
            Task { await coordinator.rediscoverTasksOnce() }
            return
        }
        discoveredAt = nil
        cachedDiscovery = nil
        detectedIDs = []
        cancelIdleRefresh()
        refresh()
    }

    func saveActivityConfiguration(activity: String, tasks: String) -> Bool {
        guard !guarding else {
            message = "停止挂宝后即可修改活动或任务 ID"
            return false
        }
        let url = activity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.isEmpty || Bilibili.officialURL(url) != nil else { return false }
        activityInput = url
        taskInput = tasks.trimmingCharacters(in: .whitespacesAndNewlines)
        saveCurrentRoomProfile()
        manuallyPausedAutoStartKey = nil
        autoClaimAttentionAccountIDs.removeAll()
        cancelAutoStartMonitor()
        if roomID != nil { rediscover() }
        return true
    }

    // MARK: - Optional Player & Activity Sheet

    func openPlayerSheet() {
        guard let account, let id = roomID else { return }
        let site = SiteView(allowsAutoplay: true)
        playback = site
        playbackRoomID = id
        playerSheetPresented = true
        loadTask = Task {
            do {
                let cookies = try await CredentialStore.shared.load(account.id)
                guard !Task.isCancelled, playback === site else { return }
                await site.load(Bilibili.roomURL(id), cookies: cookies)
            } catch {
                guard !Task.isCancelled, playback === site else { return }
                stopPlayback()
                message = error.localizedDescription
                recordLoginIssue(error, for: account.id)
            }
        }
        mediaMonitor = Task { [weak self, weak site] in
            let start = ContinuousClock.now
            var playerRevealed = false
            while !Task.isCancelled {
                guard let site else { break }
                if !site.didFinish && !site.loadFailed {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                if !playerRevealed, ContinuousClock.now - start < .seconds(20) {
                    playerRevealed = await site.revealPlayer(roomID: id)
                }
                let state = site.loadFailed ? .none : await site.view.requestMediaPlaybackState()
                guard !Task.isCancelled, self?.playback === site else { break }
                self?.mediaState = state
                self?.mediaWaited = state == .none && ContinuousClock.now - start >= .seconds(20)
                if state == .none || state == .paused {
                    let readiness = await site.videoReadiness()
                    guard !Task.isCancelled, self?.playback === site else { break }
                    self?.videoReadiness = readiness
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        log("挂宝", "已打开内置播放器（房间 \(id)）")
    }

    func stopPlayback() {
        loadTask?.cancel()
        loadTask = nil
        mediaMonitor?.cancel()
        mediaMonitor = nil
        mediaState = .none
        mediaWaited = false
        videoReadiness = nil
        if let playback {
            playback.view.stopLoading()
            playback.view.loadHTMLString("", baseURL: nil)
        }
        playback = nil
        playbackRoomID = nil
        playerSheetPresented = false
    }

    func openActivity() {
        guard let url = activityURL else { return }
        let site = SiteView()
        activity = site
        let uid = selectedID
        Task {
            do {
                let cookies = if let uid { try await CredentialStore.shared.load(uid) } else { [SessionCookie]() }
                guard activity === site else { return }
                await site.load(url, cookies: cookies)
            } catch {
                guard activity === site else { return }
                activity = nil
                message = error.localizedDescription
            }
        }
    }

    // MARK: - Logging & Notifications

    private func recordLoginIssue(_ error: Error, for uid: Int64) {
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

    private func notificationKind(for event: WatchLogEvent) -> NotificationKind {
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

    private func handleDrainedEvents(_ events: [AccountLogEvent], multiAccount: Bool) {
        for item in events {
            let isAccountEvent = item.accountID > 0
            if isAccountEvent && item.event.category == "领奖" {
                let msg = item.event.message
                if item.event.level == "warning"
                    || item.event.level == "error"
                    || msg.contains("领取失败")
                    || msg.contains("暂不可用")
                    || msg.contains("缺少主播") {
                    autoClaimAttentionAccountIDs.insert(item.accountID)
                } else if msg.contains("批量领取完成：") && msg.contains("失败 0 个") {
                    autoClaimAttentionAccountIDs.remove(item.accountID)
                }
            }
            log(
                item.event.category,
                item.event.message,
                level: item.event.level,
                accountID: isAccountEvent ? item.accountID : nil,
                accountName: isAccountEvent ? item.accountName : nil
            )
            if item.event.notify {
                let prefix = (multiAccount && isAccountEvent) ? "[\(item.accountName)] " : ""
                notify(
                    prefix + item.event.message,
                    kind: notificationKind(for: item.event),
                    level: item.event.level
                )
            }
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

    private func requestNotificationAuthorization() {
        Task {
            let granted = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            if granted != true {
                notificationPrefs.enabled = false
                log("通知", "系统未授予通知权限，请在系统设置中允许通知", level: "warning")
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
    var errorDescription: String? { "扫码账号与要更新的账号不同，请重新扫码" }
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

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

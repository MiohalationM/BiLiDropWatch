import AppKit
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

struct LogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let category: String
    let message: String
}

/// High-frequency watch-session telemetry isolated in its own `@Observable` so 1s heartbeats never re-render the rewards grid.
@MainActor @Observable
final class GuardTelemetryModel {
    var totalAccepted: Int = 0
    var totalConfiguredRoutes: Int = 0
    var networkBadgeText: String = "准备中"
    var summaryText: String = ""
    var maxLocalElapsedMinutes: Double = 0
    var anyTaskMonitorDegraded: Bool = false
    var hasWorkers: Bool = false
    var accountSummaries: [Int64: String] = [:]

    func apply(_ snap: MultiAccountWatchSnapshot) {
        if totalAccepted != snap.totalAccepted { totalAccepted = snap.totalAccepted }
        if totalConfiguredRoutes != snap.totalConfiguredRoutes { totalConfiguredRoutes = snap.totalConfiguredRoutes }
        if networkBadgeText != snap.networkBadgeText { networkBadgeText = snap.networkBadgeText }
        if summaryText != snap.summaryText { summaryText = snap.summaryText }
        let roundedElapsed = (snap.maxLocalElapsedMinutes * 10).rounded() / 10
        if maxLocalElapsedMinutes != roundedElapsed { maxLocalElapsedMinutes = roundedElapsed }
        if anyTaskMonitorDegraded != snap.anyTaskMonitorDegraded { anyTaskMonitorDegraded = snap.anyTaskMonitorDegraded }
        let workersPresent = snap.totalConfiguredRoutes > 0 || !snap.accounts.isEmpty
        if hasWorkers != workersPresent { hasWorkers = workersPresent }

        var nextSummaries: [Int64: String] = [:]
        nextSummaries.reserveCapacity(snap.accounts.count)
        for acc in snap.accounts {
            let ready = acc.allTasks.filter { !$0.isUtilityTimer && $0.isClaimable }.count
            if ready > 0 {
                nextSummaries[acc.accountID] = "挂宝中 · \(ready) 项可领"
            } else if let rate = acc.serverCreditRate, rate > 0 {
                nextSummaries[acc.accountID] = String(format: "在线 %d/%d · %.1fx", acc.acceptedCount, acc.configuredThreads, rate)
            } else {
                nextSummaries[acc.accountID] = "在线 \(acc.acceptedCount)/\(acc.configuredThreads)"
            }
        }
        if accountSummaries != nextSummaries { accountSummaries = nextSummaries }
    }

    func reset() {
        if totalAccepted != 0 { totalAccepted = 0 }
        if totalConfiguredRoutes != 0 { totalConfiguredRoutes = 0 }
        if networkBadgeText != "准备中" { networkBadgeText = "准备中" }
        if !summaryText.isEmpty { summaryText = "" }
        if maxLocalElapsedMinutes != 0 { maxLocalElapsedMinutes = 0 }
        if anyTaskMonitorDegraded { anyTaskMonitorDegraded = false }
        if hasWorkers { hasWorkers = false }
        if !accountSummaries.isEmpty { accountSummaries = [:] }
    }
}

struct AccountSync: Equatable {
    var allTasks: [ActivityTaskNode] = []
    var focusedGroup: FocusedTaskGroup?
    var roomScopeKey: String = ""
    var lastSync: Date?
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
    var page: SectionPage? = .activity
    var accounts: [Account] = []
    var selectedID: Int64? { didSet { if selectedID != oldValue { switchAccount() } } }
    var roomInput = Bilibili.defaultRoom { didSet { prefs.set(roomInput, forKey: "room") } }
    private(set) var taskInput = "" { didSet { prefs.set(taskInput, forKey: "taskIDs") } }
    private(set) var activityInput = "" { didSet { prefs.set(activityInput, forKey: "activityURL") } }
    private let defaultPollSeconds = 10
    var watchThreads = 1 { didSet { prefs.set(watchThreads, forKey: "watchThreads") } }
    var autoClaim = true {
        didSet {
            prefs.set(autoClaim, forKey: "autoClaim")
            if let watcher = multiWatcher {
                let enabled = autoClaim
                Task { await watcher.setAutoClaim(enabled) }
            }
        }
    }
    var localNotifications = false { didSet { prefs.set(localNotifications, forKey: "localNotifications") } }
    var autoStopWhenCompleted = true { didSet { prefs.set(autoStopWhenCompleted, forKey: "autoStopWhenCompleted") } }

    var roomInfo: RoomInfo?
    var recentRooms: [RecentRoom] = []
    var syncedAccounts: Set<Int64> = []
    var accountSync: [Int64: AccountSync] = [:]
    var cookieHealthByID: [Int64: CookieHealth] = [:]
    var guarding = false
    let telemetry = GuardTelemetryModel()
    var selectedRewardStage: String? = nil
    private var manualStageSelection: (scope: String, label: String)?
    var oneShotClaiming = false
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
    private var multiWatcher: MultiAccountWatcher?
    private var activeGuardAccountIDs: Set<Int64> = []
    private var guardSessionToken: UInt64 = 0
    private var startGuardTask: Task<Void, Never>?
    private var sleepActivity: NSObjectProtocol?
    private var consecutiveAllClaimedPolls = 0
    private var sessionSuppressAutoStop = false
    private var snapshotPollTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var mediaMonitor: Task<Void, Never>?
    private var discoveredAt: Date?
    private var discoveredAtURL: URL?
    private var cachedDiscovery: ActivityDiscoveryResult?
    private var refreshedRoomID: String?
    private var refreshedActivityURL: URL?
    private var refreshedTaskIDs: [String] = []

    init() {
        if let data = prefs.data(forKey: "accounts"),
           let value = try? JSONDecoder().decode([Account].self, from: data) { accounts = value }
        roomInput = prefs.string(forKey: "room") ?? Bilibili.defaultRoom
        taskInput = prefs.string(forKey: "taskIDs") ?? ""
        activityInput = prefs.string(forKey: "activityURL") ?? ""
        watchThreads = (prefs.object(forKey: "watchThreads") as? Int ?? 1).clamped(to: 1...WatchOptions.maxWatchThreads)
        if prefs.object(forKey: "autoClaim") != nil {
            autoClaim = prefs.bool(forKey: "autoClaim")
        } else {
            autoClaim = true
        }
        if prefs.object(forKey: "autoStopWhenCompleted") != nil {
            autoStopWhenCompleted = prefs.bool(forKey: "autoStopWhenCompleted")
        } else {
            autoStopWhenCompleted = true
        }
        if let data = prefs.data(forKey: "recentRooms"),
           let rooms = try? JSONDecoder().decode([RecentRoom].self, from: data) {
            recentRooms = rooms
        }
        localNotifications = prefs.bool(forKey: "localNotifications")
        selectedID = accounts.first { $0.id == (prefs.object(forKey: "selected") as? NSNumber)?.int64Value }?.id
            ?? accounts.first?.id
        if let saved = prefs.stringArray(forKey: "syncedAccounts") {
            syncedAccounts = Set(saved.compactMap(Int64.init)).intersection(accounts.map(\.id))
        } else if let selectedID {
            syncedAccounts = [selectedID]
        }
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

    var heroActionState: GuardActionPresentation {
        let participating = participatingAccounts
        let scope = currentRoomScopeKey
        let selectedNeedsLogin = selectedID.map { accountsNeedingLogin.contains($0) } ?? false
        let selectedAllClaimed = selectedAccountSync?.overallProgress.allClaimed == true
            && (selectedAccountSync?.claimableCount ?? 0) == 0

        var allClaimed = !participating.isEmpty
        var allWatchDone = !participating.isEmpty
        var unfinishedCount = 0

        for acc in participating {
            guard let sync = accountSync[acc.id],
                  sync.lastSync != nil,
                  sync.roomScopeKey == scope else {
                allClaimed = false
                allWatchDone = false
                unfinishedCount += 1
                continue
            }
            let accClaimed = sync.overallProgress.allClaimed && sync.claimableCount == 0 && !sync.claiming
            let accWatchDone = sync.overallProgress.allCompleted || sync.overallProgress.allClaimed
            if !accClaimed {
                allClaimed = false
                unfinishedCount += 1
            }
            if !accWatchDone {
                allWatchDone = false
            }
        }

        return GuardActionResolver.resolve(GuardActionInput(
            accountCount: accounts.count,
            guarding: guarding,
            selectedAccountNeedsLogin: selectedNeedsLogin,
            selectedAccountAllClaimed: selectedAllClaimed,
            allParticipatingClaimed: allClaimed,
            allParticipatingWatchCompleted: allWatchDone,
            unfinishedParticipatingCount: unfinishedCount,
            claimableCount: claimableCount,
            isClaiming: isClaiming,
            autoStopWhenCompleted: autoStopWhenCompleted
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

    var menuBarStatusText: String? {
        guard guarding else { return nil }
        if claimableCount > 0 { return "可领 \(claimableCount)" }
        let stats = overallWatchProgress
        if stats.target > 0 && stats.hasConfirmedProgress {
            return "\(ActivityParser.formatMinutes(stats.current))/\(ActivityParser.formatMinutes(stats.target))m"
        }
        return "挂宝中"
    }

    func accountQuickSummary(for uid: Int64) -> String {
        if guarding, let activeSummary = telemetry.accountSummaries[uid] {
            return activeSummary
        }
        if let sync = accountSync[uid], let date = sync.lastSync {
            let ready = sync.claimableCount
            if ready > 0 { return "\(ready) 项可领" }
            return "\(date.formatted(date: .omitted, time: .shortened)) 已同步"
        }
        if let health = cookieHealthByID[uid], !health.isComplete {
            return health.missingSummary ?? "凭据不完整"
        }
        return syncedAccounts.contains(uid) ? "已加入挂宝" : "未加入"
    }

    var participatingAccountsSummary: String {
        var participating = accounts.filter { syncedAccounts.contains($0.id) }
        if participating.isEmpty, let current = account { participating = [current] }
        guard !participating.isEmpty else { return "暂无可用账号" }
        if participating.count == 1 {
            return "1 个账号 · \(participating[0].displayName)"
        }
        return "\(participating.count) 个账号并行"
    }

    var overallWatchProgress: OverallWatchProgress {
        selectedAccountSync?.overallProgress ?? .empty
    }

    // MARK: - Auth & Account Management

    func beginLogin(replacing: Int64? = nil) {
        let flow = LoginFlow()
        flow.onSuccess = { [weak self, weak flow] account, cookies in
            guard let self, login === flow else { return }
            if let replacing, account.id != replacing { throw LoginError.differentAccount }
            try await CredentialStore.shared.save(cookies, for: account.id)
            guard login === flow else { return }
            upsertAccount(account)
            cookieHealthByID[account.id] = BilibiliSigning.inspectCookieHealth(SessionCookie.header(cookies))
            statusByID[account.id] = "已验证"
            accountsNeedingLogin.remove(account.id)
            log("账号", "已登录 \(account.displayName)")
            notify("账号登录成功：\(account.displayName)")
            login = nil
            refresh()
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
        log("账号", "已手动导入账号 \(account.displayName)")
        notify("账号导入成功：\(account.displayName)")
        refresh()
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

    func refreshAllCookieHealth() {
        let currentAccounts = accounts
        Task {
            for acc in currentAccounts {
                if let cookies = try? await CredentialStore.shared.load(acc.id) {
                    let health = BilibiliSigning.inspectCookieHealth(SessionCookie.header(cookies))
                    cookieHealthByID[acc.id] = health
                    if !health.hasSessdata {
                        accountsNeedingLogin.insert(acc.id)
                    }
                }
            }
        }
    }

    func selectRoom(_ id: String) {
        guard !guarding else { return }
        selectedRewardStage = nil
        roomInput = id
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
        if list.count > 8 { list = Array(list.prefix(8)) }
        recentRooms = list
        if let data = try? JSONEncoder().encode(list) {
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
                cookieHealthByID[account.id] = BilibiliSigning.inspectCookieHealth(header)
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
        Task {
            defer { accountsBeingRemoved.remove(uid) }
            if let coordinator = multiWatcher, guarding {
                let remainingActive = await coordinator.stopAccount(uid)
                let residualEvents = await coordinator.drainEvents()
                for item in residualEvents {
                    log(item.event.category, "[\(item.accountName)] \(item.event.message)")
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
            accountSync[uid] = nil
            setSync(false, for: uid)
            if selectedID == uid { selectedID = accounts.first?.id }
            saveAccounts()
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
        if !guarding { refresh() }
    }

    func setSync(_ enabled: Bool, for uid: Int64) {
        if enabled { syncedAccounts.insert(uid) } else { syncedAccounts.remove(uid) }
        prefs.set(syncedAccounts.sorted().map(String.init), forKey: "syncedAccounts")
    }

    // MARK: - Multi-Threaded Headless Guarding

    func toggleGuard() {
        if guarding {
            stopGuard()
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
        consecutiveAllClaimedPolls = 0
        sessionSuppressAutoStop = ignoreAutoStopForSession
        activeGuardAccountIDs.removeAll()
        guarding = true
        beginPreventSleep()
        telemetry.reset()

        let threads = watchThreads.clamped(to: 1...WatchOptions.maxWatchThreads)
        let interval = defaultPollSeconds
        let autoClaimEnabled = autoClaim
        let manualIDs = Bilibili.taskIDs(taskInput)
        let stageLabel = manualStageLabel
        let customActivityURL = Bilibili.officialURL(activityInput)

        startGuardTask = Task { [weak self] in
            var optionsList: [WatchOptions] = []
            for acc in participating {
                guard !Task.isCancelled else { return }
                do {
                    let cookies = try await CredentialStore.shared.load(acc.id)
                    let header = SessionCookie.header(cookies)
                    guard !header.isEmpty else { throw BiliError.signedOut }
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
                        manualStageLabel: stageLabel
                    ))
                } catch {
                    guard let self, self.guardSessionToken == sessionToken else { return }
                    self.recordLoginIssue(error, for: acc.id)
                    self.log("账号", "\(acc.displayName)：\(error.localizedDescription)")
                }
            }

            guard let self, !Task.isCancelled, self.guardSessionToken == sessionToken, self.guarding else {
                return
            }

            optionsList.removeAll { opt in
                self.accountsBeingRemoved.contains(opt.accountID) || !self.accounts.contains { $0.id == opt.accountID }
            }
            guard !optionsList.isEmpty else {
                self.guardSessionToken &+= 1
                self.guarding = false
                self.startGuardTask = nil
                self.endPreventSleep()
                self.message = "所选账号的登录凭据不可用，请重新登录"
                return
            }

            let coordinator = MultiAccountWatcher(optionsList: optionsList)
            self.multiWatcher = coordinator
            self.activeGuardAccountIDs = Set(optionsList.map(\.accountID))
            await coordinator.start()

            guard !Task.isCancelled, self.guardSessionToken == sessionToken, self.guarding else {
                if self.multiWatcher === coordinator { self.multiWatcher = nil }
                _ = await coordinator.stop()
                return
            }

            self.startGuardTask = nil
            self.log("挂宝", "开始挂宝：房间 \(targetRoomID)，\(optionsList.count) 个账号，每账号 \(threads) 路并发")
            self.notify("开始挂宝：房间 \(targetRoomID)（\(threads) 路并发）")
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

                self.telemetry.apply(snap)
                let activeIDs = Set(snap.accounts.filter { !$0.loginExpired }.map(\.accountID))
                if self.activeGuardAccountIDs != activeIDs { self.activeGuardAccountIDs = activeIDs }

                if let firstRoom = snap.accounts.compactMap(\.room).first(where: { $0.roomID > 0 }) {
                    if self.roomInfo != firstRoom {
                        self.roomInfo = firstRoom
                        self.recordRecentRoom(firstRoom)
                    }
                }
                for accSnap in snap.accounts {
                    let existing = self.accountSync[accSnap.accountID, default: AccountSync()]
                    var updated = existing
                    if !accSnap.allTasks.isEmpty || accSnap.lastTaskSync != nil {
                        updated.applyTasks(accSnap.allTasks, focused: accSnap.focusedGroup, scopeKey: scopeKey)
                        updated.lastSync = accSnap.lastTaskSync
                    }
                    updated.issue = accSnap.issue
                    updated.claiming = accSnap.claiming
                    updated.taskMonitorDegraded = accSnap.taskMonitorDegraded
                    updated.syncing = false
                    if updated != existing {
                        self.accountSync[accSnap.accountID] = updated
                    }
                    if accSnap.loginExpired {
                        self.accountsNeedingLogin.insert(accSnap.accountID)
                        self.statusByID[accSnap.accountID] = "登录已过期"
                    }
                }
                for item in events {
                    let prefix = snap.accounts.count > 1 ? "[\(item.accountName)] " : ""
                    self.log(item.event.category, prefix + item.event.message)
                    if item.event.notify {
                        self.notify(prefix + item.event.message, level: item.event.level)
                    }
                }
                if !snap.running {
                    if snap.accounts.allSatisfy(\.loginExpired) {
                        self.log("挂宝", "所有参与账号登录已过期，挂宝已自动停止")
                        self.notify("所有参与账号登录已过期，挂宝已自动停止", level: "warning")
                    }
                    self.guardSessionToken &+= 1
                    self.guarding = false
                    self.sessionSuppressAutoStop = false
                    self.multiWatcher = nil
                    self.snapshotPollTask = nil
                    self.telemetry.reset()
                    self.endPreventSleep()
                    break
                }
                if self.autoStopWhenCompleted && !self.sessionSuppressAutoStop && self.guarding && !snap.accounts.isEmpty {
                    let allClaimed = snap.accounts.allSatisfy { acc in
                        guard let focused = acc.focusedGroup, !focused.nodes.isEmpty,
                              acc.lastTaskSync != nil, !acc.taskMonitorDegraded else { return false }
                        return focused.allReceived && !acc.claiming && !acc.allTasks.contains(where: \.isClaimable)
                    }
                    if allClaimed {
                        self.consecutiveAllClaimedPolls += 1
                        if self.consecutiveAllClaimedPolls >= 2 {
                            self.log("挂宝", "今日奖励已全部领完，已自动停止挂宝")
                            self.notify("今日奖励已全部领完，已自动停止挂宝")
                            self.stopGuard()
                            break
                        }
                    } else {
                        self.consecutiveAllClaimedPolls = 0
                    }
                } else {
                    self.consecutiveAllClaimedPolls = 0
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopGuard() {
        guardSessionToken &+= 1
        startGuardTask?.cancel()
        startGuardTask = nil
        snapshotPollTask?.cancel()
        snapshotPollTask = nil
        consecutiveAllClaimedPolls = 0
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
                    log(item.event.category, item.event.message)
                }
                log("挂宝", "挂宝已停止")
            }
        }
    }

    func fetchWorkerStatuses() async -> [WatchWorkerStatus] {
        guard let coordinator = multiWatcher, guarding else { return [] }
        return await coordinator.fetchAllWorkers()
    }

    func stop() {
        stopGuard()
        endPreventSleep()
        stopPlayback()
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
        if guarding {
            let targetIDs = Set(batchClaimAccounts.map(\.id))
            guard !targetIDs.isEmpty, let coordinator = multiWatcher else { return }
            Task {
                await coordinator.claimCompletedTasks(accountIDs: targetIDs)
                log("领奖", "已触发批量领奖")
            }
            return
        }

        guard !oneShotClaiming, accountsClaimingSingle.isEmpty else { return }
        guard let targetRoomID = roomID else { return }
        let targets = batchClaimAccounts
        guard !targets.isEmpty else {
            message = "请先登录 B 站账号"
            return
        }

        oneShotClaiming = true
        let scopeKey = currentRoomScopeKey
        let manualIDs = Bilibili.taskIDs(taskInput)
        let customActivityURL = Bilibili.officialURL(activityInput)

        Task {
            defer { oneShotClaiming = false }
            for acc in targets {
                do {
                    let cookies = try await CredentialStore.shared.load(acc.id)
                    guard accounts.contains(where: { $0.id == acc.id }), !accountsBeingRemoved.contains(acc.id) else { continue }
                    let header = SessionCookie.header(cookies)
                    guard !header.isEmpty else { throw BiliError.signedOut }
                    let watcher = LiveWatcher(options: WatchOptions(
                        accountID: acc.id,
                        accountName: acc.displayName,
                        cookie: header,
                        roomID: targetRoomID,
                        activityURL: customActivityURL,
                        autoClaim: false,
                        manualTaskIDs: manualIDs,
                        watchThreads: 1
                    ))
                    await watcher.claimCompletedTasks()
                    await watcher.awaitClaimForTest()
                    let snap = await watcher.snapshot(includeWorkers: false)
                    if !snap.allTasks.isEmpty, currentRoomScopeKey == scopeKey, accounts.contains(where: { $0.id == acc.id }) {
                        var sync = accountSync[acc.id, default: AccountSync()]
                        sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                        sync.lastSync = snap.lastTaskSync ?? sync.lastSync
                        accountSync[acc.id] = sync
                    }
                    for ev in await watcher.drainEvents() {
                        log(ev.category, "[\(acc.displayName)] \(ev.message)")
                        if ev.notify { notify("[\(acc.displayName)] \(ev.message)", level: ev.level) }
                    }
                } catch {
                    recordLoginIssue(error, for: acc.id)
                    log("领奖", "[\(acc.displayName)] 领奖失败：\(error.localizedDescription)")
                }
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
        let customActivityURL = Bilibili.officialURL(activityInput)

        Task {
            defer { accountsClaimingSingle.remove(acc.id) }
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
                        accountSync[acc.id] = sync
                    }
                    return
                }
            }

            do {
                let cookies = try await CredentialStore.shared.load(acc.id)
                guard accounts.contains(where: { $0.id == acc.id }), !accountsBeingRemoved.contains(acc.id) else { return }
                let header = SessionCookie.header(cookies)
                guard !header.isEmpty else { throw BiliError.signedOut }
                let watcher = LiveWatcher(options: WatchOptions(
                    accountID: acc.id,
                    accountName: acc.displayName,
                    cookie: header,
                    roomID: targetRoomID,
                    activityURL: customActivityURL,
                    autoClaim: false,
                    manualTaskIDs: manualIDs,
                    watchThreads: 1
                ))
                await watcher.claimSingleTask(taskID: node.id, isActivityTask: node.isActivityTask)
                let snap = await watcher.snapshot(includeWorkers: false)
                if !snap.allTasks.isEmpty, currentRoomScopeKey == scopeKey,
                   accounts.contains(where: { $0.id == acc.id }) {
                    var sync = accountSync[acc.id, default: AccountSync()]
                    sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                    sync.lastSync = snap.lastTaskSync ?? Date()
                    accountSync[acc.id] = sync
                }
                for ev in await watcher.drainEvents() {
                    log(ev.category, "[\(acc.displayName)] \(ev.message)")
                    if ev.notify { notify("[\(acc.displayName)] \(ev.message)", level: ev.level) }
                }
            } catch {
                recordLoginIssue(error, for: acc.id)
                log("领奖", "[\(acc.displayName)] 领取失败：\(node.rewardDisplayTitle)：\(error.localizedDescription)")
            }
        }
    }

    func refreshIdleProgressIfStale() {
        guard !guarding, account != nil else { return }
        if let date = currentLastSync, Date().timeIntervalSince(date) < Double(defaultPollSeconds) { return }
        refresh()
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
        if let coordinator = multiWatcher, guarding {
            Task { await coordinator.refreshProgressOnce() }
            return
        }
        guard let id = roomID, !refreshing else { return }
        refreshing = true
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

        var participants = accounts.filter { syncedAccounts.contains($0.id) || $0.id == selectedID }
        if participants.isEmpty, let current = account { participants = [current] }
        let uids = participants.map(\.id)

        refreshTask = Task {
            defer {
                if !Task.isCancelled {
                    refreshing = false
                    for uid in uids { accountSync[uid]?.syncing = false }
                }
            }

            let anonClient = LiveBilibiliClient(cookieHeader: "")
            defer { Task { await anonClient.close() } }

            if let info = try? await anonClient.getRoomInfo(roomID: id), info.roomID > 0 {
                self.roomInfo = info
                self.recordRecentRoom(info)
            }
            guard !uids.isEmpty else { return }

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
                        cachedDiscovery = fetched
                        discoveredAt = Date()
                        discoveredAtURL = discoveryURL
                        detectedIDs = fetched.trackingTaskIDs
                        discovery = fetched
                        taskIDs = fetched.trackingTaskIDs
                    } catch {
                        let issue = (error as? LocalizedError)?.errorDescription ?? "暂时未读取到活动信息，稍后重试"
                        for uid in uids {
                            if accountSync[uid]?.issue != issue { log("奖励", issue) }
                            accountSync[uid, default: AccountSync()].issue = issue
                        }
                        return
                    }
                }
            }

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
                    guard !header.isEmpty else { throw BiliError.signedOut }
                    let client = LiveBilibiliClient(cookieHeader: header)
                    defer { Task { await client.close() } }
                    let result = try await client.getActivityTaskProgress(taskIDs: taskIDs)
                    return .success((result.nodes, result.serverTime))
                } catch {
                    return .failure(error)
                }
            }, receive: { [weak self] uid, result in
                guard let self, scopeKey == currentRoomScopeKey else { return }
                var sync = accountSync[uid, default: AccountSync()]
                sync.syncing = false
                let name = accounts.first { $0.id == uid }?.displayName ?? String(uid)
                switch result {
                case .success(let payload):
                    let enriched = ActivityParser.activityProgressNodes(payload.nodes, metadataByID: metaByID)
                    let nowTs = payload.serverTime ?? Date().timeIntervalSince1970
                    let focused = ActivityParser.focusTaskNodes(enriched, nowTimestamp: nowTs, manualStageLabel: manualStageLabel)
                    accountsNeedingLogin.remove(uid)
                    if focused.hasReportedProgress {
                        sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                        sync.lastSync = Date()
                        sync.issue = nil
                        log("奖励", "\(name) 已更新 \(focused.nodes.count) 项奖励进度")
                    } else {
                        let today = ActivityParser.bilibiliDay(containing: Date(timeIntervalSince1970: nowTs))
                        let previousDay = sync.lastSync.map(ActivityParser.bilibiliDay(containing:))
                        let keepConfirmed = sync.roomScopeKey == scopeKey && previousDay == today
                            && (focused.nodes.isEmpty || sync.focusedGroup?.groupLabel == focused.groupLabel)
                        if !keepConfirmed {
                            sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                            sync.lastSync = nil
                        }
                        let issue = "B 站暂未返回当前场次进度"
                        if sync.issue != issue { log("奖励", "\(name) · \(issue)") }
                        sync.issue = issue
                    }
                case .failure(let error):
                    let issue = (error as? LocalizedError)?.errorDescription ?? "同步失败，请稍后重试"
                    let knownTasks = sync.roomScopeKey == scopeKey ? sync.allTasks : []
                    let enriched = ActivityParser.activityProgressNodes(knownTasks, metadataByID: metaByID)
                    if !enriched.isEmpty {
                        let focused = ActivityParser.focusTaskNodes(enriched, manualStageLabel: manualStageLabel)
                        sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                    }
                    if sync.issue != issue { log("奖励", "\(name) · \(issue)") }
                    sync.issue = issue
                    recordLoginIssue(error, for: uid)
                }
                accountSync[uid] = sync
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
        refreshTask?.cancel()
        refreshing = false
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

    func log(_ category: String, _ text: String) {
        let normalized: String
        switch category {
        case "直播", "计时": normalized = "挂宝"
        case "活动": normalized = "奖励"
        default: normalized = category
        }
        logs.append(LogEntry(category: normalized, message: text))
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    func setLocalNotificationsEnabled(_ enabled: Bool) {
        localNotifications = enabled
        guard enabled else { return }
        Task {
            let granted = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            if granted != true {
                localNotifications = false
            }
        }
    }

    func notify(_ text: String, level: String = "info") {
        let wantsSystem = localNotifications
        guard wantsSystem else { return }
        Task {
            let content = UNMutableNotificationContent()
            content.title = AppMetadata.appName
            content.body = text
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

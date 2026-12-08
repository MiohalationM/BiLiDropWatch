import DropsCore
import Foundation

extension Workspace {
    // MARK: - Claiming & Manual Refresh

    private enum OneShotClaimOperation {
        case batch
        case single(taskID: String, isActivityTask: Bool, displayTitle: String)
    }

    private enum TaskProgressFetchOutcome: Sendable {
        case success(nodes: [ActivityTaskNode], serverTime: TimeInterval?, requestStartedAt: Date)
        case failure(error: Error, requestStartedAt: Date)
    }

    func cancelIdleClaimTasks() {
        idleBatchClaimTask?.cancel()
        idleBatchClaimTask = nil
        for (_, task) in singleClaimTasks {
            task.cancel()
        }
        singleClaimTasks.removeAll()
    }

    private func runOneShotClaim(
        for acc: Account,
        targetRoomID: String,
        scopeKey: String,
        activityURL: URL?,
        manualTaskIDs: [String],
        stageLabel: String?,
        operation: OneShotClaimOperation
    ) async {
        do {
            let loaded = try await Self.loadValidatedCookieHeader(for: acc.id)
            guard !Task.isCancelled,
                  accounts.contains(where: { $0.id == acc.id }),
                  !accountsBeingRemoved.contains(acc.id) else { return }
            let claimStartedAt = Date()
            let watcher = LiveWatcher(options: WatchOptions(
                accountID: acc.id,
                accountName: acc.displayName,
                cookie: loaded.header,
                roomID: targetRoomID,
                activityURL: activityURL,
                autoClaim: false,
                manualTaskIDs: manualTaskIDs,
                watchThreads: 1,
                manualStageLabel: stageLabel,
                autoClaimPolicy: autoClaimPolicy
            ))
            switch operation {
            case .batch:
                await watcher.claimCompletedTasksAndWait()
            case let .single(taskID, isActivityTask, _):
                await watcher.claimSingleTask(taskID: taskID, isActivityTask: isActivityTask)
            }
            guard !Task.isCancelled else { return }
            let snap = await watcher.snapshot(includeWorkers: false)
            if !snap.allTasks.isEmpty,
               currentRoomScopeKey == scopeKey,
               accounts.contains(where: { $0.id == acc.id }) {
                var sync = accountSync[acc.id, default: AccountSync()]
                sync.applyTasks(snap.allTasks, focused: snap.focusedGroup, scopeKey: scopeKey)
                sync.lastSync = snap.lastTaskSync ?? sync.lastSync
                sync.lastAttemptAt = sync.lastSync ?? claimStartedAt
                accountSync[acc.id] = sync
                if sync.claimableCount == 0 || sync.overallProgress.allClaimed {
                    autoClaimAttentionAccountIDs.remove(acc.id)
                }
            }
            for ev in await watcher.drainEvents() {
                if ev.category == "领奖" {
                    let clearedBatch = ev.message.contains("批量领取完成：") && ev.message.contains("失败 0 个")
                    let clearedSingle = ev.message.hasPrefix("已领取：")
                        && ((accountSync[acc.id]?.claimableCount ?? 0) == 0
                            || accountSync[acc.id]?.overallProgress.allClaimed == true)
                    if clearedBatch || clearedSingle {
                        autoClaimAttentionAccountIDs.remove(acc.id)
                    }
                }
                log(ev.category, ev.message, level: ev.level, accountID: acc.id, accountName: acc.displayName)
                if ev.notify {
                    notify("[\(acc.displayName)] \(ev.message)", kind: notificationKind(for: ev), level: ev.level)
                }
            }
        } catch {
            if Task.isCancelled { return }
            recordLoginIssue(error, for: acc.id)
            let failureText: String
            switch operation {
            case .batch:
                failureText = "领奖失败：\(error.localizedDescription)"
            case let .single(_, _, displayTitle):
                failureText = "领取失败：\(displayTitle)：\(error.localizedDescription)"
            }
            log(
                "领奖",
                failureText,
                level: "warning",
                accountID: acc.id,
                accountName: acc.displayName
            )
        }
    }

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
            let sortedIDs = targetIDs.sorted()
            guard !sortedIDs.allSatisfy({ isAccountClaiming($0) }) else { return }
            let now = ContinuousClock.now
            for (index, id) in sortedIDs.enumerated() {
                claimingAccountIDs.insert(id)
                claimingAccountPendingUntil[id] = now.advanced(by: .seconds(2.5 + Double(index) * 1.5))
            }
            Task {
                await coordinator.claimCompletedTasks(accountIDs: targetIDs)
                log("领奖", "已触发批量领奖")
                wakeSnapshotPoller()
            }
            return
        }

        guard !oneShotClaiming, accountsClaimingSingle.isEmpty, claimingAccountIDs.isEmpty else { return }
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

        idleBatchClaimTask?.cancel()
        idleBatchClaimTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.oneShotClaiming = false
                self.idleBatchClaimTask = nil
                self.reconcileAutoStartMonitor()
            }
            for acc in targets {
                guard !Task.isCancelled else { return }
                await self.runOneShotClaim(
                    for: acc,
                    targetRoomID: targetRoomID,
                    scopeKey: scopeKey,
                    activityURL: customActivityURL,
                    manualTaskIDs: manualIDs,
                    stageLabel: stageLabel,
                    operation: .batch
                )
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

        if guarding && (activeGuardAccountIDs.contains(uid) || guardStatusByID[uid] != nil) {
            guard let coordinator = multiWatcher else { return }
            claimingAccountIDs.insert(uid)
            claimingAccountPendingUntil[uid] = ContinuousClock.now.advanced(by: .seconds(2.5))
            Task { [weak self] in
                await coordinator.claimCompletedTasks(accountIDs: [uid])
                self?.log("领奖", "已触发单账号领奖", accountID: acc.id, accountName: acc.displayName)
                self?.wakeSnapshotPoller()
            }
            return
        }

        accountsClaimingSingle.insert(uid)
        claimingAccountIDs.insert(uid)
        let scopeKey = currentRoomScopeKey
        let manualIDs = guarding ? activeGuardManualTaskIDs : Bilibili.taskIDs(taskInput)
        let stageLabel = guarding ? activeGuardStageLabel : manualStageLabel
        let customActivityURL = guarding ? activeGuardActivityURL : Bilibili.officialURL(activityInput)

        singleClaimTasks[uid]?.cancel()
        singleClaimTasks[uid] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.accountsClaimingSingle.remove(uid)
                self.claimingAccountIDs.remove(uid)
                self.singleClaimTasks.removeValue(forKey: uid)
                self.reconcileAutoStartMonitor()
            }
            await self.runOneShotClaim(
                for: acc,
                targetRoomID: targetRoomID,
                scopeKey: scopeKey,
                activityURL: customActivityURL,
                manualTaskIDs: manualIDs,
                stageLabel: stageLabel,
                operation: .batch
            )
        }
    }

    func claimSingleReward(_ node: ActivityTaskNode) {
        guard let acc = account, let targetRoomID = roomID, !isSelectedAccountClaiming,
              !accountsBeingRemoved.contains(acc.id), !guarding || multiWatcher != nil else {
            return
        }
        accountsClaimingSingle.insert(acc.id)
        claimingAccountIDs.insert(acc.id)
        let scopeKey = currentRoomScopeKey
        let manualIDs = Bilibili.taskIDs(taskInput)
        let stageLabel = manualStageLabel
        let customActivityURL = Bilibili.officialURL(activityInput)

        singleClaimTasks[acc.id]?.cancel()
        singleClaimTasks[acc.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.accountsClaimingSingle.remove(acc.id)
                self.claimingAccountIDs.remove(acc.id)
                self.singleClaimTasks.removeValue(forKey: acc.id)
                self.reconcileAutoStartMonitor()
            }
            let claimStartedAt = Date()
            if let coordinator = self.multiWatcher, self.guarding {
                let handled = await coordinator.claimSingleTask(
                    accountID: acc.id,
                    taskID: node.id,
                    isActivityTask: node.isActivityTask
                )
                guard !Task.isCancelled else { return }
                if handled {
                    let snap = await coordinator.snapshot(includeWorkers: false)
                    if self.currentRoomScopeKey == scopeKey, self.accounts.contains(where: { $0.id == acc.id }),
                       let accSnap = snap.accounts.first(where: { $0.accountID == acc.id }) {
                        var sync = self.accountSync[acc.id, default: AccountSync()]
                        sync.applyTasks(accSnap.allTasks, focused: accSnap.focusedGroup, scopeKey: scopeKey)
                        sync.lastSync = accSnap.lastTaskSync ?? sync.lastSync
                        sync.lastAttemptAt = sync.lastSync ?? claimStartedAt
                        self.accountSync[acc.id] = sync
                        if sync.claimableCount == 0 || sync.overallProgress.allClaimed {
                            self.autoClaimAttentionAccountIDs.remove(acc.id)
                        }
                    }
                    return
                }
            }

            await self.runOneShotClaim(
                for: acc,
                targetRoomID: targetRoomID,
                scopeKey: scopeKey,
                activityURL: customActivityURL,
                manualTaskIDs: manualIDs,
                stageLabel: stageLabel,
                operation: .single(
                    taskID: node.id,
                    isActivityTask: node.isActivityTask,
                    displayTitle: node.rewardDisplayTitle
                )
            )
        }
    }

    // MARK: - Idle Refresh & Activity Rediscovery

    var refreshTargetAccounts: [Account] {
        var targets = accounts.filter {
            !accountsBeingRemoved.contains($0.id) && (syncedAccounts.contains($0.id) || $0.id == selectedID)
        }
        if targets.isEmpty, let current = account, !accountsBeingRemoved.contains(current.id) {
            targets = [current]
        }
        return targets
    }

    func cancelIdleRefreshRetry(resetAttempt: Bool = true) {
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

    func invalidateDiscoveryCache() {
        discoveredAt = nil
        discoveredAtURL = nil
        cachedDiscovery = nil
    }

    private func schedulePostMidnightRefresh(delay: TimeInterval, expectedScopeKey: String) {
        guard !guarding,
              !isNetworkOffline,
              roomID != nil,
              currentRoomScopeKey == expectedScopeKey else {
            return
        }
        let safeDelay = max(0.5, min(delay, 10.0))
        idleRefreshRetryTask?.cancel()
        idleRefreshRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(safeDelay))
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
            self.invalidateDiscoveryCache()
            self.invalidateDiscoveryOnNextRefresh = true
            self.forceRescheduleMonitorAfterRefresh = true
            if self.refreshing {
                self.pendingRefreshAfterCurrent = true
            } else {
                self.performRefresh(isAutomaticRetry: false)
            }
        }
    }

    func cancelIdleRefresh() {
        cancelIdleRefreshRetry()
        refreshToken &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        pendingRefreshAfterCurrent = false
        inFlightRefreshAccountIDs.removeAll()
        inFlightRefreshScopeKey = ""
        inFlightRefreshStartedAt = nil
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
            roomInfoAvailable: roomInfo != nil && !roomInfoStale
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
        while !Task.isCancelled {
            let now = Date()
            guard let nextDay = Self.bilibiliCalendar.dateInterval(of: .day, for: now)?.end else { return }
            let targetDate = nextDay.addingTimeInterval(5.0)
            while !Task.isCancelled {
                let remaining = targetDate.timeIntervalSinceNow
                if remaining <= 0 { break }
                let chunk: TimeInterval = remaining > 600
                    ? min(remaining - 60, 1800)
                    : remaining
                do {
                    try await Task.sleep(for: .seconds(chunk))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            if !guarding, !isNetworkOffline, account != nil {
                let currentRefreshStartedPostBoundary = refreshing
                    && (inFlightRefreshStartedAt.map { $0 >= nextDay } == true)
                if !currentRefreshStartedPostBoundary {
                    invalidateDiscoveryCache()
                    if refreshing {
                        invalidateDiscoveryOnNextRefresh = true
                        pendingRefreshAfterCurrent = true
                    } else {
                        refresh()
                    }
                }
            }
        }
    }

    func refresh() {
        performRefresh(isAutomaticRetry: false)
    }

    private func performRefresh(isAutomaticRetry: Bool) {
        if guarding {
            if let coordinator = multiWatcher {
                Task { await coordinator.refreshProgressOnce() }
            }
            return
        }
        guard let id = roomID else {
            if roomInfo != nil {
                roomInfo = nil
            }
            roomInfoStale = false
            accountSync.removeAll()
            reconcileAutoStartMonitor()
            return
        }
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
            if refreshedRoomID != id {
                roomInfo = nil
                roomInfoStale = false
            }
            refreshedRoomID = id
            refreshedActivityURL = discoveryURL
            refreshedTaskIDs = typed
            accountSync.removeAll()
        }
        if invalidateDiscoveryOnNextRefresh {
            invalidateDiscoveryOnNextRefresh = false
            invalidateDiscoveryCache()
        }

        let uids = refreshTargetAccounts.map(\.id)
        inFlightRefreshAccountIDs = Set(uids)
        inFlightRefreshScopeKey = scopeKey
        inFlightRefreshStartedAt = Date()

        refreshTask = Task {
            var hadTransientError = false
            var needsPostMidnightRefresh = false
            defer {
                if self.refreshToken == token {
                    for uid in uids { accountSync[uid]?.syncing = false }
                    refreshing = false
                    inFlightRefreshAccountIDs.removeAll()
                    inFlightRefreshScopeKey = ""
                    inFlightRefreshStartedAt = nil
                    let now = Date()
                    let postMidnightTarget = ActivityParser.bilibiliDay(containing: now).addingTimeInterval(5.0)
                    let remainingPostMidnight = postMidnightTarget.timeIntervalSince(now)
                    let canFollowUpNow = !Task.isCancelled && !guarding && roomID != nil && !isNetworkOffline
                    let immediatePostMidnight = needsPostMidnightRefresh && remainingPostMidnight <= 0
                    let shouldFollowUp = (pendingRefreshAfterCurrent || immediatePostMidnight) && canFollowUpNow
                    pendingRefreshAfterCurrent = false
                    if shouldFollowUp {
                        if needsPostMidnightRefresh {
                            invalidateDiscoveryOnNextRefresh = true
                        }
                        performRefresh(isAutomaticRetry: false)
                    } else if !Task.isCancelled {
                        let forceReschedule = forceRescheduleMonitorAfterRefresh
                        forceRescheduleMonitorAfterRefresh = false
                        reconcileAutoStartMonitor(forceReschedule: forceReschedule)
                        if needsPostMidnightRefresh && canFollowUpNow {
                            schedulePostMidnightRefresh(delay: remainingPostMidnight, expectedScopeKey: scopeKey)
                        } else if hadTransientError {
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
                    self.roomInfoStale = false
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
            let discoveryDay: Date?
            if !typed.isEmpty {
                discovery = cachedDiscovery
                taskIDs = typed
                discoveryDay = nil
            } else {
                let nowForDiscovery = Date()
                let fresh = discoveredAt.map {
                    nowForDiscovery.timeIntervalSince($0) < 300
                        && ActivityParser.bilibiliDay(containing: $0) == ActivityParser.bilibiliDay(containing: nowForDiscovery)
                } == true
                if discoveredAtURL == discoveryURL, fresh, let cached = cachedDiscovery, !cached.trackingTaskIDs.isEmpty {
                    discovery = cached
                    taskIDs = cached.trackingTaskIDs
                    discoveryDay = discoveredAt.map(ActivityParser.bilibiliDay(containing:))
                } else {
                    let discoveryStartedAt = Date()
                    do {
                        let fetched = try await anonClient.discoverLiveActivityTasks(roomID: id, activityURL: Bilibili.officialURL(activityInput))
                        guard self.refreshToken == token && !Task.isCancelled else { return }
                        let discoveryCompletedAt = Date()
                        if ActivityParser.bilibiliDay(containing: discoveryStartedAt) != ActivityParser.bilibiliDay(containing: discoveryCompletedAt) {
                            invalidateDiscoveryCache()
                            needsPostMidnightRefresh = true
                            return
                        }
                        cachedDiscovery = fetched
                        discoveredAt = discoveryStartedAt
                        discoveredAtURL = discoveryURL
                        detectedIDs = fetched.trackingTaskIDs
                        discovery = fetched
                        taskIDs = fetched.trackingTaskIDs
                        discoveryDay = ActivityParser.bilibiliDay(containing: discoveryStartedAt)
                    } catch {
                        guard self.refreshToken == token && !Task.isCancelled else { return }
                        if BilibiliNetworkRetry.isTransientTransportError(error) {
                            hadTransientError = true
                        }
                        let discoveryFailedAt = Date()
                        if ActivityParser.bilibiliDay(containing: discoveryStartedAt) != ActivityParser.bilibiliDay(containing: discoveryFailedAt) {
                            invalidateDiscoveryCache()
                            needsPostMidnightRefresh = true
                            return
                        }
                        let issue = (error as? LocalizedError)?.errorDescription ?? "暂时未读取到活动信息，稍后重试"
                        let attemptAt = discoveryStartedAt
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

            await AccountPolling.run(accounts: uids, fetch: { uid -> TaskProgressFetchOutcome in
                let requestStartedAt = Date()
                do {
                    let loaded = try await Self.loadValidatedCookieHeader(for: uid)
                    let client = LiveBilibiliClient(cookieHeader: loaded.header)
                    defer { Task { await client.close() } }
                    let result = try await client.getActivityTaskProgress(taskIDs: taskIDs)
                    return .success(nodes: result.nodes, serverTime: result.serverTime, requestStartedAt: requestStartedAt)
                } catch {
                    return .failure(error: error, requestStartedAt: requestStartedAt)
                }
            }, receive: { [weak self] uid, outcome in
                guard let self,
                      self.refreshToken == token,
                      !Task.isCancelled,
                      !self.guarding,
                      scopeKey == currentRoomScopeKey,
                      self.accounts.contains(where: { $0.id == uid }),
                      !self.accountsBeingRemoved.contains(uid) else { return }
                let requestStartedAt: Date
                switch outcome {
                case let .success(_, _, startedAt): requestStartedAt = startedAt
                case let .failure(_, startedAt): requestStartedAt = startedAt
                }
                let completedAt = Date()
                let requestDay = ActivityParser.bilibiliDay(containing: requestStartedAt)
                let completedDay = ActivityParser.bilibiliDay(containing: completedAt)
                let crossedDayBoundary = (requestDay != completedDay) || (discoveryDay != nil && discoveryDay != completedDay)

                var sync = accountSync[uid, default: AccountSync()]
                sync.syncing = false
                let name = accounts.first { $0.id == uid }?.displayName ?? String(uid)

                if crossedDayBoundary {
                    // Request or discovery began before UTC+8 midnight and returned after midnight:
                    // never stamp today's date onto a pre-midnight response; trigger a fresh post-midnight sync.
                    if let existingSync = sync.lastSync,
                       ActivityParser.bilibiliDay(containing: existingSync) == completedDay {
                        sync.lastSync = nil
                    }
                    sync.lastAttemptAt = requestStartedAt
                    accountSync[uid] = sync
                    invalidateDiscoveryCache()
                    needsPostMidnightRefresh = true
                    return
                }

                switch outcome {
                case let .success(nodes, serverTime, _):
                    let serverDate = serverTime.map { Date(timeIntervalSince1970: $0) }
                    let effectiveSyncDate: Date
                    var serverBehindLocalDay = false
                    if let serverDate {
                        let serverDay = ActivityParser.bilibiliDay(containing: serverDate)
                        if serverDay < completedDay {
                            effectiveSyncDate = serverDate
                            serverBehindLocalDay = true
                        } else if serverDay > requestDay {
                            effectiveSyncDate = requestStartedAt
                        } else {
                            effectiveSyncDate = serverDate
                        }
                    } else {
                        effectiveSyncDate = requestStartedAt
                    }
                    let nowTs = effectiveSyncDate.timeIntervalSince1970
                    sync.lastAttemptAt = effectiveSyncDate
                    let enriched = ActivityParser.activityProgressNodes(nodes, metadataByID: metaByID)
                    let focused = ActivityParser.focusTaskNodes(enriched, nowTimestamp: nowTs, manualStageLabel: manualStageLabel)
                    if focused.hasReportedProgress {
                        if statusByID[uid] != "账号不匹配" {
                            accountsNeedingLogin.remove(uid)
                        }
                        sync.applyTasks(enriched, focused: focused, scopeKey: scopeKey)
                        sync.lastSync = effectiveSyncDate
                        sync.issue = nil
                        log("奖励", "已更新 \(focused.nodes.count) 项奖励进度", accountID: uid, accountName: name)
                    } else {
                        let today = ActivityParser.bilibiliDay(containing: effectiveSyncDate)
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
                    if serverBehindLocalDay {
                        invalidateDiscoveryCache()
                        hadTransientError = true
                    }
                case let .failure(error, _):
                    sync.lastAttemptAt = requestStartedAt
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
                if sync.claimableCount == 0 || sync.overallProgress.allClaimed {
                    autoClaimAttentionAccountIDs.remove(uid)
                }
            })
        }
    }

    func rediscover() {
        selectedRewardStage = nil
        if guarding {
            if let coordinator = multiWatcher {
                Task { await coordinator.rediscoverTasksOnce() }
            }
            return
        }
        invalidateDiscoveryCache()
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
        forceRescheduleMonitorAfterRefresh = false
        invalidateDiscoveryOnNextRefresh = false
        cancelAutoStartMonitor()
        if roomID != nil { rediscover() }
        return true
    }
}

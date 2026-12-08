import DropsCore
import Foundation

extension Workspace {
    // MARK: - Live Multi-Account Guard Mutations

    func makeSessionWatchOptions(for acc: Account, cookieHeader: String) -> WatchOptions? {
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

    func enqueueAccountGuardMutation(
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
        autoClaimAttentionAccountIDs.remove(uid)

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
                let loaded = try await Self.loadCookieHeaderWithHealth(for: uid)
                guard self.guardSessionToken == sessionToken,
                      self.guarding,
                      self.multiWatcher === coordinator,
                      !self.accountsBeingRemoved.contains(uid) else {
                    return
                }
                self.cookieHealthByID[uid] = loaded.health
                guard !loaded.header.isEmpty, loaded.health.hasSessdata else { throw BiliError.signedOut }
                guard let options = self.makeSessionWatchOptions(for: acc, cookieHeader: loaded.header) else { return }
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
                        self.telemetry.snapshotsByID[uid] = accSnap
                        let summary = self.makeAccountGuardSummary(from: accSnap, scopeKey: self.currentRoomScopeKey)
                        if self.guardStatusByID[uid] != summary {
                            self.guardStatusByID[uid] = summary
                        }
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
                ?? self.telemetry.snapshotsByID[uid]?.accountName
                ?? String(uid)
            let remainingActive = await coordinator.stopAccount(uid)
            guard self.guardSessionToken == sessionToken,
                  self.multiWatcher === coordinator else {
                return
            }
            let residualEvents = await coordinator.drainEvents()
            self.handleDrainedEvents(residualEvents, multiAccount: self.activeGuardAccountIDs.count > 1)
            self.activeGuardAccountIDs.remove(uid)
            self.guardStatusByID.removeValue(forKey: uid)
            self.telemetry.snapshotsByID.removeValue(forKey: uid)
            self.claimingAccountIDs.remove(uid)
            self.claimingAccountPendingUntil.removeValue(forKey: uid)
            self.consecutiveCompletedPollsByAccount.removeValue(forKey: uid)
            self.completedInSessionAccountIDs.remove(uid)
            self.autoClaimAttentionAccountIDs.remove(uid)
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

    func hotRecoverAccountInGuard(_ account: Account, cookieHeader: String) {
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
            self.autoClaimAttentionAccountIDs.remove(uid)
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
                    self.telemetry.snapshotsByID[uid] = accSnap
                    let summary = self.makeAccountGuardSummary(from: accSnap, scopeKey: self.currentRoomScopeKey)
                    if self.guardStatusByID[uid] != summary {
                        self.guardStatusByID[uid] = summary
                    }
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

    func startGuard(ignoreAutoStopForSession: Bool = false, suppressStartNotification: Bool = false) {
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
            syncedAccounts.insert(current.id)
            prefs.set(syncedAccounts.sorted().map(String.init), forKey: "syncedAccounts")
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
        wakeSnapshotPoller()
        actionMessage = nil
        lastSessionSummary = nil
        completedInSessionAccountIDs.removeAll()
        consecutiveCompletedPollsByAccount.removeAll()
        guardStatusByID.removeAll()
        claimingAccountIDs.removeAll()
        claimingAccountPendingUntil.removeAll()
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
        forceRescheduleMonitorAfterRefresh = false
        invalidateDiscoveryOnNextRefresh = false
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
                    let loaded = try await Self.loadValidatedCookieHeader(for: acc.id)
                    optionsList.append(WatchOptions(
                        accountID: acc.id,
                        accountName: acc.displayName,
                        cookie: loaded.header,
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
                self.resetGuardState()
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
                if !suppressStartNotification {
                    self.notify(waitingSummary, kind: .liveStart)
                }
            } else if optionsList.count > 1 {
                let totalRoutes = optionsList.count * threads
                let startSummary = "开始挂宝：房间 \(targetRoomID)（\(optionsList.count) 个账号，每号 \(threads) 路，共 \(totalRoutes) 路）"
                self.log("挂宝", startSummary)
                if !suppressStartNotification {
                    self.notify(startSummary, kind: .liveStart)
                }
            } else {
                let startSummary = "开始挂宝：房间 \(targetRoomID)（\(threads) 路并发）"
                self.log("挂宝", startSummary)
                if !suppressStartNotification {
                    self.notify(startSummary, kind: .liveStart)
                }
            }
            self.startSnapshotPolling(for: coordinator, sessionToken: sessionToken, scopeKey: scopeKey)
        }
    }

    func makeAccountGuardSummary(from accSnap: AccountWatchSnapshot, scopeKey: String) -> AccountGuardSummary {
        let sync = accountSync[accSnap.accountID].flatMap {
            ($0.roomScopeKey.isEmpty || $0.roomScopeKey == scopeKey) ? $0 : nil
        }
        let claimable = sync?.claimableCount ?? accSnap.allTasks.filter { !$0.isUtilityTimer && $0.isClaimable }.count
        let allClaimed = sync?.overallProgress.allClaimed ?? (accSnap.focusedGroup?.allReceived == true)
        return AccountGuardSummary(
            accountID: accSnap.accountID,
            running: accSnap.running,
            loginExpired: accSnap.loginExpired,
            waitingForLive: accSnap.isWaitingForLive,
            networkOffline: accSnap.networkOffline,
            activeWorkerCount: accSnap.acceptedCount,
            targetWorkerCount: accSnap.configuredThreads,
            claimableCount: claimable,
            allClaimed: allClaimed,
            lastClaimSummary: accSnap.lastClaimSummary
        )
    }

    func wakeSnapshotPoller(matching id: UUID? = nil) {
        guard let current = snapshotPollWakeContinuation else { return }
        if let id, current.id != id { return }
        snapshotPollWakeContinuation = nil
        current.continuation.resume()
    }

    private func sleepForSnapshotPoll(seconds: TimeInterval) async {
        let sleepID = UUID()
        let sleeper = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.wakeSnapshotPoller(matching: sleepID)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                if let previous = self.snapshotPollWakeContinuation {
                    self.snapshotPollWakeContinuation = nil
                    previous.continuation.resume()
                }
                self.snapshotPollWakeContinuation = (id: sleepID, continuation: continuation)
            }
        } onCancel: {
            sleeper.cancel()
            Task { @MainActor [weak self] in
                self?.wakeSnapshotPoller(matching: sleepID)
            }
        }
        sleeper.cancel()
    }

    private func startSnapshotPolling(for coordinator: MultiAccountWatcher, sessionToken: UInt64, scopeKey: String) {
        snapshotPollTask?.cancel()
        wakeSnapshotPoller()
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
                self.telemetry.snapshotsByID = nextSnapshotsByID
                let activeIDs = Set(liveSnapAccounts.filter { !$0.loginExpired }.map(\.accountID))
                if self.activeGuardAccountIDs != activeIDs { self.activeGuardAccountIDs = activeIDs }

                if let firstRoom = snap.accounts.compactMap(\.room).first(where: { $0.roomID > 0 }) {
                    self.roomInfoStale = false
                    if self.roomInfo != firstRoom {
                        self.roomInfo = firstRoom
                        self.recordRecentRoom(firstRoom)
                    }
                }
                let nowInstant = ContinuousClock.now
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
                    if accSnap.claiming {
                        self.claimingAccountIDs.remove(accSnap.accountID)
                        self.claimingAccountPendingUntil.removeValue(forKey: accSnap.accountID)
                    } else if let deadline = self.claimingAccountPendingUntil[accSnap.accountID], nowInstant >= deadline {
                        self.claimingAccountIDs.remove(accSnap.accountID)
                        self.claimingAccountPendingUntil.removeValue(forKey: accSnap.accountID)
                    }
                    if accSnap.loginExpired {
                        self.accountsNeedingLogin.insert(accSnap.accountID)
                        self.statusByID[accSnap.accountID] = "登录已过期"
                    }
                }
                self.handleDrainedEvents(events, multiAccount: snap.accounts.count > 1)
                var nextGuardStatusByID: [Int64: AccountGuardSummary] = [:]
                nextGuardStatusByID.reserveCapacity(liveSnapAccounts.count)
                for accSnap in liveSnapAccounts {
                    if let sync = self.accountSync[accSnap.accountID],
                       sync.roomScopeKey == scopeKey,
                       sync.claimableCount == 0 || sync.overallProgress.allClaimed {
                        self.autoClaimAttentionAccountIDs.remove(accSnap.accountID)
                    }
                    nextGuardStatusByID[accSnap.accountID] = self.makeAccountGuardSummary(from: accSnap, scopeKey: scopeKey)
                }
                if self.guardStatusByID != nextGuardStatusByID {
                    self.guardStatusByID = nextGuardStatusByID
                }
                if !snap.running {
                    if !snap.accounts.isEmpty && snap.accounts.allSatisfy(\.loginExpired) && self.completedInSessionAccountIDs.isEmpty {
                        self.log("挂宝", "所有参与账号登录已过期，挂宝已自动停止", level: "warning")
                        self.notify("所有参与账号登录已过期，挂宝已自动停止", kind: .accountIssue, level: "warning")
                    }
                    self.captureLastSessionSummary(completedAllRewards: false)
                    self.resetGuardState()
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
                            self.guardStatusByID.removeValue(forKey: id)
                            self.telemetry.snapshotsByID.removeValue(forKey: id)
                            self.claimingAccountIDs.remove(id)
                            self.claimingAccountPendingUntil.removeValue(forKey: id)
                            self.activeGuardAccountIDs.remove(id)
                            self.autoClaimAttentionAccountIDs.remove(id)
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
                let pollInterval: TimeInterval = (self.isMainWindowVisible
                    && !self.telemetry.isWaitingForLive
                    && !(self.telemetry.networkOffline || self.isNetworkOffline))
                    ? 1.0
                    : 4.0
                await self.sleepForSnapshotPoll(seconds: pollInterval)
            }
        }
    }

    func applyTelemetrySnapshot(_ snap: MultiAccountWatchSnapshot) {
        let preserveInitialWaiting = snap.lastRoomCheckAt == nil
            && snap.totalAccepted == 0
            && !snap.networkOffline
            && roomInfo != nil
            && roomInfo?.isLive == false
        telemetry.apply(snap, preserveWaitingForLive: preserveInitialWaiting)
    }

    func clearActiveGuardSessionMetadata() {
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

    func captureLastSessionSummary(completedAllRewards: Bool) {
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

    func resetGuardState() {
        guardSessionToken &+= 1
        startGuardTask?.cancel()
        startGuardTask = nil
        snapshotPollTask?.cancel()
        snapshotPollTask = nil
        wakeSnapshotPoller()
        cancelIdleClaimTasks()
        clearActiveGuardSessionMetadata()
        completedInSessionAccountIDs.removeAll()
        consecutiveCompletedPollsByAccount.removeAll()
        guardStatusByID.removeAll()
        claimingAccountIDs.removeAll()
        claimingAccountPendingUntil.removeAll()
        activeGuardAccountIDs.removeAll()
        autoClaimAttentionAccountIDs.removeAll()
        sessionSuppressAutoStop = false
        endPreventSleep()
        multiWatcher = nil
        guarding = false
        telemetry.reset()
        for uid in accountSync.keys {
            if accountSync[uid]?.claiming == true {
                accountSync[uid]?.claiming = false
            }
        }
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
        let coordinator = multiWatcher
        resetGuardState()
        if let coordinator {
            Task {
                _ = await coordinator.stop()
                let remaining = await coordinator.drainEvents()
                handleDrainedEvents(remaining, multiAccount: false, emitNotifications: false, updateClaimState: false)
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

    func handleDrainedEvents(
        _ events: [AccountLogEvent],
        multiAccount: Bool,
        emitNotifications: Bool = true,
        updateClaimState: Bool = true
    ) {
        for item in events {
            let isAccountEvent = item.accountID > 0
            if updateClaimState && isAccountEvent && item.event.category == "领奖" {
                let msg = item.event.message
                if msg.contains("批量领取完成：")
                    || msg.contains("未检测到可领取任务")
                    || msg.contains("暂不可用")
                    || msg.contains("缺少主播")
                    || msg.hasPrefix("已领取：") {
                    claimingAccountIDs.remove(item.accountID)
                    claimingAccountPendingUntil.removeValue(forKey: item.accountID)
                }
                if item.event.level == "warning"
                    || item.event.level == "error"
                    || msg.contains("领取失败")
                    || msg.contains("暂不可用")
                    || msg.contains("缺少主播") {
                    autoClaimAttentionAccountIDs.insert(item.accountID)
                } else if (msg.contains("批量领取完成：") && msg.contains("失败 0 个"))
                    || (msg.hasPrefix("已领取：")
                        && ((accountSync[item.accountID]?.claimableCount ?? 0) == 0
                            || accountSync[item.accountID]?.overallProgress.allClaimed == true)) {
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
            if emitNotifications && item.event.notify {
                let prefix = (multiAccount && isAccountEvent) ? "[\(item.accountName)] " : ""
                notify(
                    prefix + item.event.message,
                    kind: notificationKind(for: item.event),
                    level: item.event.level
                )
            }
        }
    }
}

import DropsCore
import Foundation

extension Workspace {
    // MARK: - Network, Wake & Auto-Start On Live Monitor

    func handleNetworkStatusChanged(isConnected: Bool) {
        let offline = !isConnected
        if isNetworkOffline != offline {
            isNetworkOffline = offline
        }
        if offline {
            roomInfoStale = true
            forceRescheduleMonitorAfterRefresh = false
            cancelIdleRefresh()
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
                wakeSnapshotPoller()
            } else {
                roomInfoStale = true
                cancelAutoStartMonitor()
                cancelIdleRefresh()
                if roomID != nil {
                    forceRescheduleMonitorAfterRefresh = true
                    refresh()
                } else {
                    forceRescheduleMonitorAfterRefresh = false
                    reconcileAutoStartMonitor(forceReschedule: true)
                }
            }
        }
    }

    func handleSystemWillSleep() {
        roomInfoStale = true
        if guarding {
            log("挂宝", "系统即将休眠")
        }
    }

    func handleSystemWake() {
        log("挂宝", "系统已从休眠唤醒，正在同步状态")
        if !cookieHealthTransientFailedIDs.isEmpty && !isNetworkOffline {
            refreshAllCookieHealth(only: cookieHealthTransientFailedIDs)
        }
        if guarding {
            if let watcher = multiWatcher {
                Task { await watcher.handleSystemWake() }
            }
            wakeSnapshotPoller()
        } else {
            roomInfoStale = true
            cancelAutoStartMonitor()
            cancelIdleRefresh()
            guard !isNetworkOffline else {
                forceRescheduleMonitorAfterRefresh = false
                return
            }
            if roomID != nil {
                forceRescheduleMonitorAfterRefresh = true
                refresh()
            } else {
                forceRescheduleMonitorAfterRefresh = false
                reconcileAutoStartMonitor(forceReschedule: true)
            }
        }
    }

    var currentAutoStartPauseKey: String {
        let dayEpoch = Int(ActivityParser.bilibiliDay(containing: Date()).timeIntervalSince1970)
        let stage = participatingFocusedGroupLabel ?? ""
        return "\(currentRoomScopeKey)|\(dayEpoch)|\(stage)"
    }

    func nextAutoStartBoundary(now: Date = Date()) -> (date: Date, label: String?)? {
        if let upcoming = participatingUpcomingStage(now: now) {
            return (Date(timeIntervalSince1970: upcoming.startTimestamp + 5.0), upcoming.label)
        }
        if let nextDay = Self.bilibiliCalendar.dateInterval(of: .day, for: now)?.end {
            return (nextDay.addingTimeInterval(5.0), nil)
        }
        return nil
    }

    var hasConfirmedUnfinishedParticipatingAccount: Bool {
        participatingAccountInputs.contains { input in
            !input.loginExpired
                && !input.needsLogin
                && input.synced
                && input.isSyncFreshForCurrentDay
                && !input.allClaimed
        }
    }

    func cancelAutoStartMonitor() {
        autoStartMonitorToken &+= 1
        autoStartMonitorTask?.cancel()
        autoStartMonitorTask = nil
        autoStartMonitorMode = nil
    }

    func reconcileAutoStartMonitor(forceReschedule: Bool = false, checkImmediately: Bool = false) {
        if !guarding && refreshing && forceRescheduleMonitorAfterRefresh {
            cancelAutoStartMonitor()
            return
        }
        let participating = participatingAccounts
        let hasEligible = participating.contains { !accountsNeedingLogin.contains($0.id) }
        let roomLive: Bool? = {
            guard !roomInfoStale, let info = roomInfo, info.roomID > 0 else { return nil }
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
            let stageSuffix = participatingFocusedGroupLabel.flatMap { $0.isEmpty ? nil : "（\($0)）" } ?? ""
            let text = "检测到直播间已开播且当前场次未领完\(stageSuffix)，已自动开始挂宝"
            log("挂宝", text)
            notify(text, kind: .liveStart)
            startGuard(suppressStartNotification: true)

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
            let shouldCheckImmediately = checkImmediately || roomInfo == nil
            autoStartMonitorTask = Task { [weak self] in
                await self?.runLightweightLivePollLoop(
                    token: token,
                    roomID: targetRoomID,
                    expectedScopeKey: scopeKey,
                    interval: interval,
                    checkImmediately: shouldCheckImmediately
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
                    roomInfoStale = false
                    if roomInfo != info {
                        roomInfo = info
                        recordRecentRoom(info)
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

        // Detach this completed boundary wait immediately so an in-flight pre-boundary refresh
        // finishing and reconciling cannot cancel our post-boundary wakeup handoff.
        autoStartMonitorToken &+= 1
        autoStartMonitorTask = nil
        autoStartMonitorMode = nil

        manuallyPausedAutoStartKey = nil
        if let stageLabel {
            log("挂宝", "下一场 \(stageLabel) 已到开放时间，正在检查直播间与奖励进度")
        } else {
            log("挂宝", "已进入新的一天，正在检查直播间与奖励进度")
        }

        invalidateDiscoveryCache()
        invalidateDiscoveryOnNextRefresh = true
        roomInfoStale = true
        forceRescheduleMonitorAfterRefresh = true

        if refreshing {
            pendingRefreshAfterCurrent = true
        } else if roomID != nil {
            refresh()
        } else {
            invalidateDiscoveryOnNextRefresh = false
            forceRescheduleMonitorAfterRefresh = false
            reconcileAutoStartMonitor(forceReschedule: true)
        }
    }
}

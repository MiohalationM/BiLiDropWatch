import AppKit
import DropsCore
import Foundation
import WebKit

extension Workspace {
    // MARK: - Auth & Account Management

    private enum CookieVerificationOutcome: Sendable {
        case verified(health: CookieHealth, matchedID: Bool)
        case failed(health: CookieHealth?, error: Error)
    }

    func requestOpenLoginFromMenuBar(replacing uid: Int64? = nil) {
        page = .activity
        setMainWindowVisible(true)
        beginLogin(replacing: uid)
    }

    private func resetLoginWebViewForRetry(_ flow: LoginFlow) async {
        let store = flow.site.cookies
        let existingCookies = await store.allCookies()
        for cookie in existingCookies {
            await store.deleteCookie(cookie)
        }
        let dataStore = flow.site.view.configuration.websiteDataStore
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        guard login === flow else { return }
        flow.site.view.stopLoading()
        flow.site.view.load(URLRequest(url: Bilibili.loginURL))
    }

    func beginLogin(replacing: Int64? = nil) {
        reloginTargetAccountID = replacing
        let flow = LoginFlow()
        flow.onSuccess = { [weak self, weak flow] account, cookies in
            guard let self, let flow, self.login === flow else { return }
            if let replacing, account.id != replacing {
                await self.resetLoginWebViewForRetry(flow)
                throw LoginError.differentAccount
            }
            try await CredentialStore.shared.save(cookies, for: account.id)
            guard self.login === flow else { return }
            let header = SessionCookie.header(cookies)
            self.upsertAccount(account)
            self.cookieHealthByID[account.id] = BilibiliSigning.inspectCookieHealth(header)
            self.statusByID[account.id] = "已验证"
            self.accountsNeedingLogin.remove(account.id)
            self.autoClaimAttentionAccountIDs.remove(account.id)
            self.log("账号", "已登录 \(account.displayName)", accountID: account.id, accountName: account.displayName)
            self.notify("账号登录成功：\(account.displayName)", kind: .general)
            self.login = nil
            if self.guarding && self.syncedAccounts.contains(account.id) {
                self.hotRecoverAccountInGuard(account, cookieHeader: header)
            } else {
                self.refresh()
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
        autoClaimAttentionAccountIDs.remove(account.id)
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

    func upsertAccount(_ account: Account) {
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
                    let loaded = try await Self.loadCookieHeaderWithHealth(for: uid)
                    health = loaded.health
                    guard loaded.health.hasSessdata, !loaded.header.isEmpty else {
                        return .failed(health: loaded.health, error: BiliError.signedOut)
                    }
                    let verified = try await Bilibili.account(cookie: loaded.header)
                    return .verified(health: loaded.health, matchedID: verified.id == uid)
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
            guard let self,
                  self.cookieHealthRefreshToken == token,
                  !self.guarding else { return }
            self.reconcileAutoStartMonitor()
        }
    }

    func verify(_ account: Account) {
        guard statusByID[account.id] != "验证中" else { return }
        statusByID[account.id] = "验证中"
        Task {
            do {
                let loaded = try await Self.loadCookieHeaderWithHealth(for: account.id)
                cookieHealthByID[account.id] = loaded.health
                guard !loaded.header.isEmpty, loaded.health.hasSessdata else { throw BiliError.signedOut }
                let verified = try await Bilibili.account(cookie: loaded.header)
                guard accounts.contains(where: { $0.id == account.id }) else { return }
                if verified.id == account.id {
                    statusByID[account.id] = "已验证"
                    accountsNeedingLogin.remove(account.id)
                } else {
                    statusByID[account.id] = "账号不匹配"
                    accountsNeedingLogin.insert(account.id)
                }
            } catch {
                guard accounts.contains(where: { $0.id == account.id }) else { return }
                statusByID[account.id] = error.localizedDescription
                recordLoginIssue(error, for: account.id)
            }
            if !guarding {
                reconcileAutoStartMonitor()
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
                handleDrainedEvents(residualEvents, multiAccount: false, emitNotifications: false, updateClaimState: false)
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
            singleClaimTasks.removeValue(forKey: uid)?.cancel()
            claimingAccountIDs.remove(uid)
            claimingAccountPendingUntil.removeValue(forKey: uid)
            accountSync[uid] = nil
            completedInSessionAccountIDs.remove(uid)
            consecutiveCompletedPollsByAccount.removeValue(forKey: uid)
            guardStatusByID.removeValue(forKey: uid)
            telemetry.snapshotsByID.removeValue(forKey: uid)
            activeGuardAccountIDs.remove(uid)
            if logAccountFilterID == uid { logAccountFilterID = nil }
            setSync(false, for: uid)
            if selectedID == uid { selectedID = accounts.first?.id }
            saveAccounts()
            reconcileAutoStartMonitor()
        }
    }

    func saveAccounts() {
        if let data = try? JSONEncoder().encode(accounts) { prefs.set(data, forKey: "accounts") }
    }

    func switchAccount() {
        prefs.set(selectedID.map { NSNumber(value: $0) }, forKey: "selected")
        selectedRewardStage = nil
        stopPlayback()
        activity = nil
        actionMessage = nil
        if let account { verify(account) }
        if !guarding {
            refreshIdleProgressIfStale()
            if syncedAccounts.isEmpty {
                reconcileAutoStartMonitor()
            }
        }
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
            reconcileAutoStartMonitor()
            return
        }
        if enabled {
            if !activeGuardAccountIDs.contains(uid) {
                joinGuardingAccount(uid)
            }
        } else if wasSynced || activeGuardAccountIDs.contains(uid) || guardStatusByID[uid] != nil {
            stopGuardingAccount(uid)
        }
    }

    // MARK: - Optional Player & Activity Sheet

    func teardownSiteView(_ site: SiteView?) {
        guard let site else { return }
        site.view.stopLoading()
        site.view.navigationDelegate = nil
        site.view.uiDelegate = nil
        site.view.loadHTMLString("", baseURL: nil)
    }

    func openPlayerSheet() {
        guard let account, let id = roomID else { return }
        stopPlayback()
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
        teardownSiteView(playback)
        playback = nil
        playbackRoomID = nil
        playerSheetPresented = false
    }

    func openActivity() {
        guard let url = activityURL else { return }
        let site = SiteView()
        activity = site
        let uid = selectedID
        activityLoadTask = Task { [weak self] in
            defer {
                if let self, self.activity === site {
                    self.activityLoadTask = nil
                }
            }
            do {
                let cookies = if let uid { try await CredentialStore.shared.load(uid) } else { [SessionCookie]() }
                guard !Task.isCancelled, let self, self.activity === site else { return }
                await site.load(url, cookies: cookies)
            } catch {
                guard !Task.isCancelled, let self, self.activity === site else { return }
                self.activity = nil
                self.message = error.localizedDescription
            }
        }
    }
}

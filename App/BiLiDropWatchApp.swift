import AppKit
import DropsCore
import SwiftUI

@main
struct BiLiDropWatchApp: App {
    @State private var model = Workspace()

    var body: some Scene {
        Window(AppMetadata.appName, id: "workspace") {
            WorkspaceRootView(model: model)
                .frame(minWidth: 820, minHeight: 620)
                .task {
                    model.refreshAllCookieHealth()
                    model.refresh()
                }
                .task {
                    await model.refreshAtBilibiliDayBoundary()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshIdleProgressIfStale()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stop()
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1080, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 \(AppMetadata.appName)") {
                    model.aboutSheetPresented = true
                }
                Button("检查更新…") {
                    model.aboutSheetPresented = true
                    model.updater.checkForUpdates()
                }
            }
            CommandGroup(after: .toolbar) {
                Button("刷新进度", action: model.refresh)
                    .keyboardShortcut("r")
                    .disabled(model.refreshing || model.roomID == nil)
            }
            CommandGroup(replacing: .help) {
                Button("\(AppMetadata.appName) 使用说明") { model.helpSheetPresented = true }
                Divider()
                Button("访问 GitHub 仓库") { NSWorkspace.shared.open(AppMetadata.repositoryURL) }
                Button("问题反馈…") { NSWorkspace.shared.open(AppMetadata.issuesURL) }
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(model: model)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarSymbol)
                if let text = model.menuBarStatusText {
                    Text(text)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if model.uiNetworkOffline { return "wifi.slash" }
        if model.uiIsWaitingForLive { return "moon.stars" }
        return model.guarding ? "sparkles" : "gift"
    }
}

private struct WorkspaceRootView: View {
    @Bindable var model: Workspace
    @Environment(\.openURL) private var openURL
    @State private var notificationPopoverPresented = false

    var body: some View {
        ZStack {
            if model.isMainWindowVisible {
                AtmosphericCanvasView(
                    isGuarding: model.guarding,
                    hasClaimable: model.needsManualClaimAttention
                )

                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(
            WindowVisibilityObserver { visible in
                model.setMainWindowVisible(visible)
            }
            .frame(width: 0, height: 0)
        )
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(model.guarding ? Color.teal : Color.accentColor)
                    Text(AppMetadata.appName)
                        .font(.headline.weight(.semibold))
                    if model.guarding {
                        Circle()
                            .fill(guardIndicatorColor)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel(guardIndicatorLabel)
                            .help(guardIndicatorLabel)
                    }
                }
                .padding(.horizontal, 4)
            }
            .adaptiveSharedBackgroundHidden()

            ToolbarItem(placement: .principal) {
                Picker("页面", selection: Binding(
                    get: { model.page ?? .activity },
                    set: { model.page = $0 }
                )) {
                    ForEach(SectionPage.allCases) { page in
                        Text(tabTitle(for: page)).tag(page)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            ToolbarItem(placement: .primaryAction) {
                accountToolbarMenu
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: model.refresh) {
                    Label("刷新进度", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .disabled(model.refreshing || model.roomID == nil)
                .help("刷新进度")

                Button {
                    notificationPopoverPresented.toggle()
                } label: {
                    Label(
                        "通知设置",
                        systemImage: model.notificationPrefs.enabled ? "bell.badge.fill" : "bell"
                    )
                    .labelStyle(.iconOnly)
                }
                .help(model.notificationPrefs.enabled ? "系统通知已开启 · 点击调整通知类别" : "系统通知已关闭 · 点击设置")
                .popover(isPresented: $notificationPopoverPresented, arrowEdge: .bottom) {
                    NotificationSettingsPopover(model: model)
                }

                Menu {
                    Button("使用说明") { model.helpSheetPresented = true }
                    Button("通知设置…") { notificationPopoverPresented = true }
                    Button("检查更新…") {
                        model.aboutSheetPresented = true
                        model.updater.checkForUpdates()
                    }
                    Divider()
                    Button("关于 \(AppMetadata.appName)") { model.aboutSheetPresented = true }
                    Button("GitHub 仓库") { openURL(AppMetadata.repositoryURL) }
                } label: {
                    Label("帮助与关于", systemImage: "questionmark.circle")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("帮助、关于与检查更新")
            }
        }
        .sheet(isPresented: Binding(get: { model.login != nil }, set: { shown in
            if !shown { model.login?.cancel(); model.login = nil }
        })) {
            if let flow = model.login { LoginSheet(flow: flow) }
        }
        .sheet(isPresented: Binding(get: { model.activity != nil }, set: { if !$0 { model.activity = nil } })) {
            if let activity = model.activity {
                VStack(spacing: 0) {
                    HStack {
                        Text("B 站活动页").font(.headline)
                        Spacer()
                        if let url = model.activityURL {
                            Button("在浏览器打开") { openURL(url) }
                        }
                        Button("完成") { model.activity = nil; model.refresh() }
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding()
                    Divider()
                    WebSurface(site: activity)
                }
                .frame(width: 820, height: 600)
            }
        }
        .sheet(isPresented: $model.playerSheetPresented, onDismiss: { model.stopPlayback() }) {
            PlayerSheet(model: model)
        }
        .sheet(isPresented: $model.helpSheetPresented) {
            HelpSheet(model: model)
        }
        .sheet(isPresented: $model.aboutSheetPresented) {
            AboutSheet(updater: model.updater)
        }
    }

    private var guardIndicatorColor: Color {
        if model.uiNetworkOffline { return .orange }
        if model.uiIsWaitingForLive { return .indigo }
        return .green
    }

    private var guardIndicatorLabel: String {
        if model.uiNetworkOffline { return "网络已断开，等待恢复" }
        if model.uiIsWaitingForLive { return "等待开播，开播后自动启动" }
        return "挂宝运行中"
    }

    private func tabTitle(for page: SectionPage) -> String {
        switch page {
        case .activity:
            model.needsManualClaimAttention ? "挂宝 (\(model.claimableCount))" : "挂宝"
        case .accounts:
            model.accounts.isEmpty ? "账号" : "账号 · \(model.accounts.count)"
        case .logs:
            "日志"
        }
    }

    private var accountToolbarMenu: some View {
        Menu {
            if model.accounts.isEmpty {
                Button("扫码登录 B 站") { model.beginLogin() }
            } else {
                ForEach(model.accounts) { account in
                    Button {
                        model.selectedID = account.id
                    } label: {
                        HStack {
                            Text("\(account.displayName)（\(model.accountQuickSummary(for: account.id))）")
                            if model.selectedID == account.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button("管理账号…") { model.page = .accounts }
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(accountIndicatorColor)
                    .frame(width: 7, height: 7)
                Text(model.account?.displayName ?? "未登录")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 112, alignment: .leading)
            }
        }
        .help("切换查看账号")
    }

    private var accountIndicatorColor: Color {
        guard let uid = model.selectedID else { return .secondary }
        if model.accountsNeedingLogin.contains(uid) { return .red }
        if let health = model.cookieHealthByID[uid], !health.isComplete { return .orange }
        return .green
    }

    @ViewBuilder
    private var pageContent: some View {
        switch model.page ?? .activity {
        case .activity: GuardDashboardView(model: model)
        case .accounts: AccountsView(model: model)
        case .logs: LogsPane(model: model)
        }
    }
}

private struct MenuBarPopoverView: View {
    @Bindable var model: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let stats = model.menuBarProgress
        let multiSummary = model.multiAccountSummary
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.roomInfo?.title.isEmpty == false ? model.roomInfo!.title : AppMetadata.appName)
                        .font(.headline)
                        .lineLimit(1)
                    if let info = model.roomInfo, info.roomID > 0 {
                        Text("\(roomStatusText(info)) · 房间 \(info.roomID)")
                            .font(.caption)
                            .foregroundStyle(info.isLive ? .green : (model.uiIsWaitingForLive ? .indigo : .secondary))
                    } else {
                        Text(model.guarding ? "正在后台挂宝" : "尚未开始挂宝")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.guarding {
                    let pill = statusPill
                    Text(pill.text)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(pill.color.opacity(0.16), in: Capsule())
                        .foregroundStyle(pill.color)
                }
            }

            if stats.target > 0 || stats.totalCount > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    if stats.target > 0 && stats.hasConfirmedProgress {
                        ProgressView(value: min(max(stats.current, 0), stats.target), total: stats.target)
                    }
                    HStack {
                        if !stats.hasConfirmedProgress && !stats.allClaimed {
                            Text("观看进度待同步")
                        } else if stats.totalCount > 0 {
                            Text("已领 \(stats.receivedCount)/\(stats.totalCount) 项 · \(ActivityParser.formatMinutes(stats.current))m")
                        } else {
                            Text("已确认 \(ActivityParser.formatMinutes(stats.current)) / \(ActivityParser.formatMinutes(stats.target)) 分钟")
                        }
                        Spacer()
                        if let remaining = stats.remaining, remaining > 0 {
                            Text("差 \(ActivityParser.formatMinutes(remaining))m")
                        } else if stats.allClaimed {
                            Text(multiSummary.unfinishedCount > 0 ? "当前号已领完" : "已领完")
                                .foregroundStyle(.green)
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                    if let etaText = popoverETAText {
                        Label(etaText, systemImage: "hourglass")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            }

            if model.participatingAccounts.count > 1 {
                Text(multiAccountStatusLine(summary: multiSummary))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(multiSummary.expiredCount > 0 ? .orange : .secondary)
                    .lineLimit(2)
            }

            if model.guarding, model.uiIsWaitingForLive, !model.uiNetworkOffline {
                Text("\(model.uiStandbyReadySummary) · \(model.uiLastRoomCheckText)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if model.guarding, !model.telemetry.summaryText.isEmpty {
                Text(model.telemetry.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if !model.guarding, let lastSession = model.currentRoomLastSessionSummary {
                Label(
                    lastSession.completedAllRewards
                        ? lastSession.formattedSentenceText
                        : String(format: "上轮平均约 %.1fx", lastSession.averageRate),
                    systemImage: "speedometer"
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Divider()

            menuBarActionRow(state: model.heroActionState)

            if !model.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Label("开播自动开始", systemImage: model.autoStartOnLive ? "bolt.badge.clock.fill" : "bolt.badge.clock")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(model.autoStartOnLive ? Color.primary : Color.secondary)
                        Spacer()
                        Toggle("开播自动开始", isOn: $model.autoStartOnLive)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.mini)
                    }
                    if model.autoStartOnLive && !model.guarding {
                        Text(model.autoStartStatusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }

            HStack {
                Button("打开主窗口") {
                    model.setMainWindowVisible(true)
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "workspace")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)

                Spacer()

                Button("退出 \(AppMetadata.appName)") {
                    model.stop()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            model.refreshIdleProgressIfStale()
        }
    }

    private var statusPill: (text: String, color: Color) {
        if model.uiNetworkOffline { return ("网络断开", .orange) }
        if model.uiIsWaitingForLive { return ("等待开播", .indigo) }
        return ("运行中", .green)
    }

    private func roomStatusText(_ info: RoomInfo) -> String {
        if info.isLive { return "直播中" }
        return model.uiIsWaitingForLive ? "未开播 · 等待开播中" : "未开播"
    }

    private var popoverETAText: String? {
        guard model.guarding else { return nil }
        if model.participatingAccounts.count > 1 {
            guard let eta = model.overallSessionETA ?? model.selectedAccountETA else { return nil }
            return "全部账号\(eta.summaryText)"
        }
        return model.selectedAccountETA?.summaryText
    }

    private func multiAccountStatusLine(summary: MultiAccountProgressSummary) -> String {
        var parts: [String] = []
        if summary.unfinishedCount > 0 {
            if model.guarding && model.uiNetworkOffline {
                parts.append("\(summary.unfinishedCount) 个等待重连")
            } else if model.guarding && model.uiIsWaitingForLive {
                parts.append("\(summary.unfinishedCount) 个等待开播")
            } else if model.guarding {
                parts.append("\(summary.unfinishedCount) 个挂宝中")
            } else {
                parts.append("\(summary.unfinishedCount) 个待完成")
            }
        }
        if summary.finishedClaimedCount > 0 {
            parts.append("\(summary.finishedClaimedCount) 个已领完")
        }
        if summary.expiredCount > 0 {
            parts.append("\(summary.expiredCount) 个需重登")
        }
        if parts.isEmpty {
            return "\(summary.participatingCount) 个参与账号"
        }
        return "多号（\(summary.participatingCount)）：" + parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func menuBarActionRow(state: GuardActionPresentation) -> some View {
        switch state.primary {
        case .completedResting:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("本场已领完", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                    Spacer()
                    Button(model.refreshing ? "刷新中…" : "刷新", action: model.refresh)
                        .dashboardActionButton()
                        .controlSize(.small)
                        .disabled(model.refreshing || model.roomID == nil)
                }
                if let next = model.nextUpcomingStage {
                    Label("下一场 \(next.label) · \(next.formattedStartTime)", systemImage: "calendar.badge.clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

        case .standbyWatch:
            HStack(spacing: 8) {
                Button("继续后台挂宝") { model.startGuard() }
                    .dashboardActionButton()
                    .disabled(model.roomID == nil)
            }

        case let .claimAllPrimary(count, claiming):
            HStack(spacing: 8) {
                Button(claiming ? "领奖中…" : "领奖 (\(count))") {
                    model.claimNow()
                }
                .dashboardActionButton(prominent: true, tint: .orange)
                .disabled(claiming || model.roomID == nil)
            }

        case .signIn, .relogin:
            HStack(spacing: 8) {
                Button(state.primary == .signIn ? "前往主窗口登录" : "前往主窗口重新登录") {
                    model.setMainWindowVisible(true)
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "workspace")
                }
                .dashboardActionButton(prominent: true, tint: state.primary == .signIn ? .accentColor : .orange)
            }

        case .stopGuard, .startGuard:
            HStack(spacing: 8) {
                if case .stopGuard = state.primary {
                    Button("停止挂宝") { model.stopGuard(userInitiated: true) }
                        .dashboardActionButton(prominent: true, tint: .red)
                } else if case let .startGuard(remaining) = state.primary {
                    let waitsForLive = state.roomIsOffline
                    let title: String = waitsForLive
                        ? (remaining.map { "等开播 · 其余 \($0) 个" } ?? "等待开播")
                        : (remaining.map { "挂其余 \($0) 个账号" } ?? "开始挂宝")
                    Button(title) { model.startGuard() }
                        .dashboardActionButton(prominent: true, tint: waitsForLive ? .indigo : .green)
                        .disabled(model.roomID == nil)
                }

                if let claimCount = state.secondaryClaimCount {
                    Button(state.isClaimingSecondary ? "领奖中…" : "领奖 (\(claimCount))") {
                        model.claimNow()
                    }
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .disabled(state.isClaimingSecondary || model.roomID == nil)
                }
            }
        }
    }
}

/// Observes the hosting `NSWindow` lifecycle so closing the singleton `Window` scene unmounts the heavy view graph.
private struct WindowVisibilityObserver: NSViewRepresentable {
    let onVisibilityChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onVisibilityChange = onVisibilityChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onVisibilityChange = onVisibilityChange
    }

    final class ObserverView: NSView {
        private final class TokenBox: @unchecked Sendable {
            private let lock = NSLock()
            private var tokens: [NSObjectProtocol] = []

            func replace(with next: [NSObjectProtocol]) {
                let previous = lock.withLock {
                    let old = tokens
                    tokens = next
                    return old
                }
                let center = NotificationCenter.default
                for token in previous {
                    center.removeObserver(token)
                }
            }

            func clear() {
                replace(with: [])
            }
        }

        var onVisibilityChange: (@MainActor (Bool) -> Void)?
        private weak var observedWindow: NSWindow?
        private let tokenBox = TokenBox()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach(to: window)
        }

        private func attach(to newWindow: NSWindow?) {
            if observedWindow === newWindow { return }
            tokenBox.clear()
            observedWindow = newWindow
            guard let win = newWindow else { return }

            let center = NotificationCenter.default
            let reportVisible: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let current = self.observedWindow, current.isVisible else { return }
                    self.onVisibilityChange?(true)
                }
            }
            let reportClosed: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.onVisibilityChange?(false)
                }
            }
            let reportOcclusion: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let current = self.observedWindow else { return }
                    if current.isVisible && current.occlusionState.contains(.visible) {
                        self.onVisibilityChange?(true)
                    }
                }
            }

            tokenBox.replace(with: [
                center.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main, using: reportClosed),
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main, using: reportVisible),
                center.addObserver(forName: NSWindow.didBecomeMainNotification, object: win, queue: .main, using: reportVisible),
                center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: win, queue: .main, using: reportVisible),
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main, using: reportOcclusion),
            ])
            if win.isVisible {
                onVisibilityChange?(true)
            }
        }

        deinit {
            tokenBox.clear()
        }
    }
}

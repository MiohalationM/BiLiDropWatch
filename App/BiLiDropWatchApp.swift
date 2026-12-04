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
                Image(systemName: model.guarding ? "sparkles" : "gift")
                if let text = model.menuBarStatusText {
                    Text(text)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct WorkspaceRootView: View {
    @Bindable var model: Workspace
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            AtmosphericCanvasView(
                isGuarding: model.guarding,
                hasClaimable: model.hasClaimableRewards
            )

            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("挂宝运行中")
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

                Menu {
                    Button("使用说明") { model.helpSheetPresented = true }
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

    private func tabTitle(for page: SectionPage) -> String {
        switch page {
        case .activity:
            model.claimableCount > 0 ? "挂宝 (\(model.claimableCount))" : "挂宝"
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
        let stats = model.overallWatchProgress
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.roomInfo?.title.isEmpty == false ? model.roomInfo!.title : AppMetadata.appName)
                        .font(.headline)
                        .lineLimit(1)
                    if let info = model.roomInfo, info.roomID > 0 {
                        Text("\(info.isLive ? "直播中" : "未开播") · 房间 \(info.roomID)")
                            .font(.caption)
                            .foregroundStyle(info.isLive ? .green : .secondary)
                    } else {
                        Text(model.guarding ? "正在后台挂宝" : "尚未开始挂宝")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.guarding {
                    Text("运行中")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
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
                            Text("已领完").foregroundStyle(.green)
                        }
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            }

            if model.guarding, !model.telemetry.summaryText.isEmpty {
                Text(model.telemetry.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Divider()

            menuBarActionRow(state: model.heroActionState)

            HStack {
                Button("打开主窗口") {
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
    }

    @ViewBuilder
    private func menuBarActionRow(state: GuardActionPresentation) -> some View {
        switch state.primary {
        case .completedResting:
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

        case .standbyWatch:
            HStack(spacing: 8) {
                Button("继续挂机守候") { model.startGuard() }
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
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "workspace")
                }
                .dashboardActionButton(prominent: true, tint: state.primary == .signIn ? .accentColor : .orange)
            }

        case .stopGuard, .startGuard:
            HStack(spacing: 8) {
                if case .stopGuard = state.primary {
                    Button("停止挂宝") { model.stopGuard() }
                        .dashboardActionButton(prominent: true, tint: .red)
                } else if case let .startGuard(remaining) = state.primary {
                    let title = remaining.map { "挂其余 \($0) 个账号" } ?? "开始挂宝"
                    Button(title) { model.startGuard() }
                        .dashboardActionButton(prominent: true, tint: .green)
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

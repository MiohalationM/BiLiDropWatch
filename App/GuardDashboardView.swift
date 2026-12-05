import AppKit
import DropsCore
import SwiftUI

struct GuardDashboardView: View {
    @Bindable var model: Workspace
    @Environment(\.colorScheme) private var scheme
    @State private var channelDetailsPresented = false
    @State private var manualActivitySheetPresented = false
    @State private var roomPopoverPresented = false
    @State private var customThreadsPopoverPresented = false
    @State private var accountsPopoverPresented = false
    @State private var roomDraft = ""
    @State private var threadsText = ""

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                dualColumnStage
                rewardsCard
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .onAppear {
            roomDraft = model.roomInput
            threadsText = String(model.watchThreads)
        }
        .onChange(of: model.roomInput) { _, newValue in
            if !roomPopoverPresented { roomDraft = newValue }
        }
        .onChange(of: model.watchThreads) { _, newValue in
            if !customThreadsPopoverPresented { threadsText = String(newValue) }
        }
        .sheet(isPresented: $channelDetailsPresented) {
            ChannelStatusSheet(model: model)
        }
        .sheet(isPresented: $manualActivitySheetPresented) {
            ManualActivitySheet(model: model)
        }
    }

    // MARK: - 1. Hero Session (Visual Center) + Dual-State Console

    private var displayedRoomID: String? {
        if let info = model.roomInfo, info.roomID > 0 {
            return String(info.roomID)
        }
        return model.roomID
    }

    private var dualColumnStage: some View {
        EqualHeightTwoColumnLayout(rightWidth: 340, spacing: 16) {
            heroSessionCard
            rightStageCard(compact: false)
        }
    }

    private var heroSessionCard: some View {
        let stats = model.overallWatchProgress
        let focused = model.currentFocusedGroup
        let anyDegraded = model.selectedAccountTaskMonitorDegraded
        let actionState = model.heroActionState

        return VStack(alignment: .leading, spacing: 16) {
            // Top room identity band
            HStack(alignment: .center, spacing: 14) {
                roomThumbnail

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(roomTitle)
                            .font(.headline.bold())
                            .lineLimit(1)
                        liveBadge
                    }

                    HStack(spacing: 10) {
                        roomSwitchButton

                        if let anchor = model.roomInfo?.anchor, !anchor.isEmpty {
                            HStack(spacing: 5) {
                                anchorAvatar
                                Text(anchor)
                                    .lineLimit(1)
                            }
                        }
                        if let online = model.roomInfo?.online, online > 0 {
                            Label(formattedOnline(online), systemImage: "flame")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if let room = model.roomInfo, room.isLive, let startedAt = room.liveStartedAt {
                        TimelineView(.periodic(from: startedAt, by: 60)) { context in
                            let minutes = Int(max(0, context.date.timeIntervalSince(startedAt)) / 60)
                            Label("已开播 \(minutes) 分钟", systemImage: "clock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    if let group = focused, !group.groupLabel.isEmpty {
                        Text(group.groupLabel)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    Menu {
                        if actionState.showForceStartMenuAction {
                            Button("强制开始挂宝（本次不自动停止）") {
                                model.startGuard(ignoreAutoStopForSession: true)
                            }
                            .disabled(model.roomID == nil)
                            Divider()
                        }
                        if !model.guarding {
                            Button("切换直播间…") {
                                roomDraft = model.roomInput
                                roomPopoverPresented = true
                            }
                            Divider()
                        }
                        if let url = model.roomURL {
                            Button("在浏览器打开直播间") { NSWorkspace.shared.open(url) }
                        }
                        Button("打开内置播放器") { model.openPlayerSheet() }
                            .disabled(model.account == nil || model.roomID == nil)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("直播间更多操作")
                }
            }

            Divider().opacity(0.3)

            // Middle visual-center progress hero
            HStack(alignment: .center, spacing: 20) {
                WatchProgressRing(stats: stats)

                VStack(alignment: .leading, spacing: 6) {
                    HeroRunningEyebrowView(
                        telemetry: model.telemetry,
                        isGuarding: model.guarding,
                        networkOffline: model.uiNetworkOffline,
                        stats: stats
                    )
                    Text(progressHeadline(stats: stats))
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(progressSubtitle(stats: stats))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .monospacedDigit()
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)

            if model.participatingAccounts.count > 1 {
                participatingAccountsStrip
            }

            let expiredAccountCount = max(model.telemetry.expiredAccountCount, model.multiAccountSummary.expiredCount)
            if expiredAccountCount > 0 {
                expiredAccountsBanner(expiredCount: expiredAccountCount)
            }

            if model.anyParticipatingMissingClaimPermission {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.shield")
                        .foregroundStyle(.orange)
                    Text("部分参与账号缺少领奖权限，建议在「账号」页重新扫码。")
                        .font(.callout)
                    Spacer()
                    Button("前往账号") { model.page = .accounts }
                        .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            }

            if anyDegraded {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text("活动进度接口暂不可用，后台挂宝仍在继续。")
                        .font(.callout)
                    Spacer()
                    if model.activityURL != nil {
                        Button("打开活动页") { model.openActivity() }
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            }

            Spacer(minLength: 4)

            // Bottom state-driven focal CTA / completion bar
            heroActionBar(state: actionState)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 20, elevation: .hero, accentTint: heroAccentColor(stats: stats))
    }

    private func heroAccentColor(stats: OverallWatchProgress) -> Color {
        if model.uiNetworkOffline { return .orange }
        if model.uiIsWaitingForLive && !stats.allClaimed && stats.claimableCount == 0 { return .indigo }
        if model.guarding || stats.allClaimed || stats.allCompleted { return .green }
        if stats.claimableCount > 0 { return .orange }
        return .accentColor
    }

    private var isSelectedAccountExpired: Bool {
        guard let uid = model.selectedID else { return false }
        if model.accountsNeedingLogin.contains(uid) { return true }
        return model.participatingAccountInputs.first { $0.accountID == uid }?.loginExpired == true
    }

    private func expiredAccountsBanner(expiredCount: Int) -> some View {
        let participatingCount = model.participatingAccounts.count
        let selectedExpired = isSelectedAccountExpired
        let partial = expiredCount < participatingCount
        let recoveryHint = model.guarding ? "重新登录后会自动接回当前挂宝" : "重新登录后即可继续挂宝"
        let text: String = {
            if selectedExpired && partial {
                return "当前查看的账号登录已过期，其余账号不受影响；\(recoveryHint)。"
            }
            if selectedExpired {
                return "当前账号登录已过期，\(recoveryHint)。"
            }
            if partial {
                return "有 \(expiredCount) 个参与账号登录已过期，其余账号不受影响，可在「账号」页重新登录。"
            }
            return "有 \(expiredCount) 个参与账号登录已过期，请前往「账号」页重新登录。"
        }()

        return HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .foregroundStyle(.red)
            Text(text)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            if selectedExpired, partial || model.guarding, let uid = model.selectedID {
                Button("重新登录") { model.beginLogin(replacing: uid) }
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .controlSize(.small)
            }
            Button("前往账号") { model.page = .accounts }
                .controlSize(.small)
        }
        .padding(10)
        .background(Color.red.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func heroActionBar(state: GuardActionPresentation) -> some View {
        switch state.primary {
        case .completedResting:
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                    Text(completedStatusBarText)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if model.nextUpcomingStage != nil {
                        nextStageAutoStartPill
                    }
                    Button(model.refreshing ? "刷新中…" : "刷新", action: model.refresh)
                        .dashboardActionButton()
                        .controlSize(.small)
                        .disabled(model.refreshing || model.roomID == nil)
                    if model.activityURL != nil {
                        Button("活动页", action: model.openActivity)
                            .dashboardActionButton()
                            .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Color.green.opacity(scheme == .dark ? 0.12 : 0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.75)
            }

        case .standbyWatch:
            HStack(spacing: 12) {
                Button {
                    model.startGuard()
                } label: {
                    Label("继续后台挂宝", systemImage: "moon.stars.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .dashboardActionButton(prominent: false)
                .disabled(model.roomID == nil)
                .frame(maxWidth: .infinity)

                if model.activityURL != nil {
                    Button(action: model.openActivity) {
                        Label("活动页", systemImage: "safari")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .dashboardActionButton()
                    .frame(width: 132)
                }
            }

        case let .claimAllPrimary(count, claiming):
            HStack(spacing: 12) {
                Button {
                    model.claimNow()
                } label: {
                    Label(
                        claiming ? "领奖中…" : "领取全部奖励 (\(count))",
                        systemImage: "gift.fill"
                    )
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                }
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .dashboardActionButton(prominent: true, tint: .orange)
                .disabled(claiming || model.roomID == nil)
                .frame(maxWidth: .infinity)

                if model.activityURL != nil {
                    Button(action: model.openActivity) {
                        Label("活动页", systemImage: "safari")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .dashboardActionButton()
                    .frame(width: 120)
                }
            }

        case .signIn:
            Button {
                model.beginLogin()
            } label: {
                Label("扫码登录 B 站账号", systemImage: "qrcode")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .dashboardActionButton(prominent: true, tint: .accentColor)
            .frame(maxWidth: .infinity)

        case .relogin:
            Button {
                if let uid = model.selectedID {
                    model.beginLogin(replacing: uid)
                }
            } label: {
                Label("重新登录账号", systemImage: "arrow.triangle.2.circlepath")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
            }
            .controlSize(.large)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .dashboardActionButton(prominent: true, tint: .orange)
            .frame(maxWidth: .infinity)

        case .stopGuard, .startGuard:
            HStack(spacing: 12) {
                if case .stopGuard = state.primary {
                    Button {
                        model.stopGuard()
                    } label: {
                        Label("停止挂宝", systemImage: "stop.fill")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .dashboardActionButton(prominent: true, tint: .red)
                    .frame(maxWidth: .infinity)
                } else if case let .startGuard(remainingAccounts) = state.primary {
                    let waitsForLive = state.roomIsOffline
                    let startTitle: String = waitsForLive
                        ? (remainingAccounts.map { "等待开播 · 其余 \($0) 个账号" } ?? "等待开播")
                        : (remainingAccounts.map { "继续挂其余 \($0) 个账号" } ?? "开始挂宝")
                    Button {
                        model.startGuard()
                    } label: {
                        Label(startTitle, systemImage: waitsForLive ? "moon.stars.fill" : "play.fill")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .dashboardActionButton(prominent: true, tint: waitsForLive ? .indigo : .green)
                    .disabled(model.roomID == nil)
                    .frame(maxWidth: .infinity)
                    .help(waitsForLive
                        ? "直播间尚未开播，点击后将在后台等待，开播即自动开始挂宝"
                        : "开始后台挂宝")
                }

                if let claimCount = state.secondaryClaimCount {
                    let title = state.isClaimingSecondary ? "领奖中…" : "领取全部 (\(claimCount))"
                    Button {
                        model.claimNow()
                    } label: {
                        Label(title, systemImage: "gift.fill")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .disabled(state.isClaimingSecondary || model.roomID == nil)
                    .frame(width: 168)
                }
            }
        }
    }

    private var nextStageAutoStartPill: some View {
        let isOn = model.autoStartNextStage
        return Button {
            model.autoStartNextStage.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "alarm.fill" : "alarm")
                    .font(.caption2.weight(.semibold))
                Text("下场自动开始")
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                isOn ? Color.green.opacity(scheme == .dark ? 0.22 : 0.16) : Color.primary.opacity(0.06),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    isOn ? Color.green.opacity(0.45) : Color.primary.opacity(0.09),
                    lineWidth: 0.75
                )
            }
            .foregroundStyle(isOn ? Color.green : Color.secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isOn
            ? "已开启：下一场开放时自动刷新并开始挂宝（未开播则自动等待开播）"
            : "开启后，下一场开放时自动刷新并开始挂宝")
        .accessibilityLabel("下场自动开始")
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }

    private var completedStatusBarText: String {
        if let next = model.nextUpcomingStage {
            return "下一场 \(next.label) · \(next.formattedStartTime) 开放"
        }
        return "当前场次奖励已全部领完"
    }

    @ViewBuilder
    private var roomSwitchButton: some View {
        let idLabel = displayedRoomID ?? model.roomInput
        Button {
            roomDraft = model.roomInput
            roomPopoverPresented = true
        } label: {
            HStack(spacing: 4) {
                Text("房间 \(idLabel)")
                    .monospacedDigit()
                if !model.guarding {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(model.guarding ? 0.04 : 0.07), in: Capsule())
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(model.guarding)
        .help(model.guarding ? "停止挂宝后可切换直播间" : "点击切换直播间")
        .popover(isPresented: $roomPopoverPresented, arrowEdge: .bottom) {
            RoomSwitcherPopover(
                model: model,
                roomDraft: $roomDraft,
                isPresented: $roomPopoverPresented
            )
        }
    }

    private var roomThumbnail: some View {
        Group {
            if let coverURL = model.roomInfo?.coverURL {
                AsyncImage(url: coverURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        coverPlaceholder
                    }
                }
            } else {
                coverPlaceholder
            }
        }
        .frame(width: 80, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var anchorAvatar: some View {
        if let faceURL = model.roomInfo?.anchorFaceURL {
            AsyncImage(url: faceURL) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(width: 14, height: 14)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "person")
                        .font(.caption2)
                }
            }
        } else {
            Image(systemName: "person")
                .font(.caption2)
        }
    }

    private var coverPlaceholder: some View {
        LinearGradient(
            colors: [Color.cyan.opacity(0.32), Color.indigo.opacity(0.38)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "tv")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    private func rightStageCard(compact: Bool) -> some View {
        Group {
            if model.guarding {
                LiveTelemetryCardContent(
                    model: model,
                    telemetry: model.telemetry,
                    compact: compact,
                    onOpenDetails: { channelDetailsPresented = true }
                )
            } else {
                idleConfigCard
            }
        }
        .padding(compact ? 16 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 20)
    }

    private var idleConfigCard: some View {
        let presets = [10, 50, 100, 200]
        let isCustomPreset = !presets.contains(model.watchThreads)
        let isCompleted = model.heroActionState.showsCompletedBadge
        let routePresentation = model.idleRoutePresentation

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("挂宝设置")
                    .font(.headline)
                Spacer()
                Text(isCompleted ? "已完成" : "未运行")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        isCompleted ? Color.green.opacity(0.14) : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
                    .foregroundStyle(isCompleted ? Color.green : Color.secondary)
            }

            Divider().opacity(0.3)

            // Concurrency Hero block
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(routePresentation.title)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        threadsText = String(model.watchThreads)
                        customThreadsPopoverPresented = true
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(routePresentation.valueText)
                                .font(.title2.bold().monospacedDigit())
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 2)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("点击自定义每号并发路数（1–\(WatchOptions.maxWatchThreads)）")
                }

                if let breakdownText = routePresentation.breakdownText {
                    HStack(spacing: 5) {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                        Text(breakdownText)
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    ForEach(presets, id: \.self) { preset in
                        let isSelected = model.watchThreads == preset
                        Button("\(preset)") {
                            model.watchThreads = preset
                            threadsText = String(preset)
                        }
                        .font(.caption.weight(isSelected ? .semibold : .regular).monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(
                                isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07),
                                lineWidth: 0.75
                            )
                        }
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .buttonStyle(.plain)
                    }

                    Button("自定义") {
                        threadsText = String(model.watchThreads)
                        customThreadsPopoverPresented = true
                    }
                    .font(.caption.weight(isCustomPreset ? .semibold : .regular))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        isCustomPreset ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            isCustomPreset ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07),
                            lineWidth: 0.75
                        )
                    }
                    .foregroundStyle(isCustomPreset ? Color.accentColor : Color.secondary)
                    .buttonStyle(.plain)
                    .popover(isPresented: $customThreadsPopoverPresented, arrowEdge: .bottom) {
                        CustomThreadsPopover(
                            model: model,
                            threadsText: $threadsText,
                            isPresented: $customThreadsPopoverPresented
                        )
                    }
                }

                if let warning = routePresentation.highConcurrencyWarning {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .insetWell(cornerRadius: 13)

            strategyPillsRow

            Spacer(minLength: 0)

            Divider().opacity(0.3)

            HStack(spacing: 8) {
                Text("参与账号：\(model.participatingAccountsSummary)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if model.accounts.count > 1 {
                    Button("选择") { accountsPopoverPresented = true }
                        .controlSize(.small)
                        .popover(isPresented: $accountsPopoverPresented, arrowEdge: .top) {
                            AccountsPickerPopover(
                                model: model,
                                isPresented: $accountsPopoverPresented
                            )
                        }
                } else {
                    Button("管理") { model.page = .accounts }
                        .controlSize(.small)
                }
            }
        }
    }

    private var strategyPillsRow: some View {
        StrategyControlsView(model: model)
    }

    private var roomTitle: String {
        if let title = model.roomInfo?.title, !title.isEmpty { return title }
        if let id = displayedRoomID { return "直播间 \(id)" }
        return "B 站直播掉宝"
    }

    private func formattedOnline(_ online: Int) -> String {
        if online >= 10_000 {
            return String(format: "%.1f万", Double(online) / 10_000.0)
        }
        return "\(online)"
    }

    @ViewBuilder
    private var liveBadge: some View {
        if let info = model.roomInfo, info.roomID > 0 {
            HStack(spacing: 5) {
                Circle()
                    .fill(info.isLive ? Color.green : Color.secondary)
                    .frame(width: 6, height: 6)
                Text(info.isLive ? "直播中" : "未开播")
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background((info.isLive ? Color.green : Color.secondary).opacity(0.15), in: Capsule())
            .foregroundStyle(info.isLive ? Color.green : Color.secondary)
        } else if model.roomID == nil {
            Text("房间号无效")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.15), in: Capsule())
                .foregroundStyle(Color.orange)
        }
    }

    private var participatingAccountsStrip: some View {
        let inputs = model.participatingAccountInputs
        return VStack(alignment: .leading, spacing: 6) {
            Text("参与账号进度（点击切换查看）")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            StageTabFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(inputs) { input in
                    let isSelected = model.selectedID == input.accountID
                    let statusText = model.accountQuickSummary(for: input.accountID)
                    let dotColor = participatingChipColor(for: input)

                    Button {
                        model.selectedID = input.accountID
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6, height: 6)
                            Text(input.accountName)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            Text(statusText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(
                                isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07),
                                lineWidth: 0.75
                            )
                        }
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help("切换查看 \(input.accountName) 的奖励与进度（\(statusText)）· 右键更多操作")
                    .accessibilityLabel("\(input.accountName)，\(statusText)")
                    .contextMenu { participatingChipMenu(for: input) }
                }
            }
        }
    }

    @ViewBuilder
    private func participatingChipMenu(for input: AccountProgressInput) -> some View {
        let uid = input.accountID
        let needsLogin = input.loginExpired || input.needsLogin
        let claiming = model.isAccountClaiming(uid)

        Button("切换查看") { model.selectedID = uid }
            .disabled(model.selectedID == uid)

        if !needsLogin, input.claimableCount > 0 || input.synced {
            Button(claiming ? "领奖中…" : (input.claimableCount > 0 ? "仅领该号奖励（\(input.claimableCount)）" : "仅领该号奖励")) {
                model.claimAccountNow(uid)
            }
            .disabled(claiming || model.roomID == nil)
        }

        if model.guarding {
            Divider()
            if model.isAccountActivelyGuarding(uid) {
                Button("停止该号挂宝") { model.stopGuardingAccount(uid) }
            } else if !needsLogin {
                Button("加入当前挂宝") { model.joinGuardingAccount(uid) }
            }
        }

        if needsLogin {
            Divider()
            Button("重新登录") { model.beginLogin(replacing: uid) }
        }
    }

    private func participatingChipColor(for input: AccountProgressInput) -> Color {
        if input.loginExpired || input.needsLogin { return .red }
        if input.completedAutoStopped || (input.synced && input.isSyncFreshForCurrentDay && input.allClaimed) {
            return .green
        }
        if input.claimableCount > 0 { return .orange }
        if model.guarding && input.running { return .teal }
        return .secondary
    }

    private func progressHeadline(stats: OverallWatchProgress) -> String {
        if model.accounts.isEmpty { return "请先登录 B 站账号" }
        let summary = model.multiAccountSummary
        if stats.allClaimed {
            if model.guarding && summary.unfinishedCount > 0 {
                return "当前账号已领完 · 其余 \(summary.unfinishedCount) 个账号挂宝中"
            }
            if !model.guarding && summary.unfinishedCount > 0 && model.participatingAccounts.count > 1 {
                return "当前账号已领完 · 另有 \(summary.unfinishedCount) 个账号待完成"
            }
            return "当前场次奖励已全部领完"
        }
        if stats.claimableCount > 0 { return "有 \(stats.claimableCount) 个奖励可领取" }
        if model.guarding && model.uiNetworkOffline { return "网络已断开，等待恢复…" }
        if model.uiIsWaitingForLive { return "等待直播间开播…" }
        if stats.allCompleted { return "观看时长已全部达标" }
        if stats.target > 0 && !stats.hasConfirmedProgress { return "观看进度待同步" }
        if let remaining = stats.remaining, remaining > 0 {
            return "还差 \(ActivityParser.formatMinutes(remaining)) 分钟解锁下一档"
        }
        if model.guarding { return "正在累计观看时长…" }
        if model.refreshing { return "正在同步活动进度…" }
        return "准备就绪，点击「开始挂宝」"
    }

    private func progressSubtitle(stats: OverallWatchProgress) -> String {
        if model.accounts.isEmpty { return "支持扫码登录或手动导入 Cookie" }
        let summary = model.multiAccountSummary
        let expiredCount = max(model.telemetry.expiredAccountCount, summary.expiredCount)
        var pieces: [String] = []

        // Standby / offline states replace the progress breakdown with calm, actionable context.
        if model.guarding, !stats.allClaimed, stats.claimableCount == 0 {
            if model.uiNetworkOffline {
                pieces.append("恢复联网后自动重连")
                if stats.target > 0, stats.hasConfirmedProgress {
                    pieces.append("已确认 \(ActivityParser.formatMinutes(stats.current)) / \(ActivityParser.formatMinutes(stats.target)) 分钟")
                }
                if expiredCount > 0 { pieces.append("\(expiredCount) 个账号登录已过期") }
                return pieces.joined(separator: " · ")
            }
            if model.telemetry.isWaitingForLive {
                pieces.append(model.uiStandbyReadySummary + "待命")
                pieces.append(model.uiLastRoomCheckText)
                if expiredCount > 0 { pieces.append("\(expiredCount) 个账号登录已过期") }
                return pieces.joined(separator: " · ")
            }
        }

        if stats.totalCount > 0 && (stats.hasConfirmedProgress || stats.allClaimed) {
            pieces.append("已领 \(stats.receivedCount) / \(stats.totalCount) 项奖励")
        }
        if stats.target > 0 {
            if !stats.hasConfirmedProgress {
                pieces.append("本场目标 \(ActivityParser.formatMinutes(stats.target)) 分钟")
            } else if stats.allCompleted || stats.allClaimed {
                pieces.append("累计 \(ActivityParser.formatMinutes(stats.current)) 分钟")
            } else {
                pieces.append("已确认 \(ActivityParser.formatMinutes(stats.current)) / \(ActivityParser.formatMinutes(stats.target)) 分钟")
            }
        }
        if stats.allClaimed, model.guarding, summary.unfinishedCount > 0, let bottleneck = summary.bottleneckAccount {
            if bottleneck.hasConfirmedProgress, bottleneck.targetMinutes > 0 {
                pieces.append("其余账号进度 \(ActivityParser.formatMinutes(bottleneck.currentMinutes))/\(ActivityParser.formatMinutes(bottleneck.targetMinutes)) 分钟")
            }
        } else if stats.allClaimed, case let .startGuard(remaining?) = model.heroActionState.primary {
            pieces.append("另有 \(remaining) 个参与账号待完成")
        } else if stats.allClaimed, model.heroActionState.primary != .completedResting, let next = model.nextUpcomingStage {
            pieces.append("下一场 \(next.label) · \(next.formattedStartTime)")
        }
        if model.guarding {
            if let eta = model.selectedAccountETA {
                pieces.append(eta.summaryText)
            } else if stats.allClaimed, summary.unfinishedCount > 0, let eta = model.overallSessionETA {
                pieces.append("其余账号" + eta.summaryText)
            }
        } else {
            if let lastSession = model.currentRoomLastSessionSummary {
                pieces.append(lastSession.completedAllRewards
                    ? lastSession.formattedSentenceText
                    : String(format: "上轮平均约 %.1fx", lastSession.averageRate))
            }
            if model.uiNetworkOffline {
                pieces.append("网络已断开")
            }
        }
        if expiredCount > 0 {
            pieces.append("\(expiredCount) 个账号登录已过期")
        }
        if pieces.isEmpty {
            pieces.append("关闭窗口后仍可在菜单栏后台运行")
        }
        return pieces.joined(separator: " · ")
    }

    // MARK: - 2. Stage-Filtered Rewards List

    private var rewardsCard: some View {
        let stages = model.rewardStageGroups
        let activeStage = model.activeSelectedStageGroup
        let tasks = model.displayedTasks
        let focused = model.currentFocusedGroup
        let selectedAccountHasClaimableRewards = (model.selectedAccountSync?.claimableCount ?? 0) > 0

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("掉宝奖励")
                        .font(.headline)
                    if let date = model.currentLastSync {
                        Text("\(date.formatted(date: .omitted, time: .shortened)) 更新")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Button("刷新", action: model.refresh)
                        .dashboardActionButton()
                        .controlSize(.small)
                        .disabled(model.refreshing || model.roomID == nil)
                    Button("重新识别", action: model.rediscover)
                        .dashboardActionButton()
                        .controlSize(.small)
                        .disabled(model.roomID == nil)
                    Button(selectedAccountHasClaimableRewards ? "前往领取" : "活动页", action: model.openActivity)
                        .dashboardActionButton(
                            prominent: selectedAccountHasClaimableRewards,
                            tint: selectedAccountHasClaimableRewards ? .orange : nil
                        )
                        .controlSize(.small)
                        .disabled(model.activityURL == nil)

                    Menu {
                        if model.canSelectCurrentStage {
                            Picker("当前场次", selection: Binding(
                                get: { model.manualStageLabel },
                                set: { model.setCurrentStage($0) }
                            )) {
                                Text("自动判断").tag(String?.none)
                                ForEach(stages) { stage in
                                    Text(stage.label).tag(Optional(stage.label))
                                }
                            }
                            .disabled(model.guarding)
                            Divider()
                        }
                        Button("手动指定活动页或任务 ID…") {
                            manualActivitySheetPresented = true
                        }
                        .disabled(model.guarding)
                        .help("停止挂宝后可修改活动或任务 ID")
                        Divider()
                        Toggle("系统通知（总开关）", isOn: Binding(
                            get: { model.notificationPrefs.enabled },
                            set: { model.setLocalNotificationsEnabled($0) }
                        ))
                        .help("细分通知类别可在工具栏铃铛中设置")
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("更多活动与通知选项")
                }
            }

            if let issue = model.message, !issue.isEmpty {
                Label(issue, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if stages.count > 1, let activeStage {
                HStack(alignment: .center, spacing: 12) {
                    StageTabFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(stages) { stage in
                            stageTabPill(stage: stage, isSelected: stage.label == activeStage.label)
                        }
                    }

                    Spacer(minLength: 8)

                    Text(stageSummaryText(for: activeStage))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(activeStage.allReceived ? Color.green : Color.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else if let focused, !focused.headerText.isEmpty {
                Text(focused.headerText)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(focused.allReceived ? Color.green : Color.secondary)
            }

            Divider().opacity(0.3)

            if tasks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(emptyRewardsText)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        if model.roomID != Bilibili.defaultRoom && !model.guarding {
                            Button("恢复默认房间（\(Bilibili.defaultRoom)）") {
                                roomDraft = Bilibili.defaultRoom
                                model.selectRoom(Bilibili.defaultRoom)
                            }
                            .dashboardActionButton(prominent: true, tint: .accentColor)
                            .controlSize(.small)
                        }
                        if model.account != nil && !model.refreshing && !model.guarding {
                            Button("手动指定活动页链接或任务 ID…") { manualActivitySheetPresented = true }
                                .buttonStyle(.link)
                                .font(.callout)
                        }
                    }
                }
                .padding(.vertical, 8)
            } else {
                EagerAdaptiveGridLayout(minColumnWidth: 268, spacing: 10) {
                    ForEach(tasks) { node in
                        LootRewardTile(
                            node: node,
                            isClaiming: model.isSelectedAccountClaiming,
                            onClaim: { model.claimSingleReward(node) }
                        )
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .bentoCard(cornerRadius: 20)
    }

    private func stageTabPill(stage: TaskStageGroup, isSelected: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                model.selectedRewardStage = stage.isFocused ? nil : stage.label
            }
        } label: {
            HStack(spacing: 5) {
                if stage.isFocused {
                    Circle()
                        .fill(stage.allReceived ? Color.green : (stage.claimableCount > 0 ? Color.orange : Color.accentColor))
                        .frame(width: 6, height: 6)
                }
                Text(stage.label)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                if stage.claimableCount > 0 {
                    Text("\(stage.claimableCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.22), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07),
                    lineWidth: 0.75
                )
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func stageSummaryText(for stage: TaskStageGroup) -> String {
        let prefix = stage.isFocused ? "当前场次" : stage.label
        if stage.allReceived {
            return "\(prefix) · 已领 \(stage.receivedCount) / \(stage.nodes.count) 项"
        }
        if stage.claimableCount > 0 {
            return "\(prefix) · \(stage.claimableCount) 项可领 · 共 \(stage.nodes.count) 项"
        }
        return "\(prefix) · \(stage.nodes.count) 项奖励"
    }

    private var emptyRewardsText: String {
        if model.accounts.isEmpty { return "登录 B 站账号后，这里会显示当前直播间的掉宝奖励与进度。" }
        if model.refreshing { return "正在同步 B 站奖励进度…" }
        return "暂未获取到活动奖励信息，可检查房间号、点击「重新识别」或手动指定活动页。"
    }
}

private struct WatchProgressRing: View {
    let stats: OverallWatchProgress

    private var ratio: Double {
        if stats.allClaimed || stats.allCompleted { return 1.0 }
        guard stats.target > 0 else { return 0 }
        return min(max(stats.current / stats.target, 0), 1.0)
    }

    private var ringTint: Color {
        if stats.allClaimed || stats.allCompleted { return .green }
        if stats.claimableCount > 0 { return .orange }
        return .cyan
    }

    private var gradient: AngularGradient {
        if stats.allClaimed || stats.allCompleted {
            return AngularGradient(colors: [.green, .mint, .green], center: .center)
        }
        if stats.claimableCount > 0 {
            return AngularGradient(colors: [.orange, .yellow, .orange], center: .center)
        }
        return AngularGradient(colors: [.cyan, .blue, .indigo, .cyan], center: .center)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(ringTint.opacity(0.08))
                .padding(5)
            Circle()
                .stroke(Color.primary.opacity(0.085), lineWidth: 11)
            Circle()
                .trim(from: 0, to: ratio)
                .stroke(gradient, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: ringTint.opacity(0.28), radius: 5, x: 0, y: 1)
                .animation(.easeOut(duration: 0.3), value: ratio)

            VStack(spacing: 1) {
                if stats.allClaimed || stats.allCompleted {
                    Image(systemName: "checkmark")
                        .font(.title2.bold())
                        .foregroundStyle(.green)
                } else {
                    Text(stats.hasConfirmedProgress || stats.target == 0 ? ActivityParser.formatMinutes(stats.current) : "—")
                        .font(.title2.bold().monospacedDigit())
                    if stats.target > 0 {
                        Text("/ \(ActivityParser.formatMinutes(stats.target))m")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("分钟")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(width: 104, height: 104)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stats.hasConfirmedProgress
            ? "挂宝累计进度 \(ActivityParser.formatMinutes(stats.current)) / \(ActivityParser.formatMinutes(stats.target)) 分钟"
            : "挂宝进度待同步")
    }
}

private struct StrategyTogglePill: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                isOn
                    ? Color.accentColor.opacity(scheme == .dark ? 0.18 : 0.14)
                    : (scheme == .dark ? Color.white.opacity(0.05) : Color(red: 0.953, green: 0.962, blue: 0.978)),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isOn
                            ? Color.accentColor.opacity(0.45)
                            : (scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)),
                        lineWidth: isOn ? 1 : 0.75
                    )
            }
        }
        .buttonStyle(.plain)
    }
}

private struct TelemetryMetricTile: View {
    let label: String
    let value: String
    var detail: String? = nil
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .insetWell(cornerRadius: 12)
    }
}

private struct RoomSwitcherPopover: View {
    let model: Workspace
    @Binding var roomDraft: String
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("切换直播间")
                .font(.headline)

            HStack(spacing: 8) {
                TextField("房间号或直播间链接", text: $roomDraft)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .onSubmit(applyRoom)
                Button("切换", action: applyRoom)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(roomDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if model.roomID != Bilibili.defaultRoom {
                Button("恢复默认房间（\(Bilibili.defaultRoom)）") {
                    roomDraft = Bilibili.defaultRoom
                    model.selectRoom(Bilibili.defaultRoom)
                    isPresented = false
                }
                .controlSize(.small)
            }

            let rooms = model.sortedRecentRooms
            if !rooms.isEmpty {
                Divider()
                HStack {
                    Text("最近访问")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("每个直播间独立保存活动配置")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rooms) { item in
                        roomRow(item)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: rooms.map(\.id))
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func roomRow(_ item: RecentRoom) -> some View {
        let isCurrent = model.roomID == item.id
        let pinned = model.isRoomPinned(item.id)
        let hasCustom = model.hasCustomConfig(for: item.id)

        return HStack(spacing: 6) {
            Button {
                roomDraft = item.id
                model.selectRoom(item.id)
                isPresented = false
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title.isEmpty ? "房间 \(item.id)" : item.title)
                            .font(.callout)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text(item.id)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if hasCustom {
                                Text("自定义活动")
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.purple.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.purple)
                                    .help("该直播间已保存手动指定的活动页或任务 ID，切换回来时自动恢复")
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    if isCurrent {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                model.togglePinRoom(item.id)
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.caption)
                    .foregroundStyle(pinned ? Color.orange : Color.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(pinned ? "取消置顶" : "置顶该直播间")
            .accessibilityLabel(pinned ? "取消置顶" : "置顶")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 5)
        .background(
            isCurrent ? Color.accentColor.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
        )
    }

    private func applyRoom() {
        let trimmed = roomDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.selectRoom(trimmed)
        isPresented = false
    }
}

private struct CustomThreadsPopover: View {
    let model: Workspace
    @Binding var threadsText: String
    @Binding var isPresented: Bool

    var body: some View {
        let count = model.participatingAccounts.count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(count > 1 ? "自定义每号并发路数" : "自定义并发路数")
                    .font(.headline)
                Spacer()
                Text(count > 1 ? "1–\(WatchOptions.maxWatchThreads) 路/号" : "1–\(WatchOptions.maxWatchThreads) 路")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("输入路数", text: $threadsText)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .onSubmit(applyThreads)
                Text(count > 1 ? "路/号" : "路")
                    .foregroundStyle(.secondary)
                Button("应用", action: applyThreads)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }

            if let breakdown = model.idleRoutePresentation.breakdownText {
                Text("当前每号 \(model.watchThreads) 路 \(breakdown)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach([100, 300, 500, 1000], id: \.self) { count in
                    Button("\(count) 路") {
                        model.watchThreads = count
                        threadsText = String(count)
                        isPresented = false
                    }
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private func applyThreads() {
        let digits = threadsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(digits) {
            let clamped = min(max(parsed, 1), WatchOptions.maxWatchThreads)
            model.watchThreads = clamped
            threadsText = String(clamped)
        }
        isPresented = false
    }
}

private struct AccountsPickerPopover: View {
    let model: Workspace
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("参与挂宝账号")
                    .font(.headline)
                Spacer()
                if model.guarding {
                    Label("支持实时增减", systemImage: "bolt.horizontal.circle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("挂宝进行中勾选即可立即加入，取消勾选即停止该号，不影响其他账号")
                }
            }

            ForEach(model.accounts) { acc in
                HStack(spacing: 8) {
                    Toggle(acc.displayName, isOn: Binding(
                        get: { model.syncedAccounts.contains(acc.id) },
                        set: { model.setSync($0, for: acc.id) }
                    ))
                    .toggleStyle(.checkbox)
                    if model.isAccountActivelyGuarding(acc.id) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 5, height: 5)
                            .help("该账号正在挂宝")
                    }
                    Spacer(minLength: 8)
                    Text(model.accountQuickSummary(for: acc.id))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("前往账号页…") {
                    isPresented = false
                    model.page = .accounts
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 290)
    }
}

private struct LootRewardTile: View {
    let node: ActivityTaskNode
    let isClaiming: Bool
    let onClaim: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var isInProgress: Bool {
        !node.isReceived && !node.isClaimable && (node.current ?? 0) > 0
    }

    private var accentColor: Color {
        if node.isReceived { return .green }
        if node.isClaimable { return .orange }
        return .cyan
    }

    private var progressRatio: Double {
        if node.isReceived { return 1.0 }
        guard let current = node.current, let target = node.target, target > 0 else { return 0 }
        return min(max(current / target, 0), 1.0)
    }

    private var tileBackground: Color {
        if node.isClaimable {
            return Color.orange.opacity(scheme == .dark ? 0.16 : 0.10)
        }
        if isInProgress {
            return Color.accentColor.opacity(scheme == .dark ? 0.14 : 0.08)
        }
        if node.isReceived {
            return scheme == .dark ? Color.white.opacity(0.045) : Color(red: 0.955, green: 0.966, blue: 0.980)
        }
        return scheme == .dark ? Color.white.opacity(0.04) : Color(red: 0.958, green: 0.966, blue: 0.978)
    }

    private var tileBorder: Color {
        if node.isClaimable { return Color.orange.opacity(0.45) }
        if isInProgress { return Color.accentColor.opacity(0.32) }
        if node.isReceived {
            return scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.075)
        }
        return scheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.075)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                rewardIconTile

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.rewardDisplayTitle)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .help(node.rewardDisplayTitle)

                    Text(subtitleText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                trailingBadge
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                if progressRatio > 0 {
                    Rectangle()
                        .fill(progressFill)
                        .scaleEffect(x: progressRatio, y: 1, anchor: .leading)
                }
            }
            .clipShape(Capsule())
            .frame(height: 5)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tileBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(tileBorder, lineWidth: (node.isClaimable || isInProgress) ? 1 : 0.75)
        }
    }

    private var progressFill: AnyShapeStyle {
        if node.isReceived {
            return AnyShapeStyle(Color.green.opacity(0.48))
        }
        if node.isClaimable {
            return AnyShapeStyle(Color.orange)
        }
        return AnyShapeStyle(
            LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing)
        )
    }

    private var subtitleText: String {
        if node.isReceived {
            if let target = node.target, target > 0 {
                return "\(ActivityParser.formatMinutes(target)) 分钟 · 已达标"
            }
            return "已领取"
        }
        if node.isClaimable {
            if let target = node.target, target > 0 {
                return "\(ActivityParser.formatMinutes(target)) 分钟 · 可领取"
            }
            return "可领取"
        }
        if let current = node.current, let target = node.target, target > 0 {
            if current >= target {
                return "\(ActivityParser.formatMinutes(target)) 分钟 · 已达标"
            }
            if current > 0 {
                return "已看 \(ActivityParser.formatMinutes(current)) / \(ActivityParser.formatMinutes(target)) 分钟"
            }
            return "观看 \(ActivityParser.formatMinutes(target)) 分钟"
        }
        return "等待 B 站同步"
    }

    private var rewardIconTile: some View {
        Group {
            if let imageURL = node.awardImageURL {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    default:
                        fallbackSymbol
                    }
                }
            } else {
                fallbackSymbol
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        }
    }

    private var fallbackSymbol: some View {
        ZStack {
            accentColor.opacity(0.14)
            Image(systemName: symbolName)
                .font(.callout)
                .foregroundStyle(accentColor)
        }
    }

    private var symbolName: String {
        if node.isReceived { return "checkmark.seal.fill" }
        if node.isClaimable { return "gift.fill" }
        if isInProgress { return "clock.fill" }
        return "shippingbox.fill"
    }

    @ViewBuilder
    private var trailingBadge: some View {
        if node.isReceived {
            Label("已领取", systemImage: "checkmark")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.14), in: Capsule())
                .foregroundStyle(.green)
        } else if node.isClaimable {
            Button(isClaiming ? "领取中" : "领取", action: onClaim)
                .dashboardActionButton(prominent: true, tint: .orange)
                .controlSize(.small)
                .disabled(isClaiming)
        } else if node.current != nil, let remaining = node.remainingMinutes {
            if remaining <= 0 {
                Text("待开放")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("差 \(ActivityParser.formatMinutes(remaining))m")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("待更新")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct HeroRunningEyebrowView: View {
    let telemetry: GuardTelemetryModel
    let isGuarding: Bool
    let networkOffline: Bool
    let stats: OverallWatchProgress

    var body: some View {
        if isGuarding && networkOffline {
            HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .font(.caption2.weight(.bold))
                Text("网络已断开 · 恢复后自动重连")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)
        } else if isGuarding && telemetry.isWaitingForLive {
            HStack(spacing: 6) {
                CalmPulseDot(color: .indigo)
                Text("等待开播 · 开播后自动启动")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.indigo)
        } else if isGuarding {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                if telemetry.totalAccepted > 0 {
                    Text("后台挂宝运行中 · \(telemetry.networkBadgeText)")
                } else {
                    Text("后台挂宝运行中")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.green)
        } else if stats.allClaimed {
            Text("当前场次已完成")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
        } else if stats.claimableCount > 0 {
            Text("有奖励待领取")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
        } else {
            Text("当前场次进度")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct LiveTelemetryCardContent: View {
    @Bindable var model: Workspace
    let telemetry: GuardTelemetryModel
    let compact: Bool
    let onOpenDetails: () -> Void

    private enum Phase {
        case running
        case waitingLive
        case offline
    }

    private var phase: Phase {
        if telemetry.networkOffline || model.isNetworkOffline { return .offline }
        if telemetry.isWaitingForLive { return .waitingLive }
        return .running
    }

    private var phaseColor: Color {
        switch phase {
        case .running: .green
        case .waitingLive: .indigo
        case .offline: .orange
        }
    }

    private var phaseTitle: String {
        switch phase {
        case .running: "运行状态"
        case .waitingLive: "等待开播"
        case .offline: "网络已断开"
        }
    }

    private var isMultiAccount: Bool { model.participatingAccounts.count > 1 }

    private var etaLine: String? {
        if isMultiAccount {
            guard let eta = model.overallSessionETA ?? model.selectedAccountETA else { return nil }
            return "全部账号\(eta.summaryText)"
        }
        return model.selectedAccountETA?.summaryText
    }

    private var totalRoutes: Int {
        telemetry.totalConfiguredRoutes > 0
            ? telemetry.totalConfiguredRoutes
            : (telemetry.hasWorkers ? 0 : max(model.watchThreads, 1))
    }

    private var routeAccent: Color {
        let total = totalRoutes
        if total == 0 && telemetry.expiredAccountCount > 0 { return .red }
        return telemetry.totalAccepted >= total && total > 0 ? .green : .orange
    }

    private var elapsedText: String {
        String(format: "%.1fm", telemetry.maxLocalElapsedMinutes)
    }

    var body: some View {
        if compact {
            compactBody
        } else {
            fullBody
        }
    }

    // MARK: Compact

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    phaseDot
                    Text(phaseTitle)
                        .font(.subheadline.weight(.semibold))
                }
                Text(compactDetailText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("通道详情", action: onOpenDetails)
                    .controlSize(.small)
                    .disabled(!telemetry.hasWorkers)
            }

            StrategyControlsView(model: model)
        }
    }

    private var compactDetailText: String {
        switch phase {
        case .offline:
            return "等待网络恢复后自动重连"
        case .waitingLive:
            return "\(model.uiStandbyReadySummary) · \(model.uiLastRoomCheckText)"
        case .running:
            if let avgText = telemetry.formattedSessionAverageTileDetail {
                return "\(model.activeRoutePresentation.compactText) · \(telemetry.networkBadgeText)（\(avgText)）· \(elapsedText)"
            }
            return "\(model.activeRoutePresentation.compactText) · \(telemetry.networkBadgeText) · \(elapsedText)"
        }
    }

    // MARK: Full

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    phaseDot
                    Text(phaseTitle)
                        .font(.headline)
                }
                Spacer()
                Button("通道详情", action: onOpenDetails)
                    .controlSize(.small)
                    .disabled(!telemetry.hasWorkers)
            }

            Divider().opacity(0.3)

            switch phase {
            case .offline:
                offlinePanel
            case .waitingLive:
                waitingLivePanel
            case .running:
                runningTiles
            }

            StrategyControlsView(model: model)

            Spacer(minLength: 0)

            Divider().opacity(0.3)

            footer
        }
    }

    @ViewBuilder
    private var phaseDot: some View {
        if phase == .waitingLive {
            CalmPulseDot(color: .indigo)
        } else {
            Circle()
                .fill(phaseColor)
                .frame(width: 7, height: 7)
        }
    }

    private var runningTiles: some View {
        let routePresentation = model.activeRoutePresentation
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                TelemetryMetricTile(
                    label: routePresentation.tileLabel,
                    value: routePresentation.tileValue,
                    detail: routePresentation.tileDetail,
                    accent: routeAccent
                )
                TelemetryMetricTile(
                    label: "实测速度",
                    value: telemetry.networkBadgeText,
                    detail: telemetry.formattedSessionAverageTileDetail,
                    accent: .cyan
                )
                .help(telemetry.formattedSessionAverageTooltip ?? "按近 3 分钟进度增量计算的实时速度；稳定后下方会显示本轮平均倍数")
                TelemetryMetricTile(
                    label: "已运行",
                    value: elapsedText,
                    accent: .primary
                )
            }
            .fixedSize(horizontal: false, vertical: true)

            if let etaLine {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.cyan)
                    Text(etaLine)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .help("按当前实测累计速度估算，直播间速度变化时会自动更新")
            }
        }
    }

    private var waitingLivePanel: some View {
        statePanel(
            tint: .indigo,
            symbol: "moon.stars.fill",
            title: "等待开播",
            subtitle: "直播间开播后将自动开始后台计时"
        ) {
            Label(model.uiStandbyReadySummary, systemImage: "person.2.fill")
            Label(model.uiLastRoomCheckText, systemImage: "clock.arrow.circlepath")
        }
    }

    private var offlinePanel: some View {
        statePanel(
            tint: .orange,
            symbol: "wifi.slash",
            title: "网络已断开",
            subtitle: "等待网络恢复后自动重连"
        ) {
            Label("已累计的观看进度会保留", systemImage: "checkmark.shield")
            Label("恢复联网后立即重新检测直播间", systemImage: "arrow.triangle.2.circlepath")
        }
    }

    private func statePanel<Details: View>(
        tint: Color,
        symbol: String,
        title: String,
        subtitle: String,
        @ViewBuilder details: () -> Details
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                    Image(systemName: symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 5) {
                details()
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
        }
    }

    private var footer: some View {
        let (symbol, tint, text): (String, Color, String) = {
            switch phase {
            case .offline:
                return ("wifi.exclamationmark", .orange, "离线等待中 · \(model.activeGuardingAccountsSummary)")
            case .waitingLive:
                return ("bolt.shield.fill", .indigo, "后台防休眠等待中 · \(model.activeGuardingAccountsSummary)")
            case .running:
                return ("bolt.shield.fill", .green, "后台防休眠运行中 · \(model.activeGuardingAccountsSummary)")
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

/// Strategy toggles shared by the idle config card and the live telemetry card.
private struct StrategyControlsView: View {
    @Bindable var model: Workspace

    var body: some View {
        HStack(spacing: 8) {
            StrategyTogglePill(title: "自动领奖", isOn: $model.autoClaim)
                .help("每档奖励观看时长达标后立即自动领取")
            StrategyTogglePill(title: "领完自动停止", isOn: $model.autoStopWhenCompleted)
                .help("当前场次奖励全部领完后自动停止该账号挂宝")
        }
    }
}

/// Soft breathing status dot for calm standby states (never alarming).
private struct CalmPulseDot: View {
    let color: Color
    @State private var breathing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.28))
                .frame(width: 11, height: 11)
                .scaleEffect(breathing ? 1.0 : 0.55)
                .opacity(breathing ? 0.0 : 0.9)
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 11, height: 11)
        .onAppear {
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                breathing = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Granular macOS notification preferences (shared by the main toolbar bell).
struct NotificationSettingsPopover: View {
    @Bindable var model: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: model.notificationPrefs.enabled ? "bell.badge.fill" : "bell.slash")
                    .foregroundStyle(model.notificationPrefs.enabled ? Color.accentColor : Color.secondary)
                Text("系统通知")
                    .font(.headline)
                Spacer()
                Toggle("系统通知", isOn: $model.notificationPrefs.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Text("通过 macOS 通知中心提醒关键事件，首次开启会请求系统授权。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                categoryToggle(
                    title: "直播间开播启动",
                    detail: "直播间开播或自动开始挂宝时提醒",
                    symbol: "dot.radiowaves.left.and.right",
                    isOn: $model.notificationPrefs.onLiveStart
                )
                categoryToggle(
                    title: "奖励可领与领奖完成",
                    detail: "奖励达标可领取或自动领奖完成时提醒",
                    symbol: "gift",
                    isOn: $model.notificationPrefs.onRewardClaimed
                )
                categoryToggle(
                    title: "账号登录过期与异常",
                    detail: "账号需要重新登录或挂宝异常时提醒",
                    symbol: "person.crop.circle.badge.exclamationmark",
                    isOn: $model.notificationPrefs.onAccountIssue
                )
            }
            .disabled(!model.notificationPrefs.enabled)
            .opacity(model.notificationPrefs.enabled ? 1 : 0.55)
        }
        .padding(16)
        .frame(width: 310)
    }

    private func categoryToggle(title: String, detail: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
        }
    }
}

extension Workspace {
    /// True when either the running watcher or the system path monitor reports no connectivity.
    var uiNetworkOffline: Bool { telemetry.networkOffline || isNetworkOffline }

    /// True while a guard session is armed but the room has not gone live yet.
    var uiIsWaitingForLive: Bool { guarding && telemetry.isWaitingForLive }

    /// e.g. "3 个账号就绪 · 每号 100 路" during waiting-for-live standby.
    var uiStandbyReadySummary: String {
        let count = telemetry.activeAccountCount > 0 ? telemetry.activeAccountCount : participatingAccounts.count
        let perAccount = telemetry.perAccountConfiguredRoutes ?? watchThreads
        if count > 1 { return "\(count) 个账号就绪 · 每号 \(perAccount) 路" }
        return "账号已就绪 · \(perAccount) 路"
    }

    /// "上次检测 HH:mm:ss" or "检测中…" before the first room check completes.
    var uiLastRoomCheckText: String {
        guard let date = telemetry.lastRoomCheckAt else { return "检测中…" }
        return "上次检测 \(date.formatted(date: .omitted, time: .standard))"
    }
}

struct ChannelStatusSheet: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var filter: ChannelFilter = .all
    @State private var workers: [WatchWorkerStatus] = []

    enum ChannelFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case online = "在线"
        case connecting = "连接中"
        case waiting = "未开播"
        case failed = "异常"
        var id: Self { self }
    }

    var body: some View {
        let accountCount = Set(workers.map(\.accountID)).count
        let filtered = workers.filter { worker in
            switch filter {
            case .all: true
            case .online: worker.state == .normal
            case .connecting: worker.state == .starting || worker.state == .watching || worker.state == .reconnecting || worker.state == .retrying
            case .waiting: worker.state == .waitingLive
            case .failed: worker.state == .temporaryFailure
            }
        }

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("通道状态").font(.headline)
                    if !model.telemetry.summaryText.isEmpty {
                        Text(model.telemetry.summaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            Picker("筛选", selection: $filter) {
                ForEach(ChannelFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView("当前筛选下暂无通道", systemImage: "line.3.horizontal.decrease.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { worker in
                    HStack(spacing: 10) {
                        Text("#\(worker.workerID)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        if accountCount > 1 {
                            Text(worker.accountName)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .frame(width: 90, alignment: .leading)
                        }
                        Text(worker.state.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stateColor(worker.state))
                            .frame(width: 56, alignment: .leading)
                        if let interval = worker.interval {
                            Text("\(interval)s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        } else {
                            Text("—")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                        Text(worker.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 5, leading: 4, bottom: 5, trailing: 4))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .padding(20)
        .frame(width: 720, height: 500)
        .task {
            while !Task.isCancelled {
                workers = await model.fetchWorkerStatuses()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func stateColor(_ state: WatchWorkerState) -> Color {
        switch state {
        case .normal: .green
        case .temporaryFailure: .red
        case .reconnecting, .retrying, .waitingLive: .orange
        case .starting, .watching: .secondary
        }
    }
}

/// Deterministic two-column equal-height layout without `.fixedSize` inside `ScrollView`.
private struct EqualHeightTwoColumnLayout: Layout {
    let rightWidth: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let totalWidth = if let width = proposal.width, width.isFinite {
            width
        } else {
            rightWidth + spacing + 420
        }
        guard totalWidth > 0 else { return .zero }
        if subviews.count == 1 {
            return subviews[0].sizeThatFits(ProposedViewSize(width: totalWidth, height: nil))
        }
        let effectiveRight = min(rightWidth, max(240, totalWidth * 0.42))
        let leftWidth = max(280, totalWidth - effectiveRight - spacing)
        let leftSize = subviews[0].sizeThatFits(ProposedViewSize(width: leftWidth, height: nil))
        let rightSize = subviews[1].sizeThatFits(ProposedViewSize(width: effectiveRight, height: nil))
        return CGSize(width: totalWidth, height: max(leftSize.height, rightSize.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty, bounds.width > 0 else { return }
        if subviews.count == 1 {
            subviews[0].place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
            return
        }
        let effectiveRight = min(rightWidth, max(240, bounds.width * 0.42))
        let leftWidth = max(280, bounds.width - effectiveRight - spacing)
        subviews[0].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leftWidth, height: bounds.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - effectiveRight, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: effectiveRight, height: bounds.height)
        )
    }
}

/// Zero-scroll wrapping row for stage pills so nested horizontal `NSScrollView` never steals trackpad momentum.
private struct StageTabFlowLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: y + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

/// Measures the reward rows at their final column width to keep the scroll extent stable.
private struct EagerAdaptiveGridLayout: Layout {
    let minColumnWidth: CGFloat
    let spacing: CGFloat

    private func columnMetrics(for totalWidth: CGFloat) -> (columns: Int, columnWidth: CGFloat) {
        let columns = max(1, Int((totalWidth + spacing) / (minColumnWidth + spacing)))
        let totalSpacing = spacing * CGFloat(columns - 1)
        let columnWidth = max(0, (totalWidth - totalSpacing) / CGFloat(columns))
        return (columns, columnWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let totalWidth = if let width = proposal.width, width.isFinite {
            width
        } else {
            minColumnWidth * 2 + spacing
        }
        guard totalWidth > 0 else { return .zero }
        let (columns, columnWidth) = columnMetrics(for: totalWidth)

        var totalHeight: CGFloat = 0
        var index = 0
        while index < subviews.count {
            let end = min(index + columns, subviews.count)
            var rowHeight: CGFloat = 0
            for i in index..<end {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
                rowHeight = max(rowHeight, size.height)
            }
            if index > 0 { totalHeight += spacing }
            totalHeight += rowHeight
            index = end
        }
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty, bounds.width > 0 else { return }
        let (columns, columnWidth) = columnMetrics(for: bounds.width)

        var y = bounds.minY
        var index = 0
        while index < subviews.count {
            let end = min(index + columns, subviews.count)
            var rowHeight: CGFloat = 0
            for i in index..<end {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
                rowHeight = max(rowHeight, size.height)
            }
            for col in 0..<(end - index) {
                let x = bounds.minX + CGFloat(col) * (columnWidth + spacing)
                subviews[index + col].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: columnWidth, height: rowHeight)
                )
            }
            y += rowHeight + spacing
            index = end
        }
    }
}

private struct ManualActivitySheet: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var activityDraft = ""
    @State private var taskDraft = ""

    private var activityLinkIsValid: Bool {
        let link = activityDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return link.isEmpty || Bilibili.officialURL(link) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手动指定活动与任务")
                .font(.headline)

            Text("仅在自动识别不到官方活动页或任务时使用，留空则恢复从直播间自动识别。")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("官方活动页链接")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("留空自动从直播间读取（需 HTTPS）", text: $activityDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveAndRediscover)

                if !activityLinkIsValid {
                    Text("请输入有效的 HTTPS 官方 B 站活动页链接。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("手动任务 ID")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("留空自动识别，多个可用逗号或空格分隔", text: $taskDraft)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .onSubmit(saveAndRediscover)
            }

            HStack {
                Button("清空") {
                    activityDraft = ""
                    taskDraft = ""
                }
                .disabled(activityDraft.isEmpty && taskDraft.isEmpty)

                Spacer()

                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button("保存并识别", action: saveAndRediscover)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.guarding || !activityLinkIsValid)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            activityDraft = model.activityInput
            taskDraft = model.taskInput
        }
    }

    private func saveAndRediscover() {
        if model.saveActivityConfiguration(activity: activityDraft, tasks: taskDraft) {
            dismiss()
        }
    }
}

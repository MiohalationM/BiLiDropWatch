import AppKit
import DropsCore
import SwiftUI

private func adaptiveTelemetryTint(for scheme: ColorScheme) -> Color {
    scheme == .dark ? .cyan : Color(red: 0.0, green: 0.42, blue: 0.66)
}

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
                            .fixedSize(horizontal: true, vertical: false)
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
            let notParticipating = isSelectedAccountNotParticipatingInGuard
            HStack(alignment: .center, spacing: 20) {
                WatchProgressRing(
                    stats: stats,
                    highlightClaimable: model.needsManualClaimAttention,
                    isNeutral: notParticipating && !stats.allClaimed && !stats.allCompleted && !(model.needsManualClaimAttention && stats.claimableCount > 0)
                )

                VStack(alignment: .leading, spacing: 6) {
                    HeroRunningEyebrowView(
                        telemetry: model.telemetry,
                        isGuarding: model.guarding,
                        selectedAccountParticipating: !notParticipating,
                        networkOffline: model.uiNetworkOffline,
                        isAutoClaiming: model.isAutoClaimingInBackground,
                        highlightClaimable: model.needsManualClaimAttention,
                        stats: stats
                    )
                    Text(progressHeadline(stats: stats, actionState: actionState, notParticipating: notParticipating))
                        .font(.title2.bold())
                        .lineLimit(2)
                    Text(progressSubtitle(stats: stats, notParticipating: notParticipating))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .monospacedDigit()
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)

            if notParticipating, let uid = model.selectedID {
                let canJoin = !isSelectedAccountExpired && !(model.cookieHealthByID[uid].map { !$0.hasSessdata } ?? false)
                HStack(spacing: 10) {
                    Image(systemName: "person.badge.plus")
                        .foregroundStyle(.secondary)
                    Text("当前查看的账号未参与本次挂宝，其余参与账号仍在后台运行。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if canJoin {
                        Button("加入本次挂宝") {
                            model.joinGuardingAccount(uid)
                        }
                        .dashboardActionButton(prominent: true, tint: .accentColor)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    } else if isSelectedAccountExpired {
                        Button("重新登录") {
                            model.beginLogin(replacing: uid)
                        }
                        .dashboardActionButton(prominent: true, tint: .orange)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if model.participatingAccounts.count > 1 {
                participatingAccountsStrip
            }

            let expiredAccountCount = max(
                model.guardStatusByID.values.filter(\.loginExpired).count,
                model.multiAccountSummary.expiredCount
            )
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
        if isSelectedAccountNotParticipatingInGuard {
            if stats.allClaimed || stats.allCompleted { return .green }
            if model.needsManualClaimAttention { return .orange }
            return .secondary
        }
        if model.uiIsWaitingForLive && !stats.allClaimed && !model.needsManualClaimAttention { return .indigo }
        if model.guarding || stats.allClaimed || stats.allCompleted { return .green }
        if model.needsManualClaimAttention { return .orange }
        return .accentColor
    }

    private var isSelectedAccountNotParticipatingInGuard: Bool {
        guard model.guarding, let uid = model.selectedID else { return false }
        if model.isAccountActivelyGuarding(uid) { return false }
        if model.guardStatus(for: uid)?.running == true { return false }
        if model.completedInSessionAccountIDs.contains(uid) { return false }
        return !model.participatingAccounts.contains(where: { $0.id == uid })
    }

    private var isSelectedAccountExpired: Bool {
        guard let uid = model.selectedID else { return false }
        if model.accountsNeedingLogin.contains(uid) { return true }
        if model.guardStatus(for: uid)?.loginExpired == true { return true }
        return model.participatingAccountInputs.first { $0.accountID == uid }?.loginExpired == true
    }

    private var reloginTargetUID: Int64? {
        if let uid = model.selectedID, isSelectedAccountExpired {
            return uid
        }
        if let expired = model.participatingAccounts.first(where: {
            model.accountsNeedingLogin.contains($0.id) || model.guardStatus(for: $0.id)?.loginExpired == true
        }) {
            return expired.id
        }
        return model.selectedID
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
                if let uid = reloginTargetUID {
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
                        model.stopGuard(userInitiated: true)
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
            .fixedSize(horizontal: true, vertical: false)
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
            colors: [
                adaptiveTelemetryTint(for: scheme).opacity(scheme == .dark ? 0.34 : 0.58),
                Color.indigo.opacity(scheme == .dark ? 0.40 : 0.64),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "tv")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))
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
        let presets = [1, 10, 50, 100, 200]
        let isCustomPreset = !presets.contains(model.watchThreads)
        let isCompleted = model.heroActionState.showsCompletedBadge
        let isStandby = model.isAutoStartStandby
        let routePresentation = model.idleRoutePresentation
        let standbyTint = adaptiveTelemetryTint(for: scheme)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("挂宝设置")
                    .font(.headline)
                Spacer()
                if isStandby {
                    HStack(spacing: 5) {
                        CalmPulseDot(color: standbyTint)
                        Text("待机监听中")
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(standbyTint.opacity(0.14), in: Capsule())
                    .foregroundStyle(standbyTint)
                    .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text(isCompleted ? "已完成" : "未运行")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            isCompleted ? Color.green.opacity(0.14) : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                        .foregroundStyle(isCompleted ? Color.green : Color.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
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

                HStack(spacing: 5) {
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
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .fixedSize(horizontal: true, vertical: false)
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
            .fixedSize(horizontal: true, vertical: false)
        } else if model.roomID == nil {
            Text("房间号无效")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.15), in: Capsule())
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: true, vertical: false)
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
        if input.claimableCount > 0 && (!model.guarding || !model.suppressSecondaryClaimButton) { return .orange }
        if model.guarding && input.running { return .teal }
        return .secondary
    }

    private func progressHeadline(
        stats: OverallWatchProgress,
        actionState: GuardActionPresentation,
        notParticipating: Bool
    ) -> String {
        if model.accounts.isEmpty || actionState.primary == .signIn { return "请先登录 B 站账号" }
        if model.roomID == nil { return "请先设置有效的直播间" }

        let summary = model.multiAccountSummary
        if actionState.primary == .relogin {
            return isSelectedAccountExpired ? "当前账号登录已过期，请重新登录" : "参与账号登录已过期，请重新登录"
        }

        if notParticipating {
            if stats.allClaimed {
                return summary.unfinishedCount > 0 ? "当前账号已领完 · 其余账号挂宝中" : "当前场次奖励已全部领完"
            }
            if isSelectedAccountExpired { return "当前账号登录已过期" }
            if stats.claimableCount > 0 { return "有 \(stats.claimableCount) 个奖励可领取" }
            if let remaining = stats.remaining, remaining > 0 {
                return "当前账号未参与挂宝 · 差 \(ActivityParser.formatMinutes(remaining)) 分钟"
            }
            return "当前账号未参与本次挂宝"
        }

        if !model.guarding && isSelectedAccountExpired {
            if case let .startGuard(remaining?) = actionState.primary {
                return "当前账号需重新登录 · 其余 \(remaining) 个账号可挂宝"
            }
            return "当前账号登录已过期，请重新登录"
        }

        if stats.allClaimed {
            if model.guarding && summary.unfinishedCount > 0 {
                return "当前账号已领完 · 其余 \(summary.unfinishedCount) 个账号挂宝中"
            }
            if !model.guarding && summary.unfinishedCount > 0 && model.participatingAccounts.count > 1 {
                return "当前账号已领完 · 另有 \(summary.unfinishedCount) 个账号待完成"
            }
            return "当前场次奖励已全部领完"
        }
        if stats.claimableCount > 0 && (!model.guarding || model.needsManualClaimAttention) {
            return "有 \(stats.claimableCount) 个奖励可领取"
        }
        if model.guarding && model.uiNetworkOffline { return "网络已断开，等待恢复…" }
        if model.uiIsWaitingForLive { return "等待直播间开播…" }
        if stats.allCompleted { return "观看时长已全部达标" }
        if stats.target > 0 && !stats.hasConfirmedProgress { return "观看进度待同步" }
        if let remaining = stats.remaining, remaining > 0 {
            return "还差 \(ActivityParser.formatMinutes(remaining)) 分钟解锁下一档"
        }
        if model.guarding { return "正在累计观看时长…" }
        if model.refreshing { return "正在同步活动进度…" }
        if actionState.roomIsOffline {
            return model.isAutoStartStandby ? "直播间未开播 · 待机监听中" : "直播间未开播，点击「等待开播」守候"
        }
        if model.uiNetworkOffline { return "网络已断开，恢复后可开始挂宝" }
        if model.isAutoStartStandby { return "待机监听中，开播后自动开始" }
        if case let .startGuard(remaining?) = actionState.primary {
            return "准备就绪，可挂其余 \(remaining) 个账号"
        }
        return "准备就绪，点击「开始挂宝」"
    }

    private func progressSubtitle(stats: OverallWatchProgress, notParticipating: Bool) -> String {
        if model.accounts.isEmpty { return "支持扫码登录或手动导入 Cookie" }
        if model.roomID == nil { return "点击上方房间号输入纯数字房间号或 live.bilibili.com 链接" }
        let summary = model.multiAccountSummary
        let expiredCount = max(
            model.guardStatusByID.values.filter(\.loginExpired).count,
            summary.expiredCount
        )
        var pieces: [String] = []

        // Standby / offline states replace the progress breakdown with calm, actionable context.
        if model.guarding, !notParticipating, !stats.allClaimed, stats.claimableCount == 0 {
            if model.uiNetworkOffline {
                pieces.append("恢复联网后自动重连")
                if stats.target > 0, stats.hasConfirmedProgress {
                    pieces.append("已确认 \(ActivityParser.formatMinutes(stats.current)) / \(ActivityParser.formatMinutes(stats.target)) 分钟")
                }
                if expiredCount > 0 { pieces.append("\(expiredCount) 个账号登录已过期") }
                return pieces.joined(separator: " · ")
            }
            if model.uiIsWaitingForLive {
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
        if model.guarding && !notParticipating {
            if let eta = model.selectedAccountETA {
                pieces.append(eta.summaryText)
            } else if stats.allClaimed, summary.unfinishedCount > 0, let eta = model.overallSessionETA {
                pieces.append("其余账号" + eta.summaryText)
            }
        } else if !model.guarding {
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
        let highlightManualClaimButton = selectedAccountHasClaimableRewards
            && (!model.guarding || !model.autoClaim || model.hasAutoClaimFailureAttention)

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
                        .disabled(model.roomID == nil || model.account == nil)
                    Button(highlightManualClaimButton ? "前往领取" : "活动页", action: model.openActivity)
                        .dashboardActionButton(
                            prominent: highlightManualClaimButton,
                            tint: highlightManualClaimButton ? .orange : nil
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
                        Toggle("自动领奖", isOn: $model.autoClaim)
                            .help("关闭后仅累计观看时长，奖励需手动点击领取")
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
                    .help("更多活动与领奖选项")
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
                            autoClaimHandling: model.suppressSecondaryClaimButton,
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
    let highlightClaimable: Bool
    var isNeutral: Bool = false
    @Environment(\.colorScheme) private var scheme

    private var ratio: Double {
        if stats.allClaimed || stats.allCompleted { return 1.0 }
        guard stats.target > 0 else { return 0 }
        return min(max(stats.current / stats.target, 0), 1.0)
    }

    private var ringTint: Color {
        if stats.allClaimed || stats.allCompleted { return .green }
        if highlightClaimable && stats.claimableCount > 0 { return .orange }
        if isNeutral { return .secondary }
        return adaptiveTelemetryTint(for: scheme)
    }

    private var gradient: AngularGradient {
        if stats.allClaimed || stats.allCompleted {
            return AngularGradient(colors: [.green, .mint, .green], center: .center)
        }
        if highlightClaimable && stats.claimableCount > 0 {
            return AngularGradient(colors: [.orange, .yellow, .orange], center: .center)
        }
        if isNeutral {
            return AngularGradient(colors: [.secondary.opacity(0.6), .secondary.opacity(0.85), .secondary.opacity(0.6)], center: .center)
        }
        let primary = adaptiveTelemetryTint(for: scheme)
        return AngularGradient(colors: [primary, .blue, .indigo, primary], center: .center)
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
                .lineLimit(1)
            Text(value)
                .font(.callout.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 9)
        .padding(.vertical, 9)
        .insetWell(cornerRadius: 12)
    }
}

private struct RecentRoomsHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct RoomSwitcherPopover: View {
    let model: Workspace
    @Binding var roomDraft: String
    @Binding var isPresented: Bool
    @State private var validationError: String?
    @State private var recentListHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("切换直播间")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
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

                if let validationError {
                    Label(validationError, systemImage: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.roomID != Bilibili.defaultRoom {
                Button("恢复默认房间（\(Bilibili.defaultRoom)）") {
                    validationError = nil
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

                let targetHeight = recentListHeight > 0
                    ? min(recentListHeight, 240)
                    : min(CGFloat(rooms.count) * 46, 240)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rooms) { item in
                            roomRow(item)
                        }
                    }
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: RecentRoomsHeightPreferenceKey.self, value: proxy.size.height)
                        }
                    )
                    .animation(.easeInOut(duration: 0.18), value: rooms.map(\.id))
                }
                .onPreferenceChange(RecentRoomsHeightPreferenceKey.self) { height in
                    if height > 0, abs(height - recentListHeight) > 0.5 {
                        recentListHeight = height
                    }
                }
                .frame(height: targetHeight)
                .frame(maxHeight: 240)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onChange(of: roomDraft) { _, _ in
            validationError = nil
        }
    }

    private func roomRow(_ item: RecentRoom) -> some View {
        let isCurrent = model.roomID == item.id
        let pinned = model.isRoomPinned(item.id)
        let hasCustom = model.hasCustomConfig(for: item.id)

        return HStack(spacing: 6) {
            Button {
                validationError = nil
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
                                    .fixedSize(horizontal: true, vertical: false)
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
        guard Bilibili.roomID(trimmed) != nil else {
            validationError = "请输入纯数字房间号或 live.bilibili.com 链接"
            return
        }
        validationError = nil
        model.selectRoom(trimmed)
        isPresented = false
    }
}

private struct CustomThreadsPopover: View {
    let model: Workspace
    @Binding var threadsText: String
    @Binding var isPresented: Bool

    private var parsedThreads: Int? {
        let trimmed = threadsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Int(trimmed) else { return nil }
        return value
    }

    private var validationMessage: String? {
        let trimmed = threadsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "请输入 1–\(WatchOptions.maxWatchThreads) 之间的整数"
        }
        guard let value = Int(trimmed) else {
            return "请输入有效整数（1–\(WatchOptions.maxWatchThreads)）"
        }
        if value < 1 || value > WatchOptions.maxWatchThreads {
            return "路数须在 1–\(WatchOptions.maxWatchThreads) 之间"
        }
        return nil
    }

    private var isInputValid: Bool {
        validationMessage == nil && parsedThreads != nil
    }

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
                    .disabled(!isInputValid)
            }

            if let validationMessage {
                Label(validationMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if count > 1, let preview = parsedThreads {
                let total = preview * count
                Label(
                    "每号 \(preview) 路 × \(count) 号 = 共 \(total) 路",
                    systemImage: "person.2.fill"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(total > 100 ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                ForEach([100, 300, 500, 1000], id: \.self) { preset in
                    Button("\(preset) 路") {
                        model.watchThreads = preset
                        threadsText = String(preset)
                        isPresented = false
                    }
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .frame(width: 290)
    }

    private func applyThreads() {
        guard let parsed = parsedThreads,
              (1...WatchOptions.maxWatchThreads).contains(parsed) else {
            return
        }
        model.watchThreads = parsed
        threadsText = String(parsed)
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
    let autoClaimHandling: Bool
    let onClaim: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var showsManualClaimHighlight: Bool {
        node.isClaimable && !autoClaimHandling
    }

    private var isInProgress: Bool {
        !node.isReceived && !showsManualClaimHighlight && (node.current ?? 0) > 0
    }

    private var accentColor: Color {
        if node.isReceived { return .green }
        if showsManualClaimHighlight { return .orange }
        return adaptiveTelemetryTint(for: scheme)
    }

    private var progressRatio: Double {
        if node.isReceived || node.isClaimable { return 1.0 }
        guard let current = node.current, let target = node.target, target > 0 else { return 0 }
        return min(max(current / target, 0), 1.0)
    }

    private var tileBackground: Color {
        if showsManualClaimHighlight {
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
        if showsManualClaimHighlight { return Color.orange.opacity(0.45) }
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
                .strokeBorder(tileBorder, lineWidth: (showsManualClaimHighlight || isInProgress) ? 1 : 0.75)
        }
    }

    private var progressFill: AnyShapeStyle {
        if node.isReceived {
            return AnyShapeStyle(Color.green.opacity(0.48))
        }
        if showsManualClaimHighlight {
            return AnyShapeStyle(Color.orange)
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [adaptiveTelemetryTint(for: scheme), .blue],
                startPoint: .leading,
                endPoint: .trailing
            )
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
            let statusWord = autoClaimHandling ? "自动领奖中" : "可领取"
            if let target = node.target, target > 0 {
                return "\(ActivityParser.formatMinutes(target)) 分钟 · \(statusWord)"
            }
            return statusWord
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
                .fixedSize(horizontal: true, vertical: false)
        } else if node.isClaimable {
            if autoClaimHandling {
                Text(isClaiming ? "自动领奖中" : "待自动领奖")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Button(isClaiming ? "领取中" : "领取", action: onClaim)
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .controlSize(.small)
                    .disabled(isClaiming)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else if node.current != nil, let remaining = node.remainingMinutes {
            if remaining <= 0 {
                Text("待开放")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                let formatted = ActivityParser.formatMinutes(remaining)
                Text("差 \(formatted)m")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("还差 \(formatted) 分钟")
            }
        } else {
            Text("待更新")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct HeroRunningEyebrowView: View {
    let telemetry: GuardTelemetryModel
    let isGuarding: Bool
    let selectedAccountParticipating: Bool
    let networkOffline: Bool
    let isAutoClaiming: Bool
    let highlightClaimable: Bool
    let stats: OverallWatchProgress

    var body: some View {
        if isGuarding && !selectedAccountParticipating {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                Text("未参与当前挂宝")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        } else if isGuarding && networkOffline {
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
                if isAutoClaiming {
                    Text("后台挂宝运行中 · 正在自动领奖…")
                } else if telemetry.totalAccepted > 0 {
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
        } else if highlightClaimable && stats.claimableCount > 0 {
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
    @Environment(\.colorScheme) private var scheme
    @State private var accountsPopoverPresented = false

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
        let rateTint = adaptiveTelemetryTint(for: scheme)
        let useWideTwoColumn = routePresentation.tileDetail != nil || telemetry.networkBadgeText.count > 7
        return VStack(alignment: .leading, spacing: 9) {
            if useWideTwoColumn {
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
                        accent: rateTint
                    )
                    .help(telemetry.formattedSessionAverageTooltip ?? "按近 3 分钟进度增量计算的实时速度；稳定后下方会显示本轮平均倍数")
                }
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Image(systemName: "timer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("已运行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(elapsedText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .insetWell(cornerRadius: 10)
            } else {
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
                        accent: rateTint
                    )
                    .help(telemetry.formattedSessionAverageTooltip ?? "按近 3 分钟进度增量计算的实时速度；稳定后下方会显示本轮平均倍数")
                    TelemetryMetricTile(
                        label: "已运行",
                        value: elapsedText,
                        accent: .primary
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            if let etaLine {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                        .font(.caption)
                        .foregroundStyle(rateTint)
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
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(tint)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.accounts.count > 1 {
                Button("管理账号") { accountsPopoverPresented = true }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("挂宝期间实时勾选加入或取消停止账号")
                    .popover(isPresented: $accountsPopoverPresented, arrowEdge: .top) {
                        AccountsPickerPopover(
                            model: model,
                            isPresented: $accountsPopoverPresented
                        )
                    }
            } else {
                Button("账号") { model.page = .accounts }
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

/// Auto-start toggle and non-default strategy indicators shared by idle and live right cards.
private struct StrategyControlsView: View {
    @Bindable var model: Workspace

    var body: some View {
        let badges = model.nonDefaultStrategyBadges
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: model.autoStartOnLive ? "bolt.badge.clock.fill" : "bolt.badge.clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(model.autoStartOnLive ? Color.accentColor : Color.secondary)
                        Text("开播自动开始")
                            .font(.callout.weight(.medium))
                    }
                    Text(model.autoStartStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("开播自动开始", isOn: $model.autoStartOnLive)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .insetWell(cornerRadius: 12)
            .help("开启后，直播间开播且当前场次尚未领完时将自动开始挂宝（空闲守候不阻止 Mac 休眠）")

            if !badges.isEmpty {
                StageTabFlowLayout(spacing: 6, lineSpacing: 5) {
                    ForEach(badges, id: \.self) { badge in
                        let isAutoClaimOff = badge.contains("领奖")
                        let tint: Color = isAutoClaimOff ? .orange : .purple
                        let symbol = isAutoClaimOff ? "hand.tap" : (badge.contains("任务") ? "number" : "link")
                        Label(badge, systemImage: symbol)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.13), in: Capsule())
                            .foregroundStyle(tint)
                            .fixedSize(horizontal: true, vertical: false)
                            .help(isAutoClaimOff
                                ? "自动领奖已关闭，可在「掉宝奖励」右上角「…」重新开启"
                                : "当前直播间已配置手动活动或任务 ID，可在「掉宝奖励」右上角「…」调整")
                    }
                }
            }
        }
    }
}

/// Soft breathing status dot for calm standby states (never alarming).
private struct CalmPulseDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(color.opacity(0.28))
                    .frame(width: 11, height: 11)
                    .scaleEffect(breathing ? 1.0 : 0.55)
                    .opacity(breathing ? 0.0 : 0.9)
            }
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 11, height: 11)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                breathing = true
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                breathing = false
            } else {
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                    breathing = true
                }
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
                Image(systemName: model.isNotificationDenied ? "bell.slash" : (model.notificationPrefs.enabled ? "bell.badge.fill" : "bell.slash"))
                    .foregroundStyle(model.isNotificationDenied ? Color.orange : (model.notificationPrefs.enabled ? Color.accentColor : Color.secondary))
                Text("系统通知")
                    .font(.headline)
                Spacer()
                Toggle("系统通知", isOn: $model.notificationPrefs.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if model.isNotificationDenied {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                        Text("macOS 已拒绝通知权限，开启后也无法弹出系统提醒。请在「系统设置 › 通知」中允许 \(AppMetadata.appName) 发送通知。")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button("前往系统设置") {
                            model.openSystemNotificationSettings()
                        }
                        .dashboardActionButton(prominent: true, tint: .orange)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                }
            } else {
                Text("通过 macOS 通知中心提醒关键事件，首次开启会请求系统授权。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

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
        .onAppear {
            model.refreshNotificationAuthorizationStatus()
        }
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

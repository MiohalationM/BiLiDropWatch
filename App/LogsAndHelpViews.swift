import AppKit
import DropsCore
import SwiftUI

struct LogsPane: View {
    let model: Workspace
    @State private var filter = "全部"
    @State private var alertsOnly = false
    @State private var searchText = ""
    @State private var copiedRecently = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    private struct AccountFilterOption: Identifiable, Hashable {
        let id: Int64
        let label: String
    }

    private var accountOptions: [AccountFilterOption] {
        let currentNamesByID = Dictionary(uniqueKeysWithValues: model.accounts.map { ($0.id, $0.displayName) })
        var seen = Set<Int64>()
        var options: [AccountFilterOption] = []
        for account in model.accounts where seen.insert(account.id).inserted {
            options.append(AccountFilterOption(id: account.id, label: account.displayName))
        }
        for entry in model.logs {
            guard let uid = entry.accountID, seen.insert(uid).inserted else { continue }
            let label = currentNamesByID[uid]
                ?? (entry.accountName?.isEmpty == false ? entry.accountName! : "UID \(uid)")
            options.append(AccountFilterOption(id: uid, label: label))
        }
        return options
    }

    private var currentAccountNamesByID: [Int64: String] {
        Dictionary(uniqueKeysWithValues: model.accounts.map { ($0.id, $0.displayName) })
    }

    private var displayed: [LogEntry] {
        model.filteredLogs(category: filter, alertsOnly: alertsOnly, searchText: searchText)
    }

    private var spansMultipleDays: Bool {
        guard let first = model.logs.first?.date, let last = model.logs.last?.date else { return false }
        return !Calendar.current.isDate(first, inSameDayAs: last)
    }

    private static func isAlert(_ entry: LogEntry) -> Bool {
        entry.level == "warning" || entry.level == "error"
    }

    private var alertCount: Int {
        model.logs.reduce(0) { $0 + (Self.isAlert($1) ? 1 : 0) }
    }

    var body: some View {
        let rows = displayed
        let includeDate = spansMultipleDays
        let accountNamesByID = currentAccountNamesByID
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("分类", selection: $filter) {
                    ForEach(["全部", "挂宝", "奖励", "领奖", "账号", "通知"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        let content = rows.map { Self.exportLine($0, resolvedName: resolvedAccountName(for: $0, namesByID: accountNamesByID)) }
                            .joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(content, forType: .string)
                        copiedRecently = true
                        copyFeedbackTask?.cancel()
                        copyFeedbackTask = Task {
                            try? await Task.sleep(for: .seconds(1.8))
                            guard !Task.isCancelled else { return }
                            copiedRecently = false
                        }
                    } label: {
                        if copiedRecently {
                            Label("已复制", systemImage: "checkmark")
                        } else {
                            Text("复制")
                        }
                    }
                    .dashboardActionButton(prominent: false, tint: copiedRecently ? .green : nil)
                    .disabled(rows.isEmpty)
                    .help("复制当前筛选结果")

                    Button("清空") { model.logs.removeAll() }
                        .dashboardActionButton()
                        .disabled(model.logs.isEmpty)
                }
            }

            HStack(spacing: 10) {
                TextField("搜索日志…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)

                Picker("账号", selection: Binding<Int64?>(
                    get: { model.logAccountFilterID },
                    set: { model.logAccountFilterID = $0 }
                )) {
                    Text("全部账号").tag(Int64?.none)
                    if !accountOptions.isEmpty {
                        Divider()
                        ForEach(accountOptions) { option in
                            Text(option.label).tag(Optional(option.id))
                        }
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("按账号筛选日志")

                Toggle(isOn: $alertsOnly) {
                    Label(
                        alertCount > 0 ? "仅看告警 (\(alertCount))" : "仅看告警",
                        systemImage: "exclamationmark.triangle"
                    )
                }
                .toggleStyle(.button)
                .controlSize(.regular)
                .tint(.orange)
                .help("只显示警告与错误级别的日志")

                Spacer()

                Text("\(rows.count) 条")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if rows.isEmpty {
                ContentUnavailableView(
                    model.logs.isEmpty ? "暂无日志" : "当前筛选下暂无日志",
                    systemImage: alertsOnly ? "checkmark.shield" : "list.bullet.rectangle"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .bentoCard(cornerRadius: 18)
            } else {
                List(rows.reversed()) { entry in
                    logRow(
                        entry,
                        includeDate: includeDate,
                        resolvedAccountName: resolvedAccountName(for: entry, namesByID: accountNamesByID)
                    )
                        .listRowBackground(Self.levelColor(entry.level).map { $0.opacity(0.06) } ?? Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .bentoCard(cornerRadius: 18)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .onChange(of: accountOptions.map(\.id)) { _, ids in
            if let selected = model.logAccountFilterID, !ids.contains(selected) {
                model.logAccountFilterID = nil
            }
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
    }

    private func resolvedAccountName(for entry: LogEntry, namesByID: [Int64: String]) -> String? {
        if let uid = entry.accountID, let current = namesByID[uid], !current.isEmpty {
            return current
        }
        if let name = entry.accountName, !name.isEmpty {
            return name
        }
        return nil
    }

    private func logRow(_ entry: LogEntry, includeDate: Bool, resolvedAccountName: String?) -> some View {
        let tint = Self.levelColor(entry.level)
        let timestamp = includeDate
            ? Self.multiDayTimestampFormatter.string(from: entry.date)
            : Self.sameDayTimestampFormatter.string(from: entry.date)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(timestamp)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            if let tint {
                Image(systemName: entry.level == "error" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(tint)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel(entry.level == "error" ? "错误" : "警告")
            }
            Text(entry.category)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: Capsule())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            if let name = resolvedAccountName, !name.isEmpty {
                Text(name)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(entry.message)
                .font(.callout)
                .foregroundStyle(tint ?? Color.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private static let sameDayTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let multiDayTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    private static func levelColor(_ level: String) -> Color? {
        switch level {
        case "error": .red
        case "warning": .orange
        default: nil
        }
    }

    private static func exportLine(_ entry: LogEntry, resolvedName: String?) -> String {
        var parts = ["\(entry.date.formatted())", "[\(entry.category)]"]
        if entry.level != "info" { parts.append("[\(entry.level)]") }
        if let name = resolvedName ?? entry.accountName, !name.isEmpty { parts.append("[\(name)]") }
        parts.append(entry.message)
        return parts.joined(separator: " ")
    }
}

struct HelpSheet: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("使用说明").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    helpSection(
                        "1. 登录账号",
                        "前往「账号」页点击「扫码登录」，使用手机 B 站 App 扫码即可安全保存登录凭据；也可以手动导入 Cookie。启动时会自动校验各账号登录状态。"
                    )

                    helpSection(
                        "2. 后台挂宝、多号并发与菜单栏常驻",
                        "确认直播间号和并发路数（1–\(WatchOptions.maxWatchThreads) 路）后点击「开始挂宝」。多账号并行时，并发路数为每个参与账号单独配置（N 个账号 × 每号 M 路）。关闭主窗口不会中断挂宝，可通过菜单栏随时查看进度、预计剩余时间、领奖或停止。"
                    )

                    helpSection(
                        "3. 开播自动开始与等待开播",
                        "开启「开播自动开始」后，空闲时会在后台以低频检测开播状态（不阻止 Mac 休眠），一旦直播间开播且当前场次尚未领完就自动开始挂宝；跨场次、休眠唤醒或重启软件后都会自动接续。如果你主动点击了「停止挂宝」，本场不再自动拉起，下一场自动恢复。直播间未开播时也可以直接点击「等待开播」立即进入防休眠守候。"
                    )

                    helpSection(
                        "4. 自动领奖与领完自动停止",
                        "挂宝期间默认开启自动领奖（每档观看时长达标后在后台静默领取，避免限量奖励被领完），所有奖励领完后会自动停止该账号挂宝。若仅需累计时长不自动领奖，可在「掉宝奖励」右上角「…」中关闭「自动领奖」；若需领完后强行续挂，可在主卡片右上角「…」中选择「强制开始挂宝」。"
                    )

                    helpSection(
                        "5. 挂宝中实时增减账号",
                        "挂宝期间可在「账号」页或参与账号选择中直接勾选/取消账号，立即加入或停止该号；右键参与账号进度条可切换查看、仅领该号奖励、停止或加入挂宝。账号登录过期后重新登录，会自动接回当前挂宝，不影响其他账号。"
                    )

                    helpSection(
                        "6. 直播间独立配置与置顶",
                        "手动指定的活动页或任务 ID 会按直播间分别保存，切换直播间时自动恢复，互不干扰；常用直播间可在切换列表中置顶。断网或 Mac 睡眠唤醒后会自动重连并同步最新进度。"
                    )

                    helpSection(
                        "7. 通知与日志",
                        "点击工具栏铃铛可开启系统通知，并分别选择开播启动、奖励领取、账号异常提醒。「日志」页支持按账号筛选和「仅看告警」，警告与错误会以橙色/红色标出。"
                    )

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("常见问题").font(.headline)
                        Text("• 多路并发有什么作用？单号多路可快速追平直播间已释放的掉落时长；多账号并行时每个账号各自开启 M 路（共 N × M 路），互不抢占进度，追平后仍按直播实际播放速度累计。")
                            .foregroundStyle(.secondary)
                        Text("• 多账号进度不一致怎么处理？已领完的账号会在开始时自动跳过或在途中单独停止，其余账号继续运行；点击主界面参与账号进度条可随时切换查看任意账号的奖励明细。")
                            .foregroundStyle(.secondary)
                        Text("• 找不到活动任务怎么办？可点击「掉宝奖励」右上角「…」手动指定官方活动页链接或任务 ID，再点击「重新识别」。")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 580, height: 560)
    }

    private func helpSection(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LoginSheet: View {
    let flow: LoginFlow
    var targetAccount: Account? = nil
    @Environment(\.dismiss) private var dismiss

    private var isMismatchError: Bool {
        flow.status.contains("不同") || flow.status.contains("不匹配") || flow.status.contains("已重置")
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let target = targetAccount {
                            HStack(spacing: 8) {
                                Text("重新登录：\(target.displayName)")
                                    .font(.headline)
                                    .lineLimit(1)
                                Text("UID \(target.id)")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        } else {
                            Text("登录 B 站").font(.headline)
                        }
                        Text(flow.status)
                            .font(.callout)
                            .foregroundStyle(isMismatchError ? Color.orange : Color.secondary)
                    }
                    Spacer()
                    Button("验证登录") { flow.check() }
                    Button("取消") { flow.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                }

                if let target = targetAccount, isMismatchError {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .foregroundStyle(.orange)
                        Text("已自动清空并重置二维码页面，请直接使用目标账号（\(target.displayName) · UID \(target.id)）重新扫码即可。")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding()
            Divider()
            WebSurface(site: flow.site)
        }
        .frame(width: 690, height: 480)
        .onDisappear { flow.cancel() }
    }
}

struct PlayerSheet: View {
    @Bindable var model: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("内置播放器").font(.headline)
                    Text(playbackStatusText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let url = model.roomURL {
                    Button("在浏览器打开") { NSWorkspace.shared.open(url) }
                }
                Button("关闭") { model.stopPlayback(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            if let playback = model.playback {
                WebSurface(site: playback)
            }
        }
        .frame(width: 780, height: 500)
    }

    private var playbackStatusText: String {
        guard let playback = model.playback else { return "未加载" }
        if playback.loadFailed { return "直播页加载失败，可以在浏览器打开" }
        switch model.mediaState {
        case .playing: return "正在播放"
        case .paused: return "已暂停"
        case .suspended: return "播放已挂起"
        default: return playback.didFinish ? "未检测到播放（提示：后台挂宝无需打开播放器）" : "正在加载…"
        }
    }
}

struct AboutSheet: View {
    let updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Identity header
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 72, height: 72)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(AppMetadata.appName)
                            .font(.title2.bold())
                        Text("\(AppMetadata.displayVersion) · Apple Silicon")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(AppMetadata.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            // Update checker section
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    updateStatusView
                    Spacer(minLength: 8)
                    updateActionButtons
                }

                if case let .updateAvailable(info) = updater.state, !info.notes.isEmpty {
                    Text(info.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
            .insetWell(cornerRadius: 13)

            // Copyright & open-source license section
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(AppMetadata.copyright)
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text(AppMetadata.licenseShort)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 8) {
                    Text("开源协议：\(AppMetadata.licenseName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("查看协议全文") {
                        openURL(AppMetadata.licenseURL)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                Text("开源非官方辅助工具，仅供学习与个人使用，与哔哩哔哩（Bilibili）及暴雪娱乐（Blizzard）无任何关联。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .insetWell(cornerRadius: 13)

            // Bottom links & dismiss
            HStack(spacing: 12) {
                Button("GitHub 仓库") { openURL(AppMetadata.repositoryURL) }
                    .buttonStyle(.link)
                Button("发布页") { openURL(AppMetadata.releasesURL) }
                    .buttonStyle(.link)
                Button("问题反馈") { openURL(AppMetadata.issuesURL) }
                    .buttonStyle(.link)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .font(.callout)
        }
        .padding(22)
        .frame(width: 440)
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            VStack(alignment: .leading, spacing: 2) {
                Text("软件更新")
                    .font(.callout.weight(.semibold))
                Text("通过 GitHub Releases 检查公开发布的新版本")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在从 GitHub 检查更新…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case let .upToDate(version):
            Label("当前已是最新版本（v\(version)）", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.green)
        case let .updateAvailable(info):
            VStack(alignment: .leading, spacing: 2) {
                Label("发现新版本 \(info.tagName)", systemImage: "arrow.down.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                if !info.title.isEmpty, info.title != info.tagName {
                    Text(info.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        case .noReleasesPublished:
            Label("GitHub 暂未发布正式 Release", systemImage: "sparkles")
                .font(.callout)
                .foregroundStyle(.secondary)
        case let .failed(reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var updateActionButtons: some View {
        switch updater.state {
        case .checking:
            EmptyView()
        case let .updateAvailable(info):
            HStack(spacing: 6) {
                Button("重新检查") { updater.checkForUpdates() }
                    .controlSize(.small)
                Button("前往下载") { openURL(info.htmlURL) }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
            }
        case .failed:
            Button("重试") { updater.checkForUpdates() }
                .controlSize(.small)
        default:
            Button("检查更新") { updater.checkForUpdates() }
                .controlSize(.small)
        }
    }
}

import AppKit
import DropsCore
import SwiftUI

struct LogsPane: View {
    let model: Workspace
    @State private var filter = "全部"
    @State private var searchText = ""

    private var displayed: [LogEntry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.logs.filter { entry in
            (filter == "全部" || entry.category == filter)
                && (keyword.isEmpty || entry.message.localizedCaseInsensitiveContains(keyword))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Picker("分类", selection: $filter) {
                    ForEach(["全部", "挂宝", "奖励", "领奖", "账号", "通知"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)

                TextField("搜索日志…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)

                Spacer()

                HStack(spacing: 8) {
                    Button("复制") {
                        let content = displayed.map { "\($0.date.formatted()) [\($0.category)] \($0.message)" }
                            .joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(content, forType: .string)
                    }
                    .dashboardActionButton()
                    .disabled(displayed.isEmpty)

                    Button("清空") { model.logs.removeAll() }
                        .dashboardActionButton()
                        .disabled(model.logs.isEmpty)
                }
            }

            if displayed.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .bentoCard(cornerRadius: 18)
            } else {
                List(displayed.reversed()) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(entry.category)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .foregroundStyle(.secondary)
                        Text(entry.message)
                            .font(.callout)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .listRowBackground(Color.clear)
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 登录账号").font(.headline)
                        Text("前往「账号」页点击「扫码登录」，使用手机 B 站 App 扫码即可安全保存登录凭据；也可以手动导入 Cookie。")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("2. 后台挂宝与菜单栏常驻").font(.headline)
                        Text("确认直播间号和并发路数（1–\(WatchOptions.maxWatchThreads) 路）后点击「开始挂宝」。挂宝期间关闭主窗口不会中断，可通过顶部菜单栏随时查看剩余分钟数、领奖或停止。")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("3. 自动领奖与自动停止").font(.headline)
                        Text("默认开启「自动领奖」和「领完自动停止」：全部观看任务达标后会自动按顺序领取奖励，领完后自动停止后台连接以节省电量。")
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("常见问题").font(.headline)
                        Text("• 多路并发有什么作用？可快速追平直播间已释放的掉落时长；追平后 B 站仍按直播实际播放速度累计。")
                            .foregroundStyle(.secondary)
                        Text("• 找不到活动任务怎么办？可点击「掉宝奖励」右上角「…」手动指定官方活动页链接或任务 ID，再点击「重新识别」。")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 440)
    }
}

struct LoginSheet: View {
    let flow: LoginFlow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("登录 B 站").font(.headline)
                    Text(flow.status).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("验证登录", action: flow.check)
                Button("取消") { flow.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            WebSurface(site: flow.site)
        }
        .frame(width: 690, height: 480)
        .onDisappear(perform: flow.cancel)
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
        .frame(width: 860, height: 540)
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
                Button("重试") { updater.checkForUpdates() }
                    .controlSize(.small)
                Button("前往下载") { openURL(info.htmlURL) }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
            }
        default:
            Button("检查更新") { updater.checkForUpdates() }
                .controlSize(.small)
        }
    }
}

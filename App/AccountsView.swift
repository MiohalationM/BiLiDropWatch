import DropsCore
import SwiftUI

struct AccountsView: View {
    let model: Workspace
    @State private var editing: Account?
    @State private var deleting: Account?
    @State private var importPresented = false
    @State private var alias = ""

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("B 站账号")
                            .font(.title2.bold())
                        if model.guarding {
                            Label("挂宝进行中 · 勾选或取消「参与挂宝」即可实时加入或停止该号", systemImage: "bolt.horizontal.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            model.openLoginInBrowser()
                        } label: {
                            Label("打开登录页", systemImage: "safari")
                                .font(.callout)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("在系统浏览器中打开 B 站登录页，便于手动复制 Cookie")
                        Button("导入 Cookie") { importPresented = true }
                            .dashboardActionButton()
                        Button {
                            model.beginLogin()
                        } label: {
                            Label("扫码登录", systemImage: "qrcode")
                        }
                        .dashboardActionButton(prominent: true, tint: .accentColor)
                    }
                }

                if model.accounts.isEmpty {
                    ContentUnavailableView(
                        "还没有账号",
                        systemImage: "person.crop.circle",
                        description: Text("扫码登录或导入 Cookie 后，即可勾选账号并行挂宝。")
                    )
                    .padding(.vertical, 60)
                    .frame(maxWidth: .infinity)
                    .bentoCard(cornerRadius: 18)
                } else {
                    VStack(spacing: 12) {
                        ForEach(model.accounts) { account in
                            accountCard(for: account)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .sheet(isPresented: $importPresented) {
            CookieImportSheet(model: model)
        }
        .sheet(item: $editing) { account in
            VStack(alignment: .leading, spacing: 14) {
                Text("账号备注名称").font(.headline)
                TextField(account.name, text: $alias)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { editing = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") { model.rename(account.id, to: alias); editing = nil }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 360)
        }
        .alert(
            "移除账号？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { account in
            Button("移除", role: .destructive) { model.remove(account.id) }
            Button("取消", role: .cancel) {}
        } message: { account in
            Text(
                model.isAccountActivelyGuarding(account.id)
                    ? "移除后将先停止 \(account.displayName) 当前的挂宝任务，并删除这台 Mac 钥匙串中的登录凭据。"
                    : "将从这台 Mac 的钥匙串移除 \(account.displayName) 的本地登录凭据。"
            )
        }
    }

    private func accountCard(for account: Account) -> some View {
        let health = model.cookieHealthByID[account.id]
        let guardStatus = model.guardStatus(for: account.id)
        let needsLogin = model.accountsNeedingLogin.contains(account.id) || guardStatus?.loginExpired == true
        let activelyGuarding = model.isAccountActivelyGuarding(account.id) || guardStatus?.running == true
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(account.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    statusBadge(for: account.id, guardStatus: guardStatus)
                    if let health, !health.isComplete {
                        Text(health.missingSummary ?? "凭据不完整")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if activelyGuarding {
                        let liveBadge = activeGuardBadge(for: guardStatus)
                        Label(liveBadge.text, systemImage: liveBadge.symbol)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(liveBadge.color.opacity(0.14), in: Capsule())
                            .foregroundStyle(liveBadge.color)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Text("UID \(account.id) · \(syncStatus(for: account.id, guardStatus: guardStatus))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if needsLogin {
                Button("重新登录") { model.beginLogin(replacing: account.id) }
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .controlSize(.small)
                    .help(model.guarding ? "重新登录后会自动接回当前挂宝" : "扫码重新登录该账号")
            } else if let health, !health.isComplete {
                Button("重新扫码") { model.beginLogin(replacing: account.id) }
                    .dashboardActionButton(prominent: true, tint: .orange)
                    .controlSize(.small)
            }

            Toggle("参与挂宝", isOn: Binding(
                get: { model.syncedAccounts.contains(account.id) },
                set: { model.setSync($0, for: account.id) }
            ))
            .toggleStyle(.checkbox)
            .fixedSize()
            .help(model.guarding ? "挂宝中勾选立即加入，取消勾选立即停止该号" : "勾选后参与下一次挂宝")

            if model.selectedID == account.id {
                Text("当前查看")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Button("切换查看") { model.selectedID = account.id }
                    .dashboardActionButton()
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Menu {
                Button("验证登录") { model.verify(account) }
                    .disabled(model.statusByID[account.id] == "验证中")
                Button("重新登录") { model.beginLogin(replacing: account.id) }
                if model.guarding {
                    Divider()
                    if activelyGuarding {
                        Button("停止该号挂宝") { model.stopGuardingAccount(account.id) }
                    } else if !needsLogin {
                        Button("加入当前挂宝") { model.joinGuardingAccount(account.id) }
                    }
                }
                Divider()
                Button("修改备注") { alias = account.alias; editing = account }
                Button("移除账号", role: .destructive) { deleting = account }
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
        }
        .padding(16)
        .bentoCard(cornerRadius: 16)
    }

    @ViewBuilder
    private func statusBadge(for uid: Int64, guardStatus: AccountGuardSummary?) -> some View {
        let label = statusLabel(for: uid, guardStatus: guardStatus)
        Text(label.text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(label.color.opacity(0.15), in: Capsule())
            .foregroundStyle(label.color)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func statusLabel(for uid: Int64, guardStatus: AccountGuardSummary?) -> (text: String, color: Color) {
        if model.accountsNeedingLogin.contains(uid) || guardStatus?.loginExpired == true {
            return ("需重新登录", .red)
        }
        switch model.statusByID[uid] {
        case "已验证": return ("已登录", .green)
        case "验证中": return ("验证中", .secondary)
        case let other? where !other.isEmpty: return (other, .orange)
        default: return ("未验证", .secondary)
        }
    }

    private func activeGuardBadge(for guardStatus: AccountGuardSummary?) -> (text: String, symbol: String, color: Color) {
        if guardStatus?.networkOffline == true || model.isNetworkOffline {
            return ("网络断开", "wifi.slash", .orange)
        }
        if guardStatus?.waitingForLive == true {
            return ("等待开播", "moon.stars", .indigo)
        }
        return ("挂宝中", "dot.radiowaves.left.and.right", .green)
    }

    private func syncStatus(for uid: Int64, guardStatus: AccountGuardSummary?) -> String {
        let quick = model.accountQuickSummary(for: uid)
        guard model.guarding,
              let status = guardStatus,
              quick != "已自动停止",
              quick != "登录已过期" else {
            return quick
        }
        let live: String? = {
            if status.networkOffline { return "网络已断开" }
            if status.waitingForLive { return "等待开播" }
            if status.running && status.targetWorkerCount > 0 {
                return "在线 \(status.activeWorkerCount)/\(status.targetWorkerCount)"
            }
            return nil
        }()
        if let live, quick != live {
            return "\(quick) · \(live)"
        }
        return quick
    }
}

private struct CookieImportSheet: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var cookieText = ""
    @State private var alias = ""
    @State private var importing = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手动导入 Cookie").font(.headline)
            Text("从浏览器复制 B 站请求头里的完整 Cookie（需包含 SESSDATA；自动挂宝和领奖还需要 bili_jct 和 DedeUserID）。")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("账号备注（可选）", text: $alias)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $cookieText)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 120)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
            if let errorText {
                Text(errorText).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Button("打开登录页") { model.openLoginInBrowser() }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(importing ? "验证中…" : "验证并保存") {
                    importing = true
                    errorText = nil
                    Task {
                        do {
                            try await model.importCookie(cookieText, alias: alias)
                            dismiss()
                        } catch {
                            errorText = error.localizedDescription
                            importing = false
                        }
                    }
                }
                .disabled(importing || cookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

import Foundation

public struct IdleRoutePresentation: Sendable, Equatable {
    public let title: String
    public let valueText: String
    public let breakdownText: String?
    public let totalRoutes: Int
    public let highConcurrencyWarning: String?

    public init(
        title: String,
        valueText: String,
        breakdownText: String?,
        totalRoutes: Int,
        highConcurrencyWarning: String?
    ) {
        self.title = title
        self.valueText = valueText
        self.breakdownText = breakdownText
        self.totalRoutes = totalRoutes
        self.highConcurrencyWarning = highConcurrencyWarning
    }
}

public struct ActiveRoutePresentation: Sendable, Equatable {
    public let tileLabel: String
    public let tileValue: String
    public let tileDetail: String?
    public let compactText: String

    public init(
        tileLabel: String,
        tileValue: String,
        tileDetail: String?,
        compactText: String
    ) {
        self.tileLabel = tileLabel
        self.tileValue = tileValue
        self.tileDetail = tileDetail
        self.compactText = compactText
    }
}

public enum RouteCountFormatter: Sendable {
    public static func formatIdle(perAccountThreads: Int, accountCount: Int) -> IdleRoutePresentation {
        let threads = max(1, perAccountThreads)
        let effectiveAccounts = max(1, accountCount)
        let totalRoutes = threads * effectiveAccounts

        if accountCount <= 1 {
            let warning = totalRoutes > 100
                ? "路数超过 100 会加快连接速度，请注意本机内存占用"
                : nil
            return IdleRoutePresentation(
                title: "并发路数",
                valueText: "\(threads) 路",
                breakdownText: nil,
                totalRoutes: totalRoutes,
                highConcurrencyWarning: warning
            )
        }

        let warning = totalRoutes > 100
            ? "当前共 \(totalRoutes) 路并发（\(accountCount) 个账号 × 每号 \(threads) 路），请注意本机内存与平台频率限制"
            : nil
        return IdleRoutePresentation(
            title: "每号并发",
            valueText: "\(threads) 路/号",
            breakdownText: "× \(accountCount) 个账号并行，合计 \(totalRoutes) 路",
            totalRoutes: totalRoutes,
            highConcurrencyWarning: warning
        )
    }

    public static func formatActive(
        accepted: Int,
        total: Int,
        accountCount: Int,
        perAccountConfigured: Int?
    ) -> ActiveRoutePresentation {
        let safeAccepted = max(0, accepted)
        let safeTotal = max(0, total)
        if accountCount <= 1 {
            return ActiveRoutePresentation(
                tileLabel: "在线通道",
                tileValue: "\(safeAccepted)/\(safeTotal)",
                tileDetail: nil,
                compactText: "在线 \(safeAccepted)/\(safeTotal)"
            )
        }

        if let perAccount = perAccountConfigured {
            return ActiveRoutePresentation(
                tileLabel: "在线通道",
                tileValue: "\(perAccount) 路/号",
                tileDetail: "总在线 \(safeAccepted)/\(safeTotal)（\(accountCount)号）",
                compactText: "每号 \(perAccount) 路 · 总在线 \(safeAccepted)/\(safeTotal)"
            )
        }

        return ActiveRoutePresentation(
            tileLabel: "在线通道",
            tileValue: "\(safeAccepted)/\(safeTotal)",
            tileDetail: "\(accountCount) 个账号",
            compactText: "在线 \(safeAccepted)/\(safeTotal)"
        )
    }
}

public struct AccountProgressInput: Sendable, Equatable, Identifiable {
    public var id: Int64 { accountID }
    public let accountID: Int64
    public let accountName: String
    public let participating: Bool
    public let synced: Bool
    public let isSyncFreshForCurrentDay: Bool
    public let running: Bool
    public let loginExpired: Bool
    public let needsLogin: Bool
    public let claiming: Bool
    public let syncing: Bool
    public let taskMonitorDegraded: Bool
    public let issue: String?
    public let cookieMissingSummary: String?
    public let currentMinutes: Double
    public let targetMinutes: Double
    public let hasConfirmedProgress: Bool
    public let claimableCount: Int
    public let receivedCount: Int
    public let totalCount: Int
    public let allWatchCompleted: Bool
    public let allClaimed: Bool
    public let configuredThreads: Int
    public let acceptedThreads: Int
    public let serverCreditRate: Double?
    public let completedAutoStopped: Bool

    public init(
        accountID: Int64,
        accountName: String,
        participating: Bool = true,
        synced: Bool = false,
        isSyncFreshForCurrentDay: Bool = true,
        running: Bool = false,
        loginExpired: Bool = false,
        needsLogin: Bool = false,
        claiming: Bool = false,
        syncing: Bool = false,
        taskMonitorDegraded: Bool = false,
        issue: String? = nil,
        cookieMissingSummary: String? = nil,
        currentMinutes: Double = 0,
        targetMinutes: Double = 0,
        hasConfirmedProgress: Bool = false,
        claimableCount: Int = 0,
        receivedCount: Int = 0,
        totalCount: Int = 0,
        allWatchCompleted: Bool = false,
        allClaimed: Bool = false,
        configuredThreads: Int = 0,
        acceptedThreads: Int = 0,
        serverCreditRate: Double? = nil,
        completedAutoStopped: Bool = false
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.participating = participating
        self.synced = synced
        self.isSyncFreshForCurrentDay = isSyncFreshForCurrentDay
        self.running = running
        self.loginExpired = loginExpired
        self.needsLogin = needsLogin
        self.claiming = claiming
        self.syncing = syncing
        self.taskMonitorDegraded = taskMonitorDegraded
        self.issue = issue
        self.cookieMissingSummary = cookieMissingSummary
        self.currentMinutes = currentMinutes
        self.targetMinutes = targetMinutes
        self.hasConfirmedProgress = hasConfirmedProgress
        self.claimableCount = claimableCount
        self.receivedCount = receivedCount
        self.totalCount = totalCount
        self.allWatchCompleted = allWatchCompleted
        self.allClaimed = allClaimed
        self.configuredThreads = configuredThreads
        self.acceptedThreads = acceptedThreads
        self.serverCreditRate = serverCreditRate
        self.completedAutoStopped = completedAutoStopped
    }
}

public struct AccountStartPlan: Sendable, Equatable {
    public let toStart: [Int64]
    public let skippedCompleted: [Int64]

    public init(toStart: [Int64], skippedCompleted: [Int64]) {
        self.toStart = toStart
        self.skippedCompleted = skippedCompleted
    }
}

public enum SessionCompletionAction: Sendable, Equatable {
    case none
    case stopCompletedAccounts([Int64])
    case stopEntireSession
}

public struct MultiAccountProgressSummary: Sendable, Equatable {
    public let participatingCount: Int
    public let finishedClaimedCount: Int
    public let unfinishedCount: Int
    public let expiredCount: Int
    public let totalClaimableCount: Int
    public let allParticipatingClaimed: Bool
    public let allParticipatingWatchCompleted: Bool
    public let bottleneckAccount: AccountProgressInput?

    public init(
        participatingCount: Int,
        finishedClaimedCount: Int,
        unfinishedCount: Int,
        expiredCount: Int,
        totalClaimableCount: Int,
        allParticipatingClaimed: Bool,
        allParticipatingWatchCompleted: Bool,
        bottleneckAccount: AccountProgressInput?
    ) {
        self.participatingCount = participatingCount
        self.finishedClaimedCount = finishedClaimedCount
        self.unfinishedCount = unfinishedCount
        self.expiredCount = expiredCount
        self.totalClaimableCount = totalClaimableCount
        self.allParticipatingClaimed = allParticipatingClaimed
        self.allParticipatingWatchCompleted = allParticipatingWatchCompleted
        self.bottleneckAccount = bottleneckAccount
    }

    public func menuBarStatusText(
        guarding: Bool,
        selected: AccountProgressInput?,
        isWaitingForLive: Bool = false,
        networkOffline: Bool = false,
        suppressClaimableHighlight: Bool = false
    ) -> String? {
        guard guarding else { return nil }
        if networkOffline {
            return "网络断开"
        }
        if !suppressClaimableHighlight && totalClaimableCount > 0 {
            return "可领 \(totalClaimableCount)"
        }
        if isWaitingForLive {
            return "待开播"
        }
        if unfinishedCount > 0 {
            if let bottleneck = bottleneckAccount,
               bottleneck.hasConfirmedProgress,
               bottleneck.targetMinutes > 0 {
                let timeText = "\(ActivityParser.formatMinutes(bottleneck.currentMinutes))/\(ActivityParser.formatMinutes(bottleneck.targetMinutes))m"
                return unfinishedCount > 1 ? "\(timeText) · \(unfinishedCount)号" : timeText
            }
            return "挂宝中"
        }
        if let selected, selected.hasConfirmedProgress, selected.targetMinutes > 0 {
            return "\(ActivityParser.formatMinutes(selected.currentMinutes))/\(ActivityParser.formatMinutes(selected.targetMinutes))m"
        }
        return "挂宝中"
    }

    public static func quickSummary(
        for input: AccountProgressInput,
        guarding: Bool,
        suppressClaimableHighlight: Bool = false
    ) -> String {
        if input.loginExpired || input.needsLogin {
            return "登录已过期"
        }
        if let missing = input.cookieMissingSummary, !missing.isEmpty {
            return missing
        }
        if input.completedAutoStopped {
            return "已自动停止"
        }
        if !suppressClaimableHighlight && input.claimableCount > 0 {
            return "\(input.claimableCount) 项可领"
        }
        if !suppressClaimableHighlight && input.claiming {
            return "正在领奖…"
        }
        if input.synced && input.isSyncFreshForCurrentDay && input.allClaimed {
            return "已领完"
        }
        if input.hasConfirmedProgress && input.targetMinutes > 0 {
            return "\(ActivityParser.formatMinutes(input.currentMinutes))/\(ActivityParser.formatMinutes(input.targetMinutes))m"
        }
        if input.syncing {
            return "正在同步奖励进度…"
        }
        if let issue = input.issue, !issue.isEmpty {
            return issue
        }
        if input.synced {
            return "已同步"
        }
        if guarding && input.running {
            return "挂宝中"
        }
        return input.participating ? "待同步" : "未加入"
    }
}

public enum MultiAccountProgressEvaluator: Sendable {
    public static func summarize(_ accounts: [AccountProgressInput]) -> MultiAccountProgressSummary {
        let participating = accounts.filter(\.participating)
        let expiredCount = participating.filter { $0.loginExpired || $0.needsLogin }.count
        let totalClaimableCount = participating.reduce(0) { $0 + max(0, $1.claimableCount) }

        let finishedClaimed = participating.filter(isFinishedAndClaimed)
        let unfinished = participating.filter {
            !isFinishedAndClaimed($0) && !$0.loginExpired && !$0.needsLogin && !$0.completedAutoStopped
        }

        let allParticipatingClaimed = !participating.isEmpty && participating.allSatisfy(isFinishedAndClaimed)
        let allParticipatingWatchCompleted = !participating.isEmpty && participating.allSatisfy {
            $0.completedAutoStopped || ($0.synced && $0.isSyncFreshForCurrentDay && $0.allWatchCompleted)
        }

        let bottleneck = selectBottleneckAccount(from: unfinished)

        return MultiAccountProgressSummary(
            participatingCount: participating.count,
            finishedClaimedCount: finishedClaimed.count,
            unfinishedCount: unfinished.count,
            expiredCount: expiredCount,
            totalClaimableCount: totalClaimableCount,
            allParticipatingClaimed: allParticipatingClaimed,
            allParticipatingWatchCompleted: allParticipatingWatchCompleted,
            bottleneckAccount: bottleneck
        )
    }

    public static func accountsToStart(
        _ accounts: [AccountProgressInput],
        autoStopWhenCompleted: Bool,
        ignoreAutoStopForSession: Bool
    ) -> AccountStartPlan {
        let participating = accounts.filter(\.participating)
        guard autoStopWhenCompleted && !ignoreAutoStopForSession else {
            return AccountStartPlan(toStart: participating.map(\.accountID), skippedCompleted: [])
        }

        let completed = participating.filter(isSkippableCompletedForStart)
        let unfinished = participating.filter { !isSkippableCompletedForStart($0) }
        if unfinished.isEmpty {
            return AccountStartPlan(toStart: participating.map(\.accountID), skippedCompleted: [])
        }
        return AccountStartPlan(
            toStart: unfinished.map(\.accountID),
            skippedCompleted: completed.map(\.accountID)
        )
    }

    public static func evaluateActiveSession(
        _ accounts: [AccountProgressInput],
        autoStopWhenCompleted: Bool,
        ignoreAutoStopForSession: Bool
    ) -> SessionCompletionAction {
        guard autoStopWhenCompleted && !ignoreAutoStopForSession else {
            return .none
        }
        let active = accounts.filter {
            $0.participating && !$0.loginExpired && !$0.completedAutoStopped && $0.running
        }
        guard !active.isEmpty else {
            return .none
        }

        let completed = active.filter {
            $0.synced
                && $0.isSyncFreshForCurrentDay
                && !$0.taskMonitorDegraded
                && $0.allClaimed
                && $0.claimableCount == 0
                && !$0.claiming
        }
        guard !completed.isEmpty else {
            return .none
        }
        if completed.count == active.count {
            return .stopEntireSession
        }
        return .stopCompletedAccounts(completed.map(\.accountID))
    }

    private static func isFinishedAndClaimed(_ account: AccountProgressInput) -> Bool {
        if account.completedAutoStopped { return true }
        return account.synced
            && account.isSyncFreshForCurrentDay
            && account.allClaimed
            && account.claimableCount == 0
            && !account.claiming
    }

    private static func isSkippableCompletedForStart(_ account: AccountProgressInput) -> Bool {
        account.synced
            && account.isSyncFreshForCurrentDay
            && account.allClaimed
            && account.claimableCount == 0
            && !account.claiming
            && !account.taskMonitorDegraded
    }

    private static func selectBottleneckAccount(from unfinished: [AccountProgressInput]) -> AccountProgressInput? {
        guard !unfinished.isEmpty else { return nil }
        let confirmed = unfinished.filter { $0.hasConfirmedProgress && $0.targetMinutes > 0 }
        guard !confirmed.isEmpty else {
            return unfinished.first
        }
        return confirmed.min { lhs, rhs in
            let lhsRatio = lhs.currentMinutes / lhs.targetMinutes
            let rhsRatio = rhs.currentMinutes / rhs.targetMinutes
            if abs(lhsRatio - rhsRatio) > 1e-9 {
                return lhsRatio < rhsRatio
            }
            let lhsRemaining = max(0, lhs.targetMinutes - lhs.currentMinutes)
            let rhsRemaining = max(0, rhs.targetMinutes - rhs.currentMinutes)
            if abs(lhsRemaining - rhsRemaining) > 1e-9 {
                return lhsRemaining > rhsRemaining
            }
            return lhs.accountID < rhs.accountID
        }
    }
}

public struct WatchETAEstimate: Sendable, Equatable {
    public let remainingWatchMinutes: Double
    public let effectiveCreditRate: Double
    public let estimatedRealMinutes: Double
    public let estimatedCompletionDate: Date
    public let isEstimatedFromBaseline: Bool

    public init(
        remainingWatchMinutes: Double,
        effectiveCreditRate: Double,
        estimatedRealMinutes: Double,
        estimatedCompletionDate: Date,
        isEstimatedFromBaseline: Bool
    ) {
        self.remainingWatchMinutes = remainingWatchMinutes
        self.effectiveCreditRate = effectiveCreditRate
        self.estimatedRealMinutes = estimatedRealMinutes
        self.estimatedCompletionDate = estimatedCompletionDate
        self.isEstimatedFromBaseline = isEstimatedFromBaseline
    }

    public var formattedRemainingText: String {
        let rounded = Int(estimatedRealMinutes.rounded())
        if rounded <= 0 {
            return "不到 1 分钟"
        }
        if rounded < 60 {
            return "约 \(rounded) 分钟"
        }
        let hours = rounded / 60
        let mins = rounded % 60
        if mins == 0 {
            return "约 \(hours) 小时"
        }
        return "约 \(hours) 小时 \(mins) 分钟"
    }

    public var formattedCompletionClock: String {
        formattedCompletionClock(in: .current)
    }

    public func formattedCompletionClock(in timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.hour, .minute], from: estimatedCompletionDate)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    public var summaryText: String {
        if isEstimatedFromBaseline {
            return "按 1x 估算还需\(formattedRemainingText)（~\(formattedCompletionClock)）"
        }
        return "预计还需\(formattedRemainingText)（~\(formattedCompletionClock)）"
    }
}

public enum WatchETACalculator: Sendable {
    public static let minValidCreditRate: Double = 0.05
    public static let maxValidCreditRate: Double = 500.0

    public static func isValidRate(_ rate: Double?) -> Bool {
        guard let rate, rate.isFinite else { return false }
        return rate > minValidCreditRate && rate < maxValidCreditRate
    }

    public static func estimate(
        remainingWatchMinutes: Double,
        serverCreditRate: Double?,
        allowBaselineFallback: Bool = false,
        now: Date = Date()
    ) -> WatchETAEstimate? {
        guard remainingWatchMinutes.isFinite, remainingWatchMinutes > 0 else { return nil }

        let effectiveRate: Double
        let fromBaseline: Bool
        if let rate = serverCreditRate, isValidRate(rate) {
            effectiveRate = rate
            fromBaseline = false
        } else if allowBaselineFallback {
            effectiveRate = 1.0
            fromBaseline = true
        } else {
            return nil
        }

        let estimatedMinutes = remainingWatchMinutes / effectiveRate
        guard estimatedMinutes.isFinite, estimatedMinutes >= 0 else { return nil }
        let completionDate = now.addingTimeInterval(estimatedMinutes * 60.0)
        return WatchETAEstimate(
            remainingWatchMinutes: remainingWatchMinutes,
            effectiveCreditRate: effectiveRate,
            estimatedRealMinutes: estimatedMinutes,
            estimatedCompletionDate: completionDate,
            isEstimatedFromBaseline: fromBaseline
        )
    }

    public static func estimate(
        currentMinutes: Double,
        targetMinutes: Double,
        serverCreditRate: Double?,
        allowBaselineFallback: Bool = false,
        now: Date = Date()
    ) -> WatchETAEstimate? {
        guard currentMinutes.isFinite, targetMinutes.isFinite, targetMinutes > 0 else { return nil }
        let remaining = targetMinutes - currentMinutes
        return estimate(
            remainingWatchMinutes: remaining,
            serverCreditRate: serverCreditRate,
            allowBaselineFallback: allowBaselineFallback,
            now: now
        )
    }
}

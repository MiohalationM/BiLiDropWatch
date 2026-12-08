import Foundation

/// Inputs required to resolve the dashboard and menu bar primary/secondary actions deterministically.
public struct GuardActionInput: Sendable, Equatable {
    public let accountCount: Int
    public let guarding: Bool
    public let selectedAccountNeedsLogin: Bool
    public let selectedAccountAllClaimed: Bool
    public let allParticipatingClaimed: Bool
    public let allParticipatingWatchCompleted: Bool
    public let unfinishedParticipatingCount: Int
    public let claimableCount: Int
    public let isClaiming: Bool
    public let autoStopWhenCompleted: Bool
    public let allParticipatingNeedLogin: Bool
    public let roomIsOffline: Bool
    /// When true during active guarding, background auto-claim is handling claimable tiers silently so the hero bar stays stable.
    public let suppressSecondaryClaimButton: Bool

    public init(
        accountCount: Int,
        guarding: Bool,
        selectedAccountNeedsLogin: Bool,
        selectedAccountAllClaimed: Bool,
        allParticipatingClaimed: Bool,
        allParticipatingWatchCompleted: Bool,
        unfinishedParticipatingCount: Int,
        claimableCount: Int,
        isClaiming: Bool,
        autoStopWhenCompleted: Bool,
        allParticipatingNeedLogin: Bool? = nil,
        roomIsOffline: Bool = false,
        suppressSecondaryClaimButton: Bool = false
    ) {
        self.accountCount = accountCount
        self.guarding = guarding
        self.selectedAccountNeedsLogin = selectedAccountNeedsLogin
        self.selectedAccountAllClaimed = selectedAccountAllClaimed
        self.allParticipatingClaimed = allParticipatingClaimed
        self.allParticipatingWatchCompleted = allParticipatingWatchCompleted
        self.unfinishedParticipatingCount = unfinishedParticipatingCount
        self.claimableCount = claimableCount
        self.isClaiming = isClaiming
        self.autoStopWhenCompleted = autoStopWhenCompleted
        self.allParticipatingNeedLogin = allParticipatingNeedLogin ?? (selectedAccountNeedsLogin && accountCount <= 1)
        self.roomIsOffline = roomIsOffline
        self.suppressSecondaryClaimButton = suppressSecondaryClaimButton
    }
}

public enum GuardPrimaryAction: Sendable, Equatable {
    case signIn
    case relogin
    case stopGuard
    case claimAllPrimary(count: Int, claiming: Bool)
    case completedResting
    case standbyWatch
    case startGuard(remainingAccounts: Int?)
}

public struct GuardActionPresentation: Sendable, Equatable {
    public let primary: GuardPrimaryAction
    /// Non-nil only when a secondary claim button should be visible alongside the primary action.
    public let secondaryClaimCount: Int?
    public let isClaimingSecondary: Bool
    /// True when the hero overflow menu should offer a force-start escape hatch.
    public let showForceStartMenuAction: Bool
    /// True when all participating accounts have claimed everything for the active stage and guarding is idle.
    public let showsCompletedBadge: Bool
    /// True when the target room is known and currently offline (not live), so idle start CTA can label waiting-for-live mode.
    public let roomIsOffline: Bool

    public init(
        primary: GuardPrimaryAction,
        secondaryClaimCount: Int? = nil,
        isClaimingSecondary: Bool = false,
        showForceStartMenuAction: Bool = false,
        showsCompletedBadge: Bool = false,
        roomIsOffline: Bool = false
    ) {
        self.primary = primary
        self.secondaryClaimCount = secondaryClaimCount
        self.isClaimingSecondary = isClaimingSecondary
        self.showForceStartMenuAction = showForceStartMenuAction
        self.showsCompletedBadge = showsCompletedBadge
        self.roomIsOffline = roomIsOffline
    }
}

public struct UpcomingStageInfo: Sendable, Equatable {
    public let label: String
    public let startTimestamp: TimeInterval
    public let formattedStartTime: String

    public init(label: String, startTimestamp: TimeInterval, formattedStartTime: String) {
        self.label = label
        self.startTimestamp = startTimestamp
        self.formattedStartTime = formattedStartTime
    }
}

public enum GuardActionResolver: Sendable {
    public static func resolve(_ input: GuardActionInput) -> GuardActionPresentation {
        if input.accountCount <= 0 {
            return GuardActionPresentation(primary: .signIn, roomIsOffline: input.roomIsOffline)
        }

        if input.guarding {
            let showClaim = !input.suppressSecondaryClaimButton && (input.claimableCount > 0 || input.isClaiming)
            return GuardActionPresentation(
                primary: .stopGuard,
                secondaryClaimCount: showClaim ? input.claimableCount : nil,
                isClaimingSecondary: input.isClaiming,
                roomIsOffline: input.roomIsOffline
            )
        }

        if input.allParticipatingNeedLogin
            || (input.selectedAccountNeedsLogin && input.unfinishedParticipatingCount == 0) {
            return GuardActionPresentation(primary: .relogin, roomIsOffline: input.roomIsOffline)
        }

        if input.allParticipatingWatchCompleted && (input.claimableCount > 0 || input.isClaiming) {
            return GuardActionPresentation(
                primary: .claimAllPrimary(count: input.claimableCount, claiming: input.isClaiming),
                roomIsOffline: input.roomIsOffline
            )
        }

        if input.allParticipatingClaimed && input.claimableCount == 0 && !input.isClaiming {
            if input.autoStopWhenCompleted {
                return GuardActionPresentation(
                    primary: .completedResting,
                    showForceStartMenuAction: true,
                    showsCompletedBadge: true,
                    roomIsOffline: input.roomIsOffline
                )
            } else {
                return GuardActionPresentation(
                    primary: .standbyWatch,
                    showsCompletedBadge: true,
                    roomIsOffline: input.roomIsOffline
                )
            }
        }

        // No healthy unfinished participating accounts remain and not all participating accounts are claimed:
        // do not fall through to `.startGuard` when the remaining participating accounts need re-login.
        if input.unfinishedParticipatingCount == 0 {
            if input.claimableCount > 0 || input.isClaiming {
                return GuardActionPresentation(
                    primary: .claimAllPrimary(count: input.claimableCount, claiming: input.isClaiming),
                    roomIsOffline: input.roomIsOffline
                )
            }
            return GuardActionPresentation(primary: .relogin, roomIsOffline: input.roomIsOffline)
        }

        let remainingAccounts = ((input.selectedAccountAllClaimed || input.selectedAccountNeedsLogin) && input.unfinishedParticipatingCount > 0)
            ? input.unfinishedParticipatingCount
            : nil
        let showClaim = input.claimableCount > 0 || input.isClaiming
        return GuardActionPresentation(
            primary: .startGuard(remainingAccounts: remainingAccounts),
            secondaryClaimCount: showClaim ? input.claimableCount : nil,
            isClaimingSecondary: input.isClaiming,
            roomIsOffline: input.roomIsOffline
        )
    }

    /// Finds the earliest future stage (e.g., DAY3) after `now` and formats its UTC+8 start time.
    public static func nextUpcomingStage(
        from stages: [TaskStageGroup],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> UpcomingStageInfo? {
        guard let next = stages
            .filter({ !$0.isFocused && ($0.activeStart ?? 0) > now })
            .min(by: { ($0.activeStart ?? .greatestFiniteMagnitude) < ($1.activeStart ?? .greatestFiniteMagnitude) }),
              let start = next.activeStart else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ActivityParser.bilibiliTimeZone
        let date = Date(timeIntervalSince1970: start)
        let components = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let dateText = String(format: "%d月%d日", components.month ?? 0, components.day ?? 0)
        let hasOnlyCalendarDate = next.nodes.contains(where: \.usesCalendarSchedule)
        let formatted = hasOnlyCalendarDate
            ? dateText
            : dateText + String(format: " %02d:%02d", components.hour ?? 0, components.minute ?? 0)
        return UpcomingStageInfo(label: next.label, startTimestamp: start, formattedStartTime: formatted)
    }
}

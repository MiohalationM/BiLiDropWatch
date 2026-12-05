import Foundation

public struct IdleSyncAccountState: Sendable, Equatable {
    public let syncedInCurrentScope: Bool
    public let isFreshForCurrentDay: Bool
    public let lastSync: Date?
    public let lastAttemptAt: Date?
    public let hasIssue: Bool
    public let needsLogin: Bool

    public init(
        syncedInCurrentScope: Bool,
        isFreshForCurrentDay: Bool,
        lastSync: Date?,
        lastAttemptAt: Date?,
        hasIssue: Bool,
        needsLogin: Bool
    ) {
        self.syncedInCurrentScope = syncedInCurrentScope
        self.isFreshForCurrentDay = isFreshForCurrentDay
        self.lastSync = lastSync
        self.lastAttemptAt = lastAttemptAt
        self.hasIssue = hasIssue
        self.needsLogin = needsLogin
    }
}

public enum IdleRefreshAction: Sendable, Equatable {
    case none
    case startNow
    case queueFollowUp
}

public enum IdleRefreshPlanner: Sendable {
    public static func decide(
        targetAccountIDs: [Int64],
        states: [Int64: IdleSyncAccountState],
        now: Date,
        staleInterval: TimeInterval,
        refreshing: Bool,
        inFlightAccountIDs: Set<Int64>,
        inFlightScopeMatches: Bool,
        roomInfoAvailable: Bool = true
    ) -> IdleRefreshAction {
        var seen = Set<Int64>()
        var needingRefresh: [Int64] = []
        for uid in targetAccountIDs where seen.insert(uid).inserted {
            guard let state = states[uid] else {
                needingRefresh.append(uid)
                continue
            }
            if state.needsLogin {
                continue
            }
            if state.syncedInCurrentScope {
                if !state.isFreshForCurrentDay {
                    needingRefresh.append(uid)
                    continue
                }
                if let lastSync = state.lastSync, now.timeIntervalSince(lastSync) >= staleInterval {
                    needingRefresh.append(uid)
                }
                continue
            }
            if let lastAttempt = state.lastAttemptAt {
                if now.timeIntervalSince(lastAttempt) >= staleInterval {
                    needingRefresh.append(uid)
                }
            } else {
                needingRefresh.append(uid)
            }
        }

        let needsRoomInfoRefresh = !roomInfoAvailable
        guard !needingRefresh.isEmpty || needsRoomInfoRefresh else {
            return .none
        }
        guard refreshing else {
            return .startNow
        }
        if inFlightScopeMatches && needingRefresh.allSatisfy({ inFlightAccountIDs.contains($0) }) {
            return .none
        }
        return .queueFollowUp
    }
}

public enum AccountPolling {
    public static func run<Output: Sendable>(
        accounts: [Int64],
        limit: Int = 4,
        fetch: @escaping @Sendable (Int64) async -> Output,
        receive: @MainActor (Int64, Output) -> Void
    ) async {
        var seen = Set<Int64>()
        var pending = accounts.filter { seen.insert($0).inserted }.makeIterator()
        await withTaskGroup(of: (Int64, Output).self) { group in
            for _ in 0..<min(max(1, limit), accounts.count) {
                guard let id = pending.next() else { break }
                if !group.addTaskUnlessCancelled(operation: { (id, await fetch(id)) }) { break }
            }
            while let (id, result) = await group.next() {
                guard !Task.isCancelled else { return }
                await receive(id, result)
                if let next = pending.next() {
                    _ = group.addTaskUnlessCancelled { (next, await fetch(next)) }
                }
            }
        }
    }
}

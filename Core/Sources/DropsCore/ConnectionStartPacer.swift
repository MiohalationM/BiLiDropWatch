import Foundation

/// Spaces out new handshakes without waiting for earlier handshakes to finish.
actor ConnectionStartPacer {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let interval: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let sleep: LiveWatcher.Sleeper
    private var waiters: [Int64: [Waiter]] = [:]
    private var readyAccounts: [Int64] = []
    private var draining = false
    private var lastStart: TimeInterval?

    init(
        interval: TimeInterval,
        now: @escaping @Sendable () -> TimeInterval,
        sleep: @escaping LiveWatcher.Sleeper
    ) {
        self.interval = interval
        self.now = now
        self.sleep = sleep
    }

    func waitForTurn(accountID: Int64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                if waiters[accountID] == nil { readyAccounts.append(accountID) }
                waiters[accountID, default: []].append(Waiter(id: id, continuation: continuation))
                if !draining {
                    draining = true
                    Task { await drain() }
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancel(id, accountID: accountID) }
        }
    }

    private func cancel(_ id: UUID, accountID: Int64) {
        guard let index = waiters[accountID]?.firstIndex(where: { $0.id == id }),
              let waiter = waiters[accountID]?.remove(at: index) else { return }
        if waiters[accountID]?.isEmpty == true {
            waiters.removeValue(forKey: accountID)
            readyAccounts.removeAll { $0 == accountID }
        }
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func drain() async {
        defer { draining = false }
        while !readyAccounts.isEmpty {
            if let lastStart {
                let delay = lastStart + interval - now()
                if delay > 0 {
                    do {
                        try await sleep(delay)
                    } catch {
                        let pending = waiters.values
                        waiters.removeAll()
                        readyAccounts.removeAll()
                        for queue in pending {
                            for waiter in queue { waiter.continuation.resume(throwing: error) }
                        }
                        return
                    }
                }
            }
            guard !readyAccounts.isEmpty else { return }
            let accountID = readyAccounts.removeFirst()
            guard let waiter = waiters[accountID]?.removeFirst() else { continue }
            if waiters[accountID]?.isEmpty == true {
                waiters.removeValue(forKey: accountID)
            } else {
                readyAccounts.append(accountID)
            }
            lastStart = now()
            waiter.continuation.resume()
        }
    }
}

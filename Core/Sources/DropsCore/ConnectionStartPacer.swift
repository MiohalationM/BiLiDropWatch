import Foundation

/// Spaces out new handshakes without waiting for earlier handshakes to finish.
actor ConnectionStartPacer {
    private struct WaiterEntry {
        let generation: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct AccountQueue {
        private var order: [UUID] = []
        private var head: Int = 0
        private var byID: [UUID: WaiterEntry] = [:]

        var isEmpty: Bool { byID.isEmpty }
        var count: Int { byID.count }

        mutating func enqueue(id: UUID, generation: UInt64, continuation: CheckedContinuation<Void, any Error>) {
            order.append(id)
            byID[id] = WaiterEntry(generation: generation, continuation: continuation)
        }

        mutating func remove(id: UUID) -> CheckedContinuation<Void, any Error>? {
            guard let entry = byID.removeValue(forKey: id) else { return nil }
            if byID.isEmpty {
                order.removeAll(keepingCapacity: false)
                head = 0
            } else {
                compactHeadIfNeeded()
            }
            return entry.continuation
        }

        mutating func popFirst() -> CheckedContinuation<Void, any Error>? {
            while head < order.count {
                let id = order[head]
                head += 1
                if let entry = byID.removeValue(forKey: id) {
                    if byID.isEmpty {
                        order.removeAll(keepingCapacity: false)
                        head = 0
                    } else {
                        compactHeadIfNeeded()
                    }
                    return entry.continuation
                }
            }
            order.removeAll(keepingCapacity: false)
            head = 0
            return nil
        }

        mutating func drainAll(upToGeneration: UInt64? = nil) -> [CheckedContinuation<Void, any Error>] {
            var results: [CheckedContinuation<Void, any Error>] = []
            if let maxGen = upToGeneration {
                var remainingOrder: [UUID] = []
                remainingOrder.reserveCapacity(byID.count)
                while head < order.count {
                    let id = order[head]
                    head += 1
                    guard let entry = byID[id] else { continue }
                    if entry.generation <= maxGen {
                        byID.removeValue(forKey: id)
                        results.append(entry.continuation)
                    } else {
                        remainingOrder.append(id)
                    }
                }
                order = remainingOrder
                head = 0
                return results
            }
            results.reserveCapacity(byID.count)
            while head < order.count {
                let id = order[head]
                head += 1
                if let entry = byID.removeValue(forKey: id) {
                    results.append(entry.continuation)
                }
            }
            order.removeAll(keepingCapacity: false)
            head = 0
            return results
        }

        private mutating func compactHeadIfNeeded() {
            if head >= 64 && head * 2 >= order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }

    private let interval: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let sleep: LiveWatcher.Sleeper
    private var waiters: [Int64: AccountQueue] = [:]
    private var readyAccounts: [Int64] = []
    private var readyHead: Int = 0
    private var readyAccountSet: Set<Int64> = []
    private var drainTask: Task<Void, Never>?
    private var drainGeneration: UInt64 = 0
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

    var hasActiveDrainTask: Bool { drainTask != nil }
    var totalPendingWaiters: Int { waiters.values.reduce(0) { $0 + $1.count } }

    func waitForTurn(accountID: Int64, generation: UInt64 = 0) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                if readyAccountSet.insert(accountID).inserted {
                    readyAccounts.append(accountID)
                }
                waiters[accountID, default: AccountQueue()].enqueue(
                    id: id,
                    generation: generation,
                    continuation: continuation
                )
                startDrainIfNeeded()
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancel(id, accountID: accountID) }
        }
    }

    func cancelAll(accountID: Int64, upToGeneration: UInt64? = nil) {
        guard var queue = waiters[accountID] else { return }
        let pending = queue.drainAll(upToGeneration: upToGeneration)
        if queue.isEmpty {
            waiters.removeValue(forKey: accountID)
            readyAccountSet.remove(accountID)
        } else {
            waiters[accountID] = queue
        }
        if waiters.isEmpty {
            clearReadyQueueAndCancelDrain()
        }
        for continuation in pending {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func cancel(_ id: UUID, accountID: Int64) {
        guard var queue = waiters[accountID],
              let continuation = queue.remove(id: id) else { return }
        if queue.isEmpty {
            waiters.removeValue(forKey: accountID)
            readyAccountSet.remove(accountID)
            if waiters.isEmpty {
                clearReadyQueueAndCancelDrain()
            }
        } else {
            waiters[accountID] = queue
        }
        continuation.resume(throwing: CancellationError())
    }

    private func startDrainIfNeeded() {
        guard drainTask == nil, !waiters.isEmpty else { return }
        drainGeneration &+= 1
        let gen = drainGeneration
        drainTask = Task { [weak self] in
            await self?.drain(generation: gen)
        }
    }

    private func clearReadyQueueAndCancelDrain() {
        readyAccounts.removeAll(keepingCapacity: false)
        readyHead = 0
        readyAccountSet.removeAll()
        drainGeneration &+= 1
        drainTask?.cancel()
        drainTask = nil
    }

    private func popNextReadyAccount() -> Int64? {
        while readyHead < readyAccounts.count {
            let accountID = readyAccounts[readyHead]
            readyHead += 1
            if readyHead >= 64 && readyHead * 2 >= readyAccounts.count {
                readyAccounts.removeFirst(readyHead)
                readyHead = 0
            }
            if readyAccountSet.contains(accountID), waiters[accountID]?.isEmpty == false {
                return accountID
            }
        }
        readyAccounts.removeAll(keepingCapacity: false)
        readyHead = 0
        return nil
    }

    private func drain(generation: UInt64) async {
        defer {
            if drainGeneration == generation {
                drainTask = nil
            }
        }
        while !Task.isCancelled && drainGeneration == generation && !waiters.isEmpty {
            if let lastStart {
                let delay = lastStart + interval - now()
                if delay > 0 {
                    do {
                        try await sleep(delay)
                    } catch {
                        guard drainGeneration == generation else { return }
                        if error is CancellationError || Task.isCancelled {
                            if waiters.isEmpty { return }
                            continue
                        }
                        let allQueues = Array(waiters.values)
                        waiters.removeAll()
                        readyAccounts.removeAll(keepingCapacity: false)
                        readyHead = 0
                        readyAccountSet.removeAll()
                        for var q in allQueues {
                            for cont in q.drainAll() {
                                cont.resume(throwing: error)
                            }
                        }
                        return
                    }
                }
            }
            guard !Task.isCancelled && drainGeneration == generation else { return }
            guard let accountID = popNextReadyAccount(),
                  var queue = waiters[accountID],
                  let continuation = queue.popFirst() else {
                if waiters.isEmpty {
                    clearReadyQueueAndCancelDrain()
                    return
                }
                continue
            }
            if queue.isEmpty {
                waiters.removeValue(forKey: accountID)
                readyAccountSet.remove(accountID)
            } else {
                waiters[accountID] = queue
                readyAccounts.append(accountID)
            }
            lastStart = now()
            continuation.resume()
        }
    }
}

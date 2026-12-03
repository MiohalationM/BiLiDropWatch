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

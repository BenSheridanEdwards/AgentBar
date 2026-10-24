import Foundation

/// Unstructured work lets the response deadline finish even when shared usage ignores waiter cancellation.
/// The cache owns the fetch lifetime; cancelling a waiter must not cancel that fetch.
actor OperationDeadline<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func run(
        timeout: TimeInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
        timeoutValue: @escaping @Sendable () -> Value,
        operation: @escaping @Sendable () async -> Value) async -> Value
    {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.work = Task { await self.finish(operation()) }
            self.timer = Task {
                do {
                    try await sleep(timeout)
                    self.finish(timeoutValue())
                } catch {
                    // The response arrived before its deadline.
                }
            }
        }
    }

    private func finish(_ response: Value) {
        guard let continuation else { return }
        self.continuation = nil
        self.timer?.cancel()
        self.timer = nil
        self.work?.cancel()
        self.work = nil
        continuation.resume(returning: response)
    }
}

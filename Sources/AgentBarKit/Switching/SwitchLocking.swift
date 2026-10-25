import Foundation

public protocol SwitchLocking: Sendable {
    func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
}

/// Serializes suspended switch transactions without accessing any machine state.
public actor InMemorySwitchLock: SwitchLocking {
    private struct Waiter {
        let id: UUID
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Bool, Never>
        let expiry: Task<Void, Never>
    }

    private var held = false
    private var waiters: [Waiter] = []

    public init() {}

    public func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        if self.held {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            guard await self.waitForTurn(until: deadline) else {
                throw SwitchRefusal(code: .lockBusy, detail: "Another Agent Bar switch is in progress; retry shortly")
            }
            guard !Task.isCancelled else {
                self.release()
                throw SwitchRefusal(code: .lockBusy, detail: "Account switch lock is unavailable")
            }
        } else {
            self.held = true
        }
        defer { self.release() }
        return try await body()
    }

    private func waitForTurn(until deadline: ContinuousClock.Instant) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, ContinuousClock.now < deadline else {
                    continuation.resume(returning: false)
                    return
                }
                let expiry = Task {
                    do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                    self.refuseWaiter(id)
                }
                self.waiters.append(Waiter(
                    id: id, deadline: deadline, continuation: continuation, expiry: expiry))
            }
        } onCancel: {
            Task { await self.refuseWaiter(id) }
        }
    }

    private func refuseWaiter(_ id: UUID) {
        guard let index = self.waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = self.waiters.remove(at: index)
        waiter.expiry.cancel()
        waiter.continuation.resume(returning: false)
    }

    private func release() {
        // Transfer ownership directly: polling leaves an unlocked gap for every suspended
        // transaction and consumes the acquisition budget even when the lock is mostly idle.
        while !self.waiters.isEmpty {
            let waiter = self.waiters.removeFirst()
            waiter.expiry.cancel()
            guard ContinuousClock.now < waiter.deadline else {
                waiter.continuation.resume(returning: false)
                continue
            }
            waiter.continuation.resume(returning: true)
            return
        }
        self.held = false
    }
}

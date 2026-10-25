import AgentBarKit
import Foundation
import Testing

struct InMemorySwitchLockTests {
    @Test
    func `a cancelled caller still executes when the lock is free`() async throws {
        let lock = InMemorySwitchLock()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await lock.withSwitchLock(timeout: .zero) { () throws(SwitchRefusal) in
                #expect(Task.isCancelled)
                return 42
            }
        }

        #expect(try await caller.value == 42)
        let available = try await lock.withSwitchLock(timeout: .zero) { () throws(SwitchRefusal) in true }
        #expect(available)
    }

    @Test
    func `fifty suspended transactions hand off within the existing lock budget`() async throws {
        let lock = InMemorySwitchLock()
        let completed = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    try await lock.withSwitchLock(timeout: .milliseconds(500)) {
                        () async throws(SwitchRefusal) -> Int in
                        // A suspended owner makes every contender observe the held lock. Unlock must
                        // wake its successor, rather than leave the free lock idle until a polling tick.
                        do { try await Task.sleep(for: .milliseconds(1)) } catch {
                            throw SwitchRefusal(code: .adapterFailed, detail: "Fixture transaction cancelled")
                        }
                        return 1
                    }
                }
            }
            var completed = 0
            for try await count in group {
                completed += count
            }
            return completed
        }
        #expect(completed == 50)
    }

    @Test
    func `a waiting transaction expires without entering the held lock`() async throws {
        let lock = InMemorySwitchLock()
        let gate = SwitchLockGate()
        let holder = Task {
            try await lock.withSwitchLock(timeout: .milliseconds(500)) { () async throws(SwitchRefusal) in
                await gate.suspend()
            }
        }
        await gate.waitUntilSuspended()
        do {
            try await lock.withSwitchLock(timeout: .milliseconds(25)) { () async throws(SwitchRefusal) in
                Issue.record("An expired waiter must not enter the held lock")
            }
            Issue.record("The held lock must refuse a waiter whose deadline has elapsed")
        } catch {
            #expect(error.code == .lockBusy)
        }
        await gate.release()
        try await holder.value
        let available = try await lock.withSwitchLock(timeout: .zero) { () throws(SwitchRefusal) in true }
        #expect(available)
    }

    @Test
    func `a cancelled waiter cannot consume the next lock handoff`() async throws {
        let lock = InMemorySwitchLock()
        let gate = SwitchLockGate()
        let holder = Task {
            try await lock.withSwitchLock(timeout: .milliseconds(500)) { () async throws(SwitchRefusal) in
                await gate.suspend()
            }
        }
        await gate.waitUntilSuspended()
        let waiter = Task {
            try await lock.withSwitchLock(timeout: .milliseconds(500)) { () throws(SwitchRefusal) in
                Issue.record("A cancelled waiter must not execute its transaction")
            }
        }
        waiter.cancel()
        do {
            try await waiter.value
            Issue.record("The cancelled waiter must be refused")
        } catch {
            #expect((error as? SwitchRefusal)?.code == .lockBusy)
        }
        await gate.release()
        try await holder.value
        let available = try await lock.withSwitchLock(timeout: .zero) { () throws(SwitchRefusal) in true }
        #expect(available)
    }
}

private actor SwitchLockGate {
    private var suspended: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.suspended = continuation
            self.observer?.resume()
            self.observer = nil
        }
    }

    func waitUntilSuspended() async {
        if self.suspended != nil { return }
        await withCheckedContinuation { self.observer = $0 }
    }

    func release() {
        self.suspended?.resume()
        self.suspended = nil
    }
}

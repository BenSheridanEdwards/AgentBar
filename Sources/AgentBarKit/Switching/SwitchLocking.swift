import Foundation

public protocol SwitchLocking: Sendable {
    func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
}

/// Serializes suspended switch transactions without accessing any machine state.
public actor InMemorySwitchLock: SwitchLocking {
    private var held = false

    public init() {}

    public func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while self.held {
            guard clock.now < deadline, !Task.isCancelled else {
                throw SwitchRefusal(code: .lockBusy, detail: "Another Agent Bar switch is in progress; retry shortly")
            }
            do {
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(25))))
            } catch {
                throw SwitchRefusal(code: .lockBusy, detail: "Account switch lock is unavailable")
            }
        }
        self.held = true
        defer { self.held = false }
        return try await body()
    }
}

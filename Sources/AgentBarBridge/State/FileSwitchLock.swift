import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A bounded, cross-process lock. Lock files are never unlinked, so waiting writers share the same inode.
public struct FileSwitchLock: SwitchLocking {
    private let fileURL: URL
    @TaskLocal private static var held: [Ownership] = []

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        let path = PrivateFile.canonicalPath(for: self.fileURL)
        if Self.held.contains(where: { $0.isOwnedByCurrentTask(path: path) }) { return try await body() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let descriptor = try await self.open(clock: clock, deadline: deadline)
        defer { _ = close(descriptor) }
        try await Self.acquire(descriptor, clock: clock, deadline: deadline)
        defer { _ = flock(descriptor, LOCK_UN) }
        do { try PrivateFile.validate(descriptor, at: self.fileURL) } catch { throw Self.unavailable }
        let ownership = Ownership(path: path)
        defer { ownership.invalidate() }
        do {
            return try await Self.$held.withValue(Self.held + [ownership]) { try await body() }
        } catch let refusal as SwitchRefusal {
            throw refusal
        } catch { throw Self.unavailable }
    }

    private func open(clock: ContinuousClock, deadline: ContinuousClock.Instant) async throws(SwitchRefusal) -> Int32 {
        while !Task.isCancelled {
            do {
                guard let descriptor = try PrivateFile.openFile(at: self.fileURL, flags: O_RDWR | O_CREAT) else {
                    throw PrivateFile.Failure.unavailable
                }
                return descriptor
            } catch PrivateFile.Failure.creationRace {
                // Concurrent creation can report ENOENT even with a linked, validated parent directory.
                // Reopen and revalidate every component on retry; never extend the original lock budget.
                guard clock.now < deadline else { throw Self.unavailable }
                try await Self.pause(clock: clock, deadline: deadline)
                guard clock.now < deadline else { throw Self.unavailable }
            } catch { throw Self.unavailable }
        }
        throw Self.unavailable
    }

    private static func acquire(
        _ descriptor: Int32, clock: ContinuousClock, deadline: ContinuousClock.Instant) async throws(SwitchRefusal)
    {
        while !Task.isCancelled {
            guard clock.now < deadline else {
                throw SwitchRefusal(code: .lockBusy, detail: "Another Agent Bar switch is in progress; retry shortly")
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return }
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else {
                throw self.unavailable
            }
            try await self.pause(clock: clock, deadline: deadline)
        }
        throw self.unavailable
    }

    private static func pause(clock: ContinuousClock, deadline: ContinuousClock.Instant) async throws(SwitchRefusal) {
        do {
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(25))))
        } catch { throw self.unavailable }
    }

    private static var unavailable: SwitchRefusal {
        SwitchRefusal(code: .lockBusy, detail: "Account switch lock is unavailable")
    }

    /// A task-local value is inherited by child tasks. Compare the actual owning task before allowing recursion,
    /// and clear its handle before that task can finish; escaped child tasks must acquire a new descriptor.
    private final class Ownership: @unchecked Sendable {
        private let lock = NSLock()
        private let path: String
        private var task: UnsafeCurrentTask?

        init(path: String) {
            self.path = path
            self.task = withUnsafeCurrentTask { $0 }
        }

        func isOwnedByCurrentTask(path: String) -> Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.path == path && self.task != nil && withUnsafeCurrentTask { $0 == self.task }
        }

        func invalidate() {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.task = nil
        }
    }
}

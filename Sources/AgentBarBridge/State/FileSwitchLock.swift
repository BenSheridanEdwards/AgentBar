import AgentBarKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

package enum FileLockFailure: Error, Equatable, Sendable {
    case busy
    case unavailable
}

/// A bounded, cross-process lock. Lock files are never unlinked, so waiting writers share the same inode.
public struct FileSwitchLock: SwitchLocking {
    private let fileURL: URL
    private let strictPermissions: Bool
    @TaskLocal private static var held: [Ownership] = []

    public init(fileURL: URL, strictPermissions: Bool = false) {
        self.fileURL = fileURL
        self.strictPermissions = strictPermissions
    }

    public func withSwitchLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        let result: Result<T, SwitchRefusal>
        do {
            result = try await self.withLock(timeout: timeout) {
                do throws(SwitchRefusal) { return try await .success(body()) } catch { return .failure(error) }
            }
        } catch {
            switch error {
            case .busy:
                throw SwitchRefusal(code: .lockBusy, detail: "Another Agent Bar switch is in progress; retry shortly")
            case .unavailable:
                throw SwitchRefusal(code: .lockBusy, detail: "Account switch lock is unavailable")
            }
        }
        return try result.get()
    }

    /// Return operation failures as a Result so they remain distinct from failures to acquire the lock.
    package func withLock<T: Sendable>(
        timeout: Duration,
        _ body: @Sendable () async -> T) async throws(FileLockFailure) -> T
    {
        let path = PrivateFile.canonicalPath(for: self.fileURL)
        if Self.held.contains(where: { $0.isOwnedByCurrentTask(path: path) }) { return await body() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let descriptor = try await self.open(clock: clock, deadline: deadline)
        defer { _ = close(descriptor) }
        try await Self.acquire(descriptor, clock: clock, deadline: deadline)
        defer { _ = flock(descriptor, LOCK_UN) }
        do {
            try PrivateFile.validate(descriptor, at: self.fileURL, strictPermissions: self.strictPermissions)
        } catch { throw .unavailable }
        let ownership = Ownership(path: path)
        defer { ownership.invalidate() }
        return await Self.$held.withValue(Self.held + [ownership]) { await body() }
    }

    private func open(
        clock: ContinuousClock,
        deadline: ContinuousClock.Instant) async throws(FileLockFailure) -> Int32
    {
        while !Task.isCancelled {
            do {
                guard let descriptor = try PrivateFile.openFile(
                    at: self.fileURL, flags: O_RDWR | O_CREAT, strictPermissions: self.strictPermissions)
                else {
                    throw PrivateFile.Failure.unavailable
                }
                return descriptor
            } catch PrivateFile.Failure.creationRace {
                // Concurrent creation can report ENOENT even with a linked, validated parent directory.
                // Reopen and revalidate every component on retry; never extend the original lock budget.
                guard clock.now < deadline else { throw .unavailable }
                try await Self.pause(clock: clock, deadline: deadline)
                guard clock.now < deadline else { throw .unavailable }
            } catch { throw .unavailable }
        }
        throw .unavailable
    }

    private static func acquire(
        _ descriptor: Int32, clock: ContinuousClock, deadline: ContinuousClock.Instant) async throws(FileLockFailure)
    {
        while !Task.isCancelled {
            guard clock.now < deadline else {
                throw .busy
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return }
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else {
                throw .unavailable
            }
            try await self.pause(clock: clock, deadline: deadline)
        }
        throw .unavailable
    }

    private static func pause(clock: ContinuousClock, deadline: ContinuousClock.Instant) async throws(FileLockFailure) {
        do {
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(25))))
        } catch { throw .unavailable }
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

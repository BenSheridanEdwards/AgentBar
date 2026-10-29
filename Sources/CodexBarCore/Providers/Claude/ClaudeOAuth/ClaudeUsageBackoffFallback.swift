import Foundation

/// When a deadline cannot reach disk, keep this process's readers paused until that deadline expires.
/// A failed disk write cannot provide cross-process propagation; the fallback deliberately covers the whole root.
enum ClaudeUsageBackoffFallback {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var deadlines: [URL: Date] = [:]

    static func retryAt(fileURL: URL, now: Date) -> Date? {
        self.lock.withLock {
            let key = fileURL.standardizedFileURL
            guard let deadline = ClaudeUsageBackoffStore.validatedDeadline(self.deadlines[key], now: now) else {
                self.deadlines.removeValue(forKey: key)
                return nil
            }
            return deadline
        }
    }

    static func retain(_ deadline: Date, fileURL: URL) -> Date {
        self.lock.withLock {
            let key = fileURL.standardizedFileURL
            let retained = max(self.deadlines[key] ?? deadline, deadline)
            self.deadlines[key] = retained
            return retained
        }
    }
}

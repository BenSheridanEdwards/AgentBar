import Foundation

/// Serializes the injected manager without exposing it across executors. Only value results leave the lock.
package struct CodexPromotionFileAccess: Sendable {
    private let manager: CostUsageScanExecutor.LockedState<FileManager>

    package init(_ manager: FileManager) {
        self.manager = .init(manager)
    }

    package var homeDirectoryForCurrentUser: URL {
        self.manager.withLock { $0.homeDirectoryForCurrentUser }
    }

    package func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try self.manager.withLock {
            try $0.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
        }
    }

    package func fileExists(atPath path: String) -> Bool {
        self.manager.withLock { $0.fileExists(atPath: path) }
    }

    package func removeItem(at url: URL) throws {
        try self.manager.withLock { try $0.removeItem(at: url) }
    }
}

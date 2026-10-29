import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

package enum ManagedHomeCommitResult: Sendable, Equatable {
    case removed
    case metadataOnly
    case cleanupFailed
}

package protocol ManagedCodexHomeOperating: Sendable {
    func prepareNewHome(_ home: URL, root: URL) throws
    func hardenStagedHome(_ home: URL) throws
    func removeUncommittedHome(_ home: URL, root: URL, protected: [URL]) throws -> Bool
    func commitRemoval(
        home: URL,
        root: URL,
        protected: [URL],
        mutate: () throws -> Void) throws -> ManagedHomeCommitResult
}

package struct ManagedCodexHomeFilesystem: ManagedCodexHomeOperating, Sendable {
    #if DEBUG
    @TaskLocal package static var failAfterCreateForTesting = false
    #endif

    package init() {}

    package func prepareNewHome(_ home: URL, root: URL) throws {
        try ManagedPrivateDirectory.requireDirectUUIDChild(home, root: root)
        if try self.existsWithoutFollowing(home) {
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard let directory = try ManagedPrivateDirectory.open(root, create: true) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        defer { _ = close(directory) }
        try self.createPrivateHome(home.lastPathComponent, in: directory)
    }

    package func hardenStagedHome(_ home: URL) throws {
        guard let directory = try ManagedPrivateDirectory.open(home, create: false) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        defer { _ = close(directory) }
        try ManagedPrivateDirectory.hardenTree(directory)
    }

    package func removeUncommittedHome(_ home: URL, root: URL, protected: [URL]) throws -> Bool {
        try ManagedPrivateDirectory.requireDirectUUIDChild(home, root: root)
        guard !protected.contains(where: { $0.standardizedFileURL == home.standardizedFileURL }) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        if let link = try ManagedLiveCredentialHome.linkedHomeForRemoval(home) {
            return try link.commitRemoval(mutate: {}) == .removed
        }
        try self.validateRemoval(home, root: root, protected: protected)
        return try ManagedPrivateDirectory.withRoot(root) { directory in
            try self.removeChild(home.lastPathComponent, directory: directory)
        }
    }

    package func commitRemoval(
        home: URL,
        root: URL,
        protected: [URL],
        mutate: () throws -> Void) throws -> ManagedHomeCommitResult
    {
        try ManagedPrivateDirectory.requireDirectUUIDChild(home, root: root)
        guard !protected.contains(where: { $0.standardizedFileURL == home.standardizedFileURL }) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        if let link = try ManagedLiveCredentialHome.linkedHomeForRemoval(home) {
            return try link.commitRemoval(mutate: mutate)
        }
        try self.validateRemoval(home, root: root, protected: protected)
        return try ManagedPrivateDirectory.withRoot(root) { directory in
            try self.commit(home.lastPathComponent, directory: directory, mutate: mutate)
        }
    }

    private func validateRemoval(_ home: URL, root: URL, protected: [URL]) throws {
        try ManagedPrivateDirectory.requireDirectUUIDChild(home, root: root)
        if ManagedPrivateDirectory.referencesProtectedHome(home, protected: protected) {
            throw ManagedPrivateDirectoryError.unsafe
        }
    }

    private func existsWithoutFollowing(_ url: URL) throws -> Bool {
        var status = stat()
        let exists = url.path.withCString { lstat($0, &status) } == 0
        if exists { return true }
        guard errno == ENOENT else { throw ManagedPrivateDirectoryError.unavailable }
        return false
    }

    private func createPrivateHome(_ name: String, in directory: Int32) throws {
        guard mkdirat(directory, name, mode_t(0o700)) == 0 else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        do {
            try self.hardenCreatedHome(name, directory: directory)
        } catch {
            // mkdir succeeded. A later open or mode failure must not leave an unregistered home.
            _ = unlinkat(directory, name, AT_REMOVEDIR)
            throw error
        }
    }

    private func hardenCreatedHome(_ name: String, directory: Int32) throws {
        #if DEBUG
        if Self.failAfterCreateForTesting {
            throw ManagedPrivateDirectoryError.unavailable
        }
        #endif
        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(child) }
        guard fchmod(child, mode_t(0o700)) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
    }

    private func removeChild(_ name: String, directory: Int32) throws -> Bool {
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard ManagedPrivateDirectory.isDirectory(status), status.st_uid == getuid() else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        try ManagedPrivateDirectory.remove(name, directory: directory)
        return true
    }

    private func commit(
        _ name: String,
        directory: Int32,
        mutate: () throws -> Void) throws -> ManagedHomeCommitResult
    {
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT {
                try mutate()
                return .metadataOnly
            }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard ManagedPrivateDirectory.isDirectory(status), status.st_uid == getuid() else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        let quarantine = ".removing-\(UUID().uuidString)"
        let exists = try ManagedPrivateDirectory.quarantine(name, to: quarantine, directory: directory)
        do {
            try mutate()
        } catch {
            if exists {
                try? ManagedPrivateDirectory.move(quarantine, to: name, directory: directory)
            }
            throw error
        }
        return self.deleteQuarantine(quarantine, directory: directory, existed: exists)
    }

    private func deleteQuarantine(_ name: String, directory: Int32, existed: Bool) -> ManagedHomeCommitResult {
        guard existed else { return .metadataOnly }
        do {
            try ManagedPrivateDirectory.remove(name, directory: directory)
            return .removed
        } catch {
            return .cleanupFailed
        }
    }
}

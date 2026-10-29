import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ManagedLiveCredentialHome {
    /// An unmarked symlink is never eligible for this deletion path.
    package static func linkedHomeForRemoval(_ home: URL) throws -> Self? {
        var status = stat()
        guard lstat(home.path, &status) == 0 else {
            if errno == ENOENT { return nil }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) else { return nil }
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: home.path)
        guard destination.hasPrefix("/") else { throw ManagedPrivateDirectoryError.unsafe }
        let link = Self(home: home, live: URL(fileURLWithPath: destination))
        do {
            guard try link.isLinked() else { throw ManagedPrivateDirectoryError.unsafe }
        } catch {
            throw ManagedPrivateDirectoryError.unsafe
        }
        return link
    }

    /// Quarantine and unlink only the owned directory alias. The live target is never traversed.
    /// Metadata failure restores the alias without overwriting a concurrently created entry.
    package func commitRemoval(mutate: () throws -> Void) throws -> ManagedHomeCommitResult {
        guard try self.isLinked(),
              let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parent) }
        let parked = try self.parkedHome
        guard let parkedParent = try ManagedPrivateDirectory.open(parked.deletingLastPathComponent(), create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parkedParent) }
        var original = stat()
        guard fstatat(parent, self.home.lastPathComponent, &original, AT_SYMLINK_NOFOLLOW) == 0,
              original.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK), original.st_uid == getuid()
        else { throw ManagedPrivateDirectoryError.unsafe }
        let quarantine = ".removing-linked-" + UUID().uuidString
        try Self.moveExclusively(parent, self.home.lastPathComponent, quarantine)
        do {
            var moved = stat()
            guard fstatat(parent, quarantine, &moved, AT_SYMLINK_NOFOLLOW) == 0,
                  moved.st_ino == original.st_ino, moved.st_dev == original.st_dev
            else { throw ManagedPrivateDirectoryError.unsafe }
            try mutate()
        } catch {
            do {
                try Self.moveExclusively(parent, quarantine, self.home.lastPathComponent)
            } catch {
                throw ManagedLiveCredentialHomeError.repairNeeded
            }
            throw error
        }
        guard unlinkat(parent, quarantine, 0) == 0 else { return .cleanupFailed }
        do {
            try ManagedPrivateDirectory.remove(parked.lastPathComponent, directory: parkedParent)
            return .removed
        } catch {
            return .cleanupFailed
        }
    }

    private static func moveExclusively(_ directory: Int32, _ name: String, _ destination: String) throws {
        #if canImport(Darwin)
        guard renameatx_np(directory, name, directory, destination, UInt32(RENAME_EXCL)) == 0 else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        #else
        throw ManagedPrivateDirectoryError.unsafe
        #endif
    }
}

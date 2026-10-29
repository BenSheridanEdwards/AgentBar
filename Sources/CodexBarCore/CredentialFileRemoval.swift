import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Rollback deletion validates bytes and the named inode again in a pinned directory.
/// A replacement from an external CLI is left untouched, just like compare-guarded publication.
package enum CredentialFileRemoval {
    @discardableResult
    package static func removeIfUnchanged(_ expected: Data, at url: URL) throws -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let directory = try ManagedPrivateDirectory.open(parent, create: false) else { return false }
        defer { _ = close(directory) }
        let descriptor = openat(directory, url.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        var opened = stat()
        guard fstat(descriptor, &opened) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
        guard try handle.readToEnd() == expected else { return false }
        var current = stat()
        guard fstatat(directory, url.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard current.st_dev == opened.st_dev, current.st_ino == opened.st_ino,
              current.st_size == opened.st_size else { return false }
        #if canImport(Darwin)
        guard current.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec else { return false }
        #else
        guard current.st_mtim.tv_sec == opened.st_mtim.tv_sec, current.st_mtim.tv_nsec == opened.st_mtim.tv_nsec,
              current.st_ctim.tv_sec == opened.st_ctim.tv_sec, current.st_ctim.tv_nsec == opened.st_ctim.tv_nsec
        else { return false }
        #endif
        guard unlinkat(directory, url.lastPathComponent, 0) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
        return true
    }
}

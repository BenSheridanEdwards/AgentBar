import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Destructive operations stay relative to an opened managed root, even if its pathname is replaced.
enum GrokManagedHomeFiles {
    #if DEBUG
    @TaskLocal static var beforeQuarantineForTesting: (@Sendable () throws -> Void)?
    #endif

    static func withRoot<T>(_ root: URL, operation: (Int32) throws -> T) throws -> T {
        guard let descriptor = try GrokStoreFile.openDirectory(root, create: false) else {
            throw GrokAccountsCommandError.unsafeHome
        }
        defer { _ = close(descriptor) }
        return try operation(descriptor)
    }

    static func quarantine(_ name: String, to destination: String, directory: Int32) throws -> Bool {
        #if DEBUG
        try self.beforeQuarantineForTesting?()
        #endif
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw GrokAccountsCommandError.unsafeHome
        }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), status.st_uid == getuid() else {
            throw GrokAccountsCommandError.unsafeHome
        }
        try self.move(name, to: destination, directory: directory)
        return true
    }

    static func move(_ name: String, to destination: String, directory: Int32) throws {
        guard renameat(directory, name, directory, destination) == 0 else {
            throw GrokAccountsCommandError.unsafeHome
        }
    }

    static func remove(_ name: String, directory: Int32) throws {
        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else {
            if errno == ENOENT { return }
            throw GrokAccountsCommandError.unsafeHome
        }
        defer { _ = close(child) }
        var status = stat()
        guard fstat(child, &status) == 0, status.st_uid == getuid() else {
            throw GrokAccountsCommandError.unsafeHome
        }
        let listing = dup(child)
        guard listing >= 0 else { throw GrokAccountsCommandError.unsafeHome }
        guard let stream = fdopendir(listing) else {
            _ = close(listing)
            throw GrokAccountsCommandError.unsafeHome
        }
        defer { _ = closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw GrokAccountsCommandError.unsafeHome }
                break
            }
            let entryName = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            guard entryName != ".", entryName != ".." else { continue }
            var entryStatus = stat()
            guard fstatat(child, entryName, &entryStatus, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw GrokAccountsCommandError.unsafeHome
            }
            if entryStatus.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                try self.remove(entryName, directory: child)
            } else if unlinkat(child, entryName, 0) != 0 {
                throw GrokAccountsCommandError.unsafeHome
            }
        }
        guard unlinkat(directory, name, AT_REMOVEDIR) == 0 else { throw GrokAccountsCommandError.unsafeHome }
    }
}

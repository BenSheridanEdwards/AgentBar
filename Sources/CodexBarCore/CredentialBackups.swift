import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Bounded, non-refreshing recovery copies. Publication and pruning stay in the pinned directory.
package enum CredentialBackups {
    package static func save(_ data: Data, beside url: URL) throws {
        guard let directory = try ManagedPrivateDirectory.open(url.deletingLastPathComponent(), create: true)
        else { throw ManagedPrivateDirectoryError.unavailable }
        defer { _ = close(directory) }
        let prefix = url.lastPathComponent + ".agentbar-backup-"
        let existing = (try? self.entries(prefix: prefix, directory: directory)) ?? []
        // Repeated preservation/publication stages should not evict distinct recovery history.
        if let latest = existing.last, (try? self.read(latest.name, directory: directory)) == data {
            try? self.prune(prefix: prefix, directory: directory)
            return
        }
        let name = prefix + String(Date().timeIntervalSince1970) + "-" + UUID().uuidString
        try CredentialFileWriter.writePrivate(data, toFileName: name, inDirectory: directory)
        // A completed recovery copy remains useful even if an older entry cannot be pruned.
        try? self.prune(prefix: prefix, directory: directory)
    }

    private struct Entry {
        let name: String
        let modified: TimeInterval
        let device: UInt64
        let inode: UInt64
    }

    private static func entries(prefix: String, directory: Int32) throws -> [Entry] {
        let listing = dup(directory)
        guard let stream = fdopendir(listing) else {
            _ = close(listing)
            throw ManagedPrivateDirectoryError.unavailable
        }
        defer { _ = closedir(stream) }
        rewinddir(stream)
        var entries: [Entry] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            guard name.hasPrefix(prefix), let valid = try? self.entry(name, directory: directory) else { continue }
            entries.append(valid)
        }
        return entries.sorted {
            $0.modified == $1.modified ? $0.name < $1.name : $0.modified < $1.modified
        }
    }

    private static func entry(_ name: String, directory: Int32) throws -> Entry {
        try ManagedPrivateDirectory.validateOwnedRegularEntry(name, directory: directory)
        let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
        defer { _ = close(descriptor) }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        guard fchmod(descriptor, mode_t(0o600)) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
        #if canImport(Darwin)
        let time = status.st_mtimespec
        #else
        let time = status.st_mtim
        #endif
        return Entry(
            name: name,
            modified: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000,
            device: UInt64(status.st_dev),
            inode: UInt64(status.st_ino))
    }

    private static func read(_ name: String, directory: Int32) throws -> Data? {
        let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        return try handle.readToEnd()
    }

    private static func prune(prefix: String, directory: Int32) throws {
        for obsolete in try self.entries(prefix: prefix, directory: directory).dropLast(3) {
            var current = stat()
            guard fstatat(directory, obsolete.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  UInt64(current.st_dev) == obsolete.device, UInt64(current.st_ino) == obsolete.inode else { continue }
            _ = unlinkat(directory, obsolete.name, 0)
        }
    }
}

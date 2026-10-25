import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Bounded, non-refreshing recovery copies. Publication and pruning stay in the pinned directory.
package enum CredentialBackups {
    package static func save(_ data: Data, beside url: URL) throws {
        guard let directory = try ManagedPrivateDirectory.open(url.deletingLastPathComponent(), create: true)
        else { throw ManagedPrivateDirectoryError.unavailable }
        defer { _ = close(directory) }
        let prefix = url.lastPathComponent + ".agentbar-backup-"
        let name = prefix + String(Date().timeIntervalSince1970) + "-" + UUID().uuidString
        try CredentialFileWriter.writePrivate(data, toFileName: name, inDirectory: directory)
        let listing = dup(directory)
        guard let stream = fdopendir(listing) else {
            _ = close(listing)
            throw ManagedPrivateDirectoryError.unavailable
        }
        defer { _ = closedir(stream) }
        var names: [(name: String, modified: TimeInterval)] = []
        while let entry = readdir(stream) {
            let entryName = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if entryName.hasPrefix(prefix) {
                try ManagedPrivateDirectory.validateOwnedRegularEntry(entryName, directory: directory)
                let retained = openat(directory, entryName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard retained >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
                defer { _ = close(retained) }
                try ManagedPrivateDirectory.validateOwnedRegularFile(retained)
                guard fchmod(retained, mode_t(0o600)) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
                var status = stat()
                guard fstatat(directory, entryName, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw ManagedPrivateDirectoryError.unavailable
                }
                #if canImport(Darwin)
                let time = status.st_mtimespec
                #else
                let time = status.st_mtim
                #endif
                names.append((entryName, Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000))
            }
        }
        for obsolete in names.sorted(by: {
            $0.modified == $1.modified ? $0.name < $1.name : $0.modified < $1.modified
        }).dropLast(3) {
            guard unlinkat(directory, obsolete.name, 0) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
        }
    }
}

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Keep an already-issued bot home path stable while the live owner uses the machine credential.
/// Alias the directory, rather than auth.json: CLIs atomically rename auth.json when refreshing.
/// The parked directory holds configuration only; its auth is removed after a bounded private backup.
package struct ManagedLiveCredentialHome: Sendable {
    package let home: URL
    package let live: URL

    package init(home: URL, live: URL) {
        self.home = home.standardizedFileURL
        self.live = live.resolvingSymlinksInPath().standardizedFileURL
    }

    private var parked: URL {
        self.live.appendingPathComponent(".agentbar-managed-homes", isDirectory: true)
            .appendingPathComponent(self.home.lastPathComponent, isDirectory: true)
    }

    package func isLinked() throws -> Bool {
        guard let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false)
        else { return false }
        defer { _ = close(parent) }
        var status = stat()
        guard fstatat(parent, self.home.lastPathComponent, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) else { return false }
        guard status.st_uid == getuid() else { throw ManagedPrivateDirectoryError.unsafe }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(parent, self.home.lastPathComponent, &buffer, Int(PATH_MAX))
        guard length > 0, String(cString: buffer) == self.live.path,
              let parked = try ManagedPrivateDirectory.open(self.parked, create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parked) }
        let marker = openat(parked, ".agentbar-live-home", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard marker >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        let handle = FileHandle(fileDescriptor: marker, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(marker)
        guard try handle.readToEnd() == Data(self.home.path.utf8) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        return true
    }

    package func attach(expectedAuth: Data) throws {
        if try self.isLinked() { return }
        guard self.home.resolvingSymlinksInPath() != self.live,
              let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false),
              let directory = try ManagedPrivateDirectory.open(self.home, create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parent); _ = close(directory) }
        guard let parkedParent = try ManagedPrivateDirectory.open(self.parked.deletingLastPathComponent(), create: true)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parkedParent) }
        var status = stat()
        guard fstatat(parkedParent, self.parked.lastPathComponent, &status, AT_SYMLINK_NOFOLLOW) != 0,
              errno == ENOENT else { throw ManagedPrivateDirectoryError.unsafe }
        try self.verifyAuth(expectedAuth, directory: directory)
        try CredentialBackups.save(expectedAuth, beside: self.home.appendingPathComponent("auth.json"))
        try CredentialFileWriter.writePrivate(
            Data(self.home.path.utf8), toFileName: ".agentbar-live-home", inDirectory: directory)
        let staging = ".agentbar-link-" + UUID().uuidString
        guard symlinkat(self.live.path, parent, staging) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = unlinkat(parent, staging, 0) }
        try self.verifyAuth(expectedAuth, directory: directory)
        var opened = stat()
        var current = stat()
        guard fstat(directory, &opened) == 0,
              fstatat(parent, self.home.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino
        else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        try Self.exchange(parent, staging, parent, self.home.lastPathComponent)
        do {
            guard renameat(parent, staging, parkedParent, self.parked.lastPathComponent) == 0 else {
                throw ManagedPrivateDirectoryError.unsafe
            }
            guard unlinkat(directory, "auth.json", 0) == 0 else {
                _ = renameat(parkedParent, self.parked.lastPathComponent, parent, staging)
                throw ManagedPrivateDirectoryError.unsafe
            }
        } catch {
            try Self.exchange(parent, staging, parent, self.home.lastPathComponent)
            throw error
        }
    }

    /// Publish a private directory containing the preserved owner before the machine login changes.
    package func detach(auth: Data) throws {
        guard try self.isLinked(),
              let parent = try ManagedPrivateDirectory.open(self.home.deletingLastPathComponent(), create: false),
              let parkedParent = try ManagedPrivateDirectory.open(
                  self.parked.deletingLastPathComponent(),
                  create: false),
              let directory = try ManagedPrivateDirectory.open(self.parked, create: false)
        else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(parent); _ = close(parkedParent); _ = close(directory) }
        try CredentialFileWriter.writePrivate(auth, toFileName: "auth.json", inDirectory: directory)
        try Self.exchange(parent, self.home.lastPathComponent, parkedParent, self.parked.lastPathComponent)
        _ = unlinkat(parkedParent, self.parked.lastPathComponent, 0)
        _ = unlinkat(directory, ".agentbar-live-home", 0)
    }

    private func verifyAuth(_ data: Data, directory: Int32) throws {
        let descriptor = openat(directory, "auth.json", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        guard try handle.readToEnd() == data else { throw ManagedPrivateDirectoryError.unsafe }
    }

    private static func exchange(_ first: Int32, _ firstName: String, _ second: Int32, _ secondName: String) throws {
        #if canImport(Darwin)
        guard renameatx_np(first, firstName, second, secondName, UInt32(RENAME_SWAP)) == 0 else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        #else
        // Live promotion is a macOS app operation; fail closed on unsupported platforms.
        throw ManagedPrivateDirectoryError.unsafe
        #endif
    }
}

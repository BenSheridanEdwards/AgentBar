import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

package enum ManagedPrivateDirectoryError: LocalizedError, Equatable, Sendable {
    case unavailable
    case unsafe

    package var errorDescription: String? {
        switch self {
        case .unavailable:
            "Saved credential storage is unavailable. Check the saved home or re-authenticate the account."
        case .unsafe:
            "Saved credential storage is unsafe. Repair the saved home or re-authenticate the account."
        }
    }
}

package struct ManagedDirectoryIdentity: Equatable, Sendable {
    package var device: UInt64
    package var inode: UInt64
}

/// Descriptor-relative directory operations. Callers translate these errors into provider-specific ones.
/// Shared ancestors such as the user temp directory and `~/Library` are never chmod'd.
package enum ManagedPrivateDirectory {
    #if DEBUG
    @TaskLocal package static var beforeQuarantineForTesting: (@Sendable () throws -> Void)?
    #endif

    package static func open(_ url: URL, create: Bool) throws -> Int32? {
        let components = try self.components(for: url)
        var descriptor = POSIXOpen.openDirectory(at: "/")
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
        var handedOff = false
        defer {
            if !handedOff { _ = close(descriptor) }
        }
        for component in components {
            guard let child = try self.openComponent(component, in: descriptor, create: create) else {
                return nil
            }
            _ = close(descriptor)
            descriptor = child
        }
        try self.finishOpen(descriptor, create: create, url: url)
        handedOff = true
        return descriptor
    }

    package static func validateOwnedRegularFile(_ descriptor: Int32) throws {
        var status = stat()
        guard fstat(descriptor, &status) == 0, self.isOwnedRegularFile(status) else {
            throw ManagedPrivateDirectoryError.unavailable
        }
    }

    package static func validateOwnedRegularEntry(_ name: String, directory: Int32) throws {
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw ManagedPrivateDirectoryError.unavailable
        }
        guard self.isOwnedRegularFile(status) else { throw ManagedPrivateDirectoryError.unsafe }
    }

    package static func withRoot<T>(_ root: URL, _ operation: (Int32) throws -> T) throws -> T {
        guard let descriptor = try self.open(root, create: false) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        defer { _ = close(descriptor) }
        return try operation(descriptor)
    }

    package static func requireDirectUUIDChild(_ url: URL, root: URL) throws {
        let components = url.pathComponents
        guard !components.contains(".."), !components.contains(".") else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        let parent = url.deletingLastPathComponent().standardizedFileURL
        guard parent.path == root.standardizedFileURL.path else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard UUID(uuidString: url.lastPathComponent) != nil else {
            throw ManagedPrivateDirectoryError.unsafe
        }
    }

    package static func referencesProtectedHome(_ home: URL, protected: [URL]) -> Bool {
        let homePath = self.normalizedPath(home)
        let homeIdentity = self.followedIdentity(home)
        return protected.contains { candidate in
            if self.normalizedPath(candidate) == homePath { return true }
            guard let homeIdentity, let candidateIdentity = self.followedIdentity(candidate) else { return false }
            return homeIdentity == candidateIdentity
        }
    }

    package static func followedIdentity(_ url: URL) -> ManagedDirectoryIdentity? {
        var status = stat()
        guard url.path.withCString({ stat($0, &status) }) == 0 else { return nil }
        return ManagedDirectoryIdentity(device: UInt64(status.st_dev), inode: UInt64(status.st_ino))
    }

    package static func quarantine(_ name: String, to destination: String, directory: Int32) throws -> Bool {
        #if DEBUG
        try self.beforeQuarantineForTesting?()
        #endif
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ManagedPrivateDirectoryError.unsafe
        }
        guard self.isDirectory(status), status.st_uid == getuid() else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        try self.move(name, to: destination, directory: directory)
        return true
    }

    package static func move(_ name: String, to destination: String, directory: Int32) throws {
        guard renameat(directory, name, directory, destination) == 0 else {
            throw ManagedPrivateDirectoryError.unsafe
        }
    }

    package static func remove(_ name: String, directory: Int32) throws {
        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else {
            if errno == ENOENT { return }
            throw ManagedPrivateDirectoryError.unsafe
        }
        defer { _ = close(child) }
        var status = stat()
        guard fstat(child, &status) == 0, status.st_uid == getuid() else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        try self.removeContents(of: child)
        guard unlinkat(directory, name, AT_REMOVEDIR) == 0 else { throw ManagedPrivateDirectoryError.unsafe }
    }

    /// Tighten regular files to 0600 and owned directories to 0700. Symlinks and extra links are refused
    /// before they are opened, so an outside inode is neither read nor chmod'd.
    package static func hardenTree(_ directory: Int32) throws {
        try self.forEachEntry(in: directory) { name, status in
            if self.isSymlink(status) || (self.isRegular(status) && status.st_nlink != 1) {
                throw ManagedPrivateDirectoryError.unsafe
            }
            if self.isDirectory(status) {
                try self.hardenChildDirectory(name, in: directory, status: status)
                return
            }
            guard self.isOwnedRegularFile(status) else { throw ManagedPrivateDirectoryError.unsafe }
            try self.makeRegularFilePrivate(name, directory: directory)
        }
    }

    package static func isDirectory(_ status: stat) -> Bool {
        status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    private static func components(for url: URL) throws -> [String] {
        guard url.isFileURL, url.path.hasPrefix("/"), url.path != "/", !url.pathComponents.contains("..") else {
            throw ManagedPrivateDirectoryError.unavailable
        }
        var components = url.pathComponents
        #if os(macOS)
        if components.count > 1, ["tmp", "var"].contains(components[1]) {
            components.insert("private", at: 1)
        }
        #endif
        return Array(components.dropFirst())
    }

    private static func openComponent(_ name: String, in parent: Int32, create: Bool) throws -> Int32? {
        var child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if child < 0, errno == ENOENT {
            guard create else { return nil }
            guard mkdirat(parent, name, mode_t(0o700)) == 0 else {
                guard errno == EEXIST else { throw ManagedPrivateDirectoryError.unavailable }
                child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard child >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
                return child
            }
            child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard child >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
            guard fchmod(child, mode_t(0o700)) == 0 else {
                _ = close(child)
                throw ManagedPrivateDirectoryError.unavailable
            }
            return child
        }
        guard child >= 0 else { throw ManagedPrivateDirectoryError.unavailable }
        return child
    }

    private static func finishOpen(_ descriptor: Int32, create: Bool, url: URL) throws {
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_uid == getuid() else {
            throw ManagedPrivateDirectoryError.unavailable
        }
        guard create, !self.isSharedAncestor(url) else { return }
        guard fchmod(descriptor, mode_t(0o700)) == 0 else {
            throw ManagedPrivateDirectoryError.unavailable
        }
    }

    private static func isSharedAncestor(_ url: URL) -> Bool {
        let paths = self.sharedAncestorPaths()
        return paths.contains(self.normalizedPath(url)) || paths.contains(self.resolvedPath(url))
    }

    private static func sharedAncestorPaths() -> Set<String> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/tmp"),
            URL(fileURLWithPath: "/private/tmp"),
            URL(fileURLWithPath: "/var"),
            URL(fileURLWithPath: "/private/var"),
            URL(fileURLWithPath: "/var/tmp"),
            URL(fileURLWithPath: "/private/var/tmp"),
            URL(fileURLWithPath: "/Users"),
            URL(fileURLWithPath: "/private/var/folders"),
            FileManager.default.temporaryDirectory,
            home,
            home.appendingPathComponent("Library", isDirectory: true),
            home.appendingPathComponent("Library/Application Support", isDirectory: true),
        ]
        return Set(urls.flatMap { [self.normalizedPath($0), self.resolvedPath($0)] })
    }

    private static func normalizedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    private static func resolvedPath(_ url: URL) -> String {
        self.normalizedPath(url.resolvingSymlinksInPath())
    }

    private static func removeContents(of directory: Int32) throws {
        try self.forEachEntry(in: directory) { name, status in
            if self.isDirectory(status) {
                try self.remove(name, directory: directory)
            } else if unlinkat(directory, name, 0) != 0 {
                throw ManagedPrivateDirectoryError.unsafe
            }
        }
    }

    private static func hardenChildDirectory(_ name: String, in directory: Int32, status: stat) throws {
        guard status.st_uid == getuid() else { throw ManagedPrivateDirectoryError.unsafe }
        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(child) }
        guard fchmod(child, mode_t(0o700)) == 0 else { throw ManagedPrivateDirectoryError.unavailable }
        try self.hardenTree(child)
    }

    private static func makeRegularFilePrivate(_ name: String, directory: Int32) throws {
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0, self.isOwnedRegularFile(status) else {
            throw ManagedPrivateDirectoryError.unsafe
        }
        let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        defer { _ = close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, self.isOwnedRegularFile(opened), fchmod(descriptor, mode_t(0o600)) == 0
        else { throw ManagedPrivateDirectoryError.unsafe }
    }

    private static func forEachEntry(in directory: Int32, _ body: (String, stat) throws -> Void) throws {
        let listing = dup(directory)
        guard listing >= 0 else { throw ManagedPrivateDirectoryError.unsafe }
        guard let stream = fdopendir(listing) else {
            _ = close(listing)
            throw ManagedPrivateDirectoryError.unsafe
        }
        defer { _ = closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ManagedPrivateDirectoryError.unsafe }
                break
            }
            let name = self.entryName(entry)
            guard name != ".", name != ".." else { continue }
            var status = stat()
            guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw ManagedPrivateDirectoryError.unsafe
            }
            try body(name, status)
        }
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                String(cString: $0)
            }
        }
    }

    private static func isRegular(_ status: stat) -> Bool {
        status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }

    private static func isSymlink(_ status: stat) -> Bool {
        status.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK)
    }

    private static func isOwnedRegularFile(_ status: stat) -> Bool {
        self.isRegular(status) && status.st_uid == getuid() && status.st_nlink == 1
    }
}

/// `open` is a libc function. Keep the call unambiguous next to `ManagedPrivateDirectory.open`.
private enum POSIXOpen {
    static func openDirectory(at path: String) -> Int32 {
        path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
    }
}

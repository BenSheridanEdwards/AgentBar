import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// State I/O never accepts links, foreign owners or special files. Paths are explicitly injected.
enum PrivateFile {
    enum Failure: Error {
        case unavailable
        case creationRace
        case tooLarge
        case missing
    }

    static func read(at url: URL) throws -> Data? {
        guard let descriptor = try self.openFile(at: url, flags: O_RDONLY, missingAllowed: true) else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        return try handle.readToEnd() ?? Data()
    }

    /// Refuse a known oversize file before reading, and cap reads even if it grows after fstat.
    static func read(at url: URL, maxBytes: Int, strictPermissions: Bool = false) throws -> Data? {
        guard maxBytes >= 0, maxBytes < Int.max else { throw Failure.unavailable }
        guard let descriptor = try self.openFile(
            at: url, flags: O_RDONLY, missingAllowed: true, strictPermissions: strictPermissions)
        else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw Failure.unavailable }
        guard status.st_size <= maxBytes else { throw Failure.tooLarge }
        var data = Data()
        while data.count <= maxBytes {
            let count = min(65536, maxBytes + 1 - data.count)
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
                if strictPermissions { try self.validate(descriptor, at: url, strictPermissions: true) }
                return data
            }
            data.append(chunk)
        }
        throw Failure.tooLarge
    }

    /// Preserve the source bytes in a new private file, using the same bounded read and atomic publication.
    static func copy(from source: URL, to destination: URL, maxBytes: Int) throws {
        guard let data = try self.read(at: source, maxBytes: maxBytes) else { throw Failure.unavailable }
        try self.write(data, to: destination)
    }

    static func write(_ data: Data, to url: URL, strictPermissions: Bool = false) throws {
        let directory = try self.openDirectory(url.deletingLastPathComponent(), strictPermissions: strictPermissions)
        defer { _ = close(directory) }
        try self.validateEntry(url.lastPathComponent, directory: directory, strictPermissions: strictPermissions)
        // Pin staging and publication to the validated directory, including across ancestor renames.
        try CredentialFileWriter.writePrivate(data, toFileName: url.lastPathComponent, inDirectory: directory) {
            try self.validateEntry(url.lastPathComponent, directory: directory, strictPermissions: strictPermissions)
        }
    }

    static func append(_ data: Data, to url: URL) throws {
        guard let descriptor = try self.openFile(at: url, flags: O_WRONLY | O_CREAT | O_APPEND) else {
            throw Failure.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    static func size(at url: URL) throws -> Int? {
        guard let descriptor = try self.openFile(at: url, flags: O_RDONLY, missingAllowed: true) else { return nil }
        defer { _ = close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw Failure.unavailable }
        return Int(status.st_size)
    }

    static func move(from source: URL, to destination: URL) throws {
        let sourceDirectory = try self.openDirectory(source.deletingLastPathComponent())
        defer { _ = close(sourceDirectory) }
        let destinationDirectory = try self.openDirectory(destination.deletingLastPathComponent())
        defer { _ = close(destinationDirectory) }
        try self.validateEntry(source.lastPathComponent, directory: sourceDirectory, missingAllowed: false)
        try self.validateEntry(destination.lastPathComponent, directory: destinationDirectory)
        guard renameat(
            sourceDirectory,
            source.lastPathComponent,
            destinationDirectory,
            destination.lastPathComponent) ==
            0
        else { throw Failure.unavailable }
    }

    static func remove(at url: URL) throws {
        let directory = try self.openDirectory(url.deletingLastPathComponent())
        defer { _ = close(directory) }
        try self.validateEntry(url.lastPathComponent, directory: directory)
        guard unlinkat(directory, url.lastPathComponent, 0) == 0 || errno == ENOENT else {
            throw Failure.unavailable
        }
    }

    static func openFile(
        at url: URL,
        flags: Int32,
        missingAllowed: Bool = false,
        strictPermissions: Bool = false) throws -> Int32?
    {
        let directory: Int32
        do {
            directory = try self.openDirectory(
                url.deletingLastPathComponent(),
                strictPermissions: strictPermissions,
                createIfMissing: !strictPermissions || !missingAllowed)
        } catch Failure.missing where missingAllowed {
            return nil
        }
        defer { _ = close(directory) }
        let descriptor = openat(
            directory, url.lastPathComponent, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        guard descriptor >= 0 else {
            if missingAllowed, errno == ENOENT { return nil }
            let code = errno
            var parent = stat()
            // Concurrent creation can transiently return ENOENT on macOS even with a linked parent.
            // Only this condition permits a bounded reopen; unsafe or removed directories still fail closed.
            if code == ENOENT, flags & O_CREAT != 0, fstat(directory, &parent) == 0,
               parent.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), parent.st_uid == getuid(), parent.st_nlink > 0
            {
                throw Failure.creationRace
            }
            throw Failure.unavailable
        }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            _ = close(descriptor)
            throw Failure.unavailable
        }
        guard self.isPrivateRegularFile(status, strictPermissions: strictPermissions) else {
            _ = close(descriptor)
            throw Failure.unavailable
        }
        guard strictPermissions || fchmod(descriptor, mode_t(0o600)) == 0 else {
            _ = close(descriptor)
            throw Failure.unavailable
        }
        return descriptor
    }

    static func validate(_ descriptor: Int32, at url: URL, strictPermissions: Bool = false) throws {
        let directory = try self.openDirectory(
            url.deletingLastPathComponent(), strictPermissions: strictPermissions, createIfMissing: !strictPermissions)
        defer { _ = close(directory) }
        var opened = stat()
        var named = stat()
        guard fstat(descriptor, &opened) == 0,
              fstatat(directory, url.lastPathComponent, &named, AT_SYMLINK_NOFOLLOW) == 0,
              self.isPrivateRegularFile(opened, strictPermissions: strictPermissions),
              self.isPrivateRegularFile(named, strictPermissions: strictPermissions),
              opened.st_dev == named.st_dev, opened.st_ino == named.st_ino
        else { throw Failure.unavailable }
    }

    static func canonicalPath(for url: URL) -> String {
        "/" + self.directoryComponents(url).dropFirst().joined(separator: "/")
    }

    private static func directoryComponents(_ url: URL) -> [String] {
        var components = url.pathComponents
        // Foundation's resolvingSymlinksInPath deliberately retains these macOS system aliases.
        // Address their fixed physical locations directly; never resolve arbitrary user-controlled links.
        #if os(macOS)
        if components.count > 1, ["var", "tmp"].contains(components[1]) {
            components.insert("private", at: 1)
        }
        #endif
        return components
    }

    /// Opens each ancestor relative to its descriptor, refusing symlinks even in intermediate components.
    /// Only the state directory (and newly created ancestors) is chmod'd; shared ancestors are never changed.
    private static func openDirectory(
        _ url: URL,
        strictPermissions: Bool = false,
        createIfMissing: Bool = true) throws -> Int32
    {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(".."), url.path != "/" else {
            throw Failure.unavailable
        }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure.unavailable }
        do {
            for component in self.directoryComponents(url).dropFirst() {
                var child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                if child < 0, errno == ENOENT {
                    guard createIfMissing else { throw Failure.missing }
                    guard mkdirat(descriptor, component, mode_t(0o700)) == 0 || errno == EEXIST else {
                        throw Failure.unavailable
                    }
                    child = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                }
                guard child >= 0 else { throw Failure.unavailable }
                _ = close(descriptor)
                descriptor = child
            }
            var status = stat()
            guard fstat(descriptor, &status) == 0 else { throw Failure.unavailable }
            guard status.st_uid == getuid(), !strictPermissions || self.isPrivateDirectory(status) else {
                throw Failure.unavailable
            }
            guard strictPermissions || fchmod(descriptor, mode_t(0o700)) == 0 else { throw Failure.unavailable }
            return descriptor
        } catch {
            _ = close(descriptor)
            throw error
        }
    }

    private static func validateEntry(
        _ name: String,
        directory: Int32,
        missingAllowed: Bool = true,
        strictPermissions: Bool = false) throws
    {
        if strictPermissions {
            var parent = stat()
            guard fstat(directory, &parent) == 0, self.isPrivateDirectory(parent) else { throw Failure.unavailable }
        }
        var status = stat()
        guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            if missingAllowed, errno == ENOENT { return }
            throw Failure.unavailable
        }
        guard self.isPrivateRegularFile(status, strictPermissions: strictPermissions) else { throw Failure.unavailable }
    }

    private static func isPrivateRegularFile(_ status: stat, strictPermissions: Bool = false) -> Bool {
        status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && status.st_uid == getuid() && status.st_nlink == 1
            && (!strictPermissions || status.st_mode & mode_t(0o7777) == mode_t(0o600))
    }

    private static func isPrivateDirectory(_ status: stat) -> Bool {
        status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) && status.st_uid == getuid() && status.st_nlink > 0
            && status.st_mode & mode_t(0o7777) == mode_t(0o700)
    }
}

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Writes credential-bearing files (session tokens, cookies) with owner-only (`0600`) permissions
/// established **before** any bytes are written, then atomically published — the same secure shape
/// `CodexOAuthCredentials` already uses. Also repairs the mode of a pre-existing file so users who
/// upgrade from a build that wrote `0644` are corrected on first access.
package enum CredentialFileWriter {
    #if DEBUG
    @TaskLocal static var beforeWriteForTesting: (@Sendable (URL) throws -> Void)?
    @TaskLocal static var beforePublishForTesting: (@Sendable (URL) throws -> Void)?
    @TaskLocal package static var beforeDescriptorPublishForTesting: (@Sendable () throws -> Void)?
    #endif

    /// Atomically write `data` to `url` as an owner-only (`0600`) file. The bytes are written to a
    /// staged file created with `O_EXCL|O_CREAT` at mode `0600` inside a task-owned `0700` directory
    /// beside the destination, fsync'd, then atomically `rename(2)`d over `url` on the same volume.
    ///
    /// Throws on any failure and leaves no partial file — callers may `try?` this and rely on it
    /// failing closed (no insecure file is published) rather than leaving a `0644` file behind.
    ///
    /// `beforePublish` runs against the staged (already `0600`) file after the bytes are written and
    /// before the atomic rename, for callers that need to validate or post-process before publishing.
    package static func writePrivate(
        _ data: Data,
        to url: URL,
        beforePublish: ((URL) throws -> Void)? = nil) throws
    {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let stagingDirectory = directory.appendingPathComponent(".codexbar-staged-\(UUID().uuidString)")
        guard stagingDirectory.path.withCString({ mkdir($0, mode_t(0o700)) }) == 0 else {
            throw Self.posixError(errno, path: stagingDirectory.path)
        }
        defer { try? fm.removeItem(at: stagingDirectory) }
        guard stagingDirectory.path.withCString({ chmod($0, mode_t(0o700)) }) == 0 else {
            throw Self.posixError(errno, path: stagingDirectory.path)
        }
        let staged = stagingDirectory.appendingPathComponent(url.lastPathComponent)
        let descriptor = staged.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        }
        guard descriptor >= 0 else { throw Self.posixError(errno, path: staged.path) }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var handleOpen = true
        do {
            // Restore owner access even under a restrictive umask, before writing any bytes.
            guard fchmod(descriptor, mode_t(0o600)) == 0 else { throw Self.posixError(errno, path: staged.path) }
            #if DEBUG
            try self.beforeWriteForTesting?(staged)
            #endif
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            handleOpen = false

            try beforePublish?(staged)
            #if DEBUG
            try self.beforePublishForTesting?(staged)
            #endif

            // Atomic publish: rename(2) replaces any existing destination in one step.
            let renamed = staged.path.withCString { src in
                url.path.withCString { dst in rename(src, dst) }
            }
            guard renamed == 0 else { throw Self.posixError(errno, path: url.path) }
        } catch {
            if handleOpen { try? handle.close() }
            throw error
        }
    }

    /// The supplied directory descriptor pins the destination even if its pathname is replaced.
    /// Staging and publication remain relative to descriptors and never traverse a symlink.
    package static func writePrivate(
        _ data: Data,
        toFileName name: String,
        inDirectory directory: Int32,
        beforePublish: (() throws -> Void)? = nil) throws
    {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw self.posixError(EINVAL, path: "Agent Bar state file")
        }
        var status = stat()
        guard fstat(directory, &status) == 0,
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), status.st_uid == getuid(),
              status.st_mode & mode_t(0o077) == 0
        else { throw Self.posixError(EACCES, path: "Agent Bar state directory") }

        let stagingName = ".agentbar-staged-\(UUID().uuidString)"
        guard mkdirat(directory, stagingName, mode_t(0o700)) == 0 else {
            throw Self.posixError(errno, path: stagingName)
        }
        defer { _ = unlinkat(directory, stagingName, AT_REMOVEDIR) }
        let stagingDirectory = openat(directory, stagingName, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard stagingDirectory >= 0 else { throw Self.posixError(errno, path: stagingName) }
        defer { _ = close(stagingDirectory) }
        guard fchmod(stagingDirectory, mode_t(0o700)) == 0 else {
            throw Self.posixError(errno, path: stagingName)
        }
        let descriptor = openat(
            stagingDirectory, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw Self.posixError(errno, path: name) }
        defer { _ = unlinkat(stagingDirectory, name, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var handleOpen = true
        do {
            guard fchmod(descriptor, mode_t(0o600)) == 0 else { throw Self.posixError(errno, path: name) }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            handleOpen = false

            #if DEBUG
            try self.beforeDescriptorPublishForTesting?()
            #endif
            try beforePublish?()
            guard renameat(stagingDirectory, name, directory, name) == 0 else {
                throw Self.posixError(errno, path: name)
            }
        } catch {
            if handleOpen { try? handle.close() }
            throw error
        }
    }

    /// If `url` exists and is readable by group or others, restrict it to `0600`. Best-effort;
    /// used to remediate credential files created `0644` by earlier builds when they are next read.
    static func repairPermissions(at url: URL) {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: url.path),
              let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value,
              (mode & 0o077) != 0
        else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func posixError(_ code: Int32, path: String) -> Error {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: path,
                NSLocalizedDescriptionKey: String(cString: strerror(code)),
            ])
    }
}

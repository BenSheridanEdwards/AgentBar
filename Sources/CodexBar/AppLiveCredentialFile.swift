import CodexBarCore
import Darwin
import Foundation

/// Credential files are private, regular, owned files. Never traverse links or publish partial bytes.
enum AppLiveCredentialFile {
    #if DEBUG
    @TaskLocal static var beforeReadForTesting: (@Sendable (URL) throws -> Void)?
    @TaskLocal static var beforePublishForTesting: (@Sendable (URL) throws -> Void)?
    #endif
    static func read(_ url: URL) throws -> Data? {
        #if DEBUG
        try self.beforeReadForTesting?(url)
        #endif
        guard let directory = try ManagedPrivateDirectory.open(url.deletingLastPathComponent(), create: false)
        else { return nil }
        defer { _ = close(directory) }
        let descriptor = openat(directory, url.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw AppAccountPromotionError(message: "Saved authentication is unavailable.")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        return try handle.readToEnd()
    }

    static func write(_ data: Data, to url: URL, beforePublish: @escaping () throws -> Void = {}) throws {
        guard let directory = try ManagedPrivateDirectory.open(url.deletingLastPathComponent(), create: true)
        else { throw AppAccountPromotionError(message: "Authentication directory is unavailable.") }
        defer { _ = close(directory) }
        try ManagedPrivateDirectory.validateOwnedRegularEntry(url.lastPathComponent, directory: directory)
        try CredentialFileWriter.writePrivate(data, toFileName: url.lastPathComponent, inDirectory: directory) {
            try ManagedPrivateDirectory.validateOwnedRegularEntry(url.lastPathComponent, directory: directory)
            #if DEBUG
            try self.beforePublishForTesting?(url)
            #endif
            try beforePublish()
        }
    }

    static func backup(_ data: Data, beside url: URL) throws {
        try CredentialBackups.save(data, beside: url)
    }
}

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum FileManagedGrokAccountStoreError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedVersion(Int)
    case unavailable
    case busy
    case testContext

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            "Agent Bar cannot read this managed Grok account store version."
        case .unavailable:
            "Agent Bar cannot access the managed Grok account store."
        case .busy:
            "Another Agent Bar process is changing managed Grok accounts. Try again after it finishes."
        case .testContext:
            "Agent Bar tests must provide a managed Grok account store URL."
        }
    }
}

public protocol ManagedGrokAccountStoring: Sendable {
    func loadAccounts() throws -> ManagedGrokAccountSet
    func storeAccounts(_ accounts: ManagedGrokAccountSet) throws
}

public struct FileManagedGrokAccountStore: ManagedGrokAccountStoring, Sendable {
    public static let currentVersion = 1
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public var lockURL: URL? {
        self.fileURL.appendingPathExtension("lock")
    }

    public func loadAccounts() throws -> ManagedGrokAccountSet {
        guard let directory = try GrokStoreFile.openDirectory(
            self.fileURL.deletingLastPathComponent(), create: false)
        else { return Self.emptyAccountSet }
        defer { _ = close(directory) }
        let descriptor = openat(
            directory,
            self.fileURL.lastPathComponent,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return Self.emptyAccountSet }
            throw FileManagedGrokAccountStoreError.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try GrokStoreFile.validate(descriptor)
        let data = try handle.readToEnd() ?? Data()
        let accounts = try JSONDecoder().decode(ManagedGrokAccountSet.self, from: data)
        guard accounts.version == Self.currentVersion else {
            throw FileManagedGrokAccountStoreError.unsupportedVersion(accounts.version)
        }
        return accounts
    }

    public func storeAccounts(_ accounts: ManagedGrokAccountSet) throws {
        guard accounts.version == Self.currentVersion else {
            throw FileManagedGrokAccountStoreError.unsupportedVersion(accounts.version)
        }
        try self.withLock {
            guard let directory = try GrokStoreFile.openDirectory(
                self.fileURL.deletingLastPathComponent(), create: true)
            else { throw FileManagedGrokAccountStoreError.unavailable }
            defer { _ = close(directory) }
            let name = self.fileURL.lastPathComponent
            try GrokStoreFile.validateEntry(name, directory: directory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try CredentialFileWriter.writePrivate(encoder.encode(accounts), toFileName: name, inDirectory: directory) {
                try GrokStoreFile.validateEntry(name, directory: directory)
            }
        }
    }

    /// Keeps the read and write of an account mutation in the same provider lock.
    package func updateAccounts<T>(
        _ body: (ManagedGrokAccountSet) throws -> (ManagedGrokAccountSet, T)) throws -> T
    {
        try self.withLock {
            let (accounts, result) = try body(self.loadAccounts())
            try self.storeAccounts(accounts)
            return result
        }
    }

    package func withLock<T>(_ operation: () throws -> T) throws -> T {
        guard let directory = try GrokStoreFile.openDirectory(
            self.fileURL.deletingLastPathComponent(), create: true)
        else { throw FileManagedGrokAccountStoreError.unavailable }
        defer { _ = close(directory) }
        do {
            return try ManagedCodexAccountLock.withLock(at: self.lockURL, operation: operation)
        } catch ManagedCodexAccountLockError.busy {
            throw FileManagedGrokAccountStoreError.busy
        } catch ManagedCodexAccountLockError.unavailable {
            throw FileManagedGrokAccountStoreError.unavailable
        }
    }

    public static func defaultURL(fileManager: FileManager = .default) throws -> URL {
        guard !CodexCredentialFileAccess.isTestContext else {
            throw FileManagedGrokAccountStoreError.testContext
        }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
        return base.appendingPathComponent(ProductIdentity.supportDirectoryName, isDirectory: true)
            .appendingPathComponent("managed-grok-accounts.json")
    }

    private static var emptyAccountSet: ManagedGrokAccountSet {
        ManagedGrokAccountSet(version: self.currentVersion, accounts: [])
    }
}

package enum GrokStoreFile {
    package static func validate(_ descriptor: Int32) throws {
        try self.translating {
            try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        }
    }

    static func validateEntry(_ name: String, directory: Int32) throws {
        try self.translating {
            try ManagedPrivateDirectory.validateOwnedRegularEntry(name, directory: directory)
        }
    }

    /// Open each path component without following links, preserving shared ancestor permissions.
    package static func openDirectory(_ url: URL, create: Bool) throws -> Int32? {
        try self.translating {
            try ManagedPrivateDirectory.open(url, create: create)
        }
    }

    private static func translating<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch {
            throw FileManagedGrokAccountStoreError.unavailable
        }
    }
}

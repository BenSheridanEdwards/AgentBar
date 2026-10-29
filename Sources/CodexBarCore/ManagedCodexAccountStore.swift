import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum FileManagedCodexAccountStoreError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case unavailable
    case commitFailed
}

public protocol ManagedCodexAccountStoring: Sendable {
    var lockURL: URL? { get }
    func loadAccounts() throws -> ManagedCodexAccountSet
    func storeAccounts(_ accounts: ManagedCodexAccountSet) throws
    func ensureFileExists() throws -> URL
}

/// A store capability whose implementations must read registry metadata without credential hydration or persistence.
public protocol ManagedCodexAccountMetadataLoading: Sendable {
    func loadAccountMetadata() throws -> ManagedCodexAccountSet
}

extension ManagedCodexAccountStoring {
    public var lockURL: URL? {
        nil
    }
}

public struct FileManagedCodexAccountStore: ManagedCodexAccountStoring, ManagedCodexAccountMetadataLoading,
    @unchecked Sendable
{
    public static let currentVersion = 3

    package enum Mutation: String, Sendable {
        case addOrReauth = "add-or-reauth"
        case remove
        case promotionAppend = "promotion-append"
        case promotionRepair = "promotion-repair"
        case promotionRefresh = "promotion-refresh"
        case registryWrite = "registry-write"
    }

    @TaskLocal package static var mutation: Mutation = .registryWrite
    var logger = CodexBarLog.logger(LogCategories.codexAccounts)

    private let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL = Self.defaultURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public func loadAccounts() throws -> ManagedCodexAccountSet {
        let accounts = try self.readAccountSet()
        return accounts.version == Self.currentVersion
            ? ManagedCodexAccountSet(version: accounts.version, accounts: accounts.accounts)
            : self.migrateLegacyAccounts(accounts)
    }

    /// Reads metadata without hydrating legacy fields from credential files or writing migrations.
    public func loadAccountMetadata() throws -> ManagedCodexAccountSet {
        let accounts = try self.readAccountSet()
        return ManagedCodexAccountSet(version: accounts.version, accounts: accounts.accounts)
    }

    private func readAccountSet() throws -> ManagedCodexAccountSet {
        let parent = self.fileURL.deletingLastPathComponent()
        guard let directory = try self.openPrivateDirectory(parent, create: false) else {
            return Self.emptyAccountSet()
        }
        defer { _ = close(directory) }
        return try self.readAccountSet(named: self.fileURL.lastPathComponent, in: directory)
    }

    private func readAccountSet(named name: String, in directory: Int32) throws -> ManagedCodexAccountSet {
        do {
            try ManagedPrivateDirectory.validateOwnedRegularEntry(name, directory: directory)
        } catch {
            throw FileManagedCodexAccountStoreError.unavailable
        }
        let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return Self.emptyAccountSet() }
            throw FileManagedCodexAccountStoreError.unavailable
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        do {
            try ManagedPrivateDirectory.validateOwnedRegularFile(descriptor)
        } catch {
            throw FileManagedCodexAccountStoreError.unavailable
        }
        let data = try handle.readToEnd() ?? Data()
        let accounts = try JSONDecoder().decode(ManagedCodexAccountSet.self, from: data)
        guard (1...Self.currentVersion).contains(accounts.version) else {
            throw FileManagedCodexAccountStoreError.unsupportedVersion(accounts.version)
        }
        return accounts
    }

    private func openPrivateDirectory(_ url: URL, create: Bool) throws -> Int32? {
        do {
            return try ManagedPrivateDirectory.open(url, create: create)
        } catch {
            throw FileManagedCodexAccountStoreError.unavailable
        }
    }

    public var lockURL: URL? {
        self.fileURL.appendingPathExtension("lock")
    }

    public func storeAccounts(_ accounts: ManagedCodexAccountSet) throws {
        try ManagedCodexAccountLock.withLock(at: self.lockURL) {
            try self.storeAccountsLocked(accounts)
        }
    }

    private func storeAccountsLocked(_ accounts: ManagedCodexAccountSet) throws {
        let previous = try? self.readAccountSet()
        let normalizedAccounts = ManagedCodexAccountSet(
            version: Self.currentVersion,
            accounts: accounts.accounts)
        var succeeded = false
        defer {
            let metadata = [
                "operation": Self.mutation.rawValue,
                "rows.before": previous.map { String($0.accounts.count) } ?? "unknown",
                "rows.requested": String(accounts.accounts.count),
                "rows.written": succeeded ? String(normalizedAccounts.accounts.count) : "unknown",
                "result": succeeded ? "success" : "failed",
            ]
            if succeeded {
                self.logger.info("Managed Codex account registry write", metadata: metadata)
            } else {
                self.logger.error("Managed Codex account registry write failed", metadata: metadata)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalizedAccounts)
        // Managed account metadata contains account identities and private Codex home paths. Use
        // the same staged 0600 writer as auth.json so a newly-created file is never briefly
        // readable under a permissive umask. The directory descriptor does not follow a replaced path.
        try self.writeRegistry(data)
        succeeded = true
    }

    private func writeRegistry(_ data: Data) throws {
        let parent = self.fileURL.deletingLastPathComponent()
        guard let directory = try self.openPrivateDirectory(parent, create: true) else {
            throw FileManagedCodexAccountStoreError.unavailable
        }
        defer { _ = close(directory) }
        let name = self.fileURL.lastPathComponent
        do {
            try ManagedPrivateDirectory.validateOwnedRegularEntry(name, directory: directory)
        } catch {
            throw FileManagedCodexAccountStoreError.unavailable
        }
        do {
            try CredentialFileWriter.writePrivate(data, toFileName: name, inDirectory: directory)
        } catch {
            throw FileManagedCodexAccountStoreError.commitFailed
        }
    }

    package static func logHomeDeletion(mutation: Mutation) {
        CodexBarLog.logger(LogCategories.codexAccounts).info(
            "Managed Codex account home deleted", metadata: ["operation": mutation.rawValue])
    }

    public func ensureFileExists() throws -> URL {
        try ManagedCodexAccountLock.withLock(at: self.lockURL) {
            if !self.fileManager.fileExists(atPath: self.fileURL.path) {
                try self.storeAccounts(Self.emptyAccountSet())
            }
            return self.fileURL
        }
    }

    private static func emptyAccountSet() -> ManagedCodexAccountSet {
        ManagedCodexAccountSet(version: self.currentVersion, accounts: [])
    }

    private func migrateLegacyAccounts(_ accounts: ManagedCodexAccountSet) -> ManagedCodexAccountSet {
        let migratedAccounts = accounts.accounts.map { account in
            let runtimeAuth = self.hydratedRuntimeAuth(for: account)
            let hydratedProviderAccountID = account.providerAccountID ?? self
                .hydrateProviderAccountID(from: runtimeAuth)
            return ManagedCodexAccount(
                id: account.id,
                email: account.email,
                providerAccountID: hydratedProviderAccountID,
                workspaceLabel: account.workspaceLabel,
                workspaceAccountID: account.workspaceAccountID,
                authFingerprint: account.authFingerprint ?? runtimeAuth
                    .map { CodexAuthFingerprint.fingerprint(data: $0) },
                managedHomePath: account.managedHomePath,
                createdAt: account.createdAt,
                updatedAt: account.updatedAt,
                lastAuthenticatedAt: account.lastAuthenticatedAt,
                label: account.label)
        }
        return ManagedCodexAccountSet(version: Self.currentVersion, accounts: migratedAccounts)
    }

    private func hydratedRuntimeAuth(for account: ManagedCodexAccount) -> Data? {
        let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        let binding = ManagedCodexLinkedHomeOwner.environment(base: [:], account: account)
        do {
            guard let data = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: home) else { return nil }
            try ManagedCodexLinkedHomeOwner.validateRead(data, home: home, environment: binding)
            return data
        } catch { return nil }
    }

    private func hydrateProviderAccountID(from data: Data?) -> String? {
        guard let data, let credentials = try? CodexOAuthCredentialsStore.parse(data: data) else { return nil }
        let payload = credentials.idToken.flatMap(UsageFetcher.parseJWT)
        let authDict = payload?["https://api.openai.com/auth"] as? [String: Any]
        let providerAccountID = credentials.accountId
            ?? (authDict?["chatgpt_account_id"] as? String)
            ?? (payload?["chatgpt_account_id"] as? String)
        return ManagedCodexAccount.normalizeProviderAccountID(providerAccountID)
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let url = base
            .appendingPathComponent(ProductIdentity.supportDirectoryName, isDirectory: true)
            .appendingPathComponent("managed-codex-accounts.json")
        if CodexCredentialFileAccess.isTestContext, !CodexCredentialFileAccess.permits(url) {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathComponent("managed-codex-accounts.json")
        }
        return url
    }
}

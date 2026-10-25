import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum CodexBarConfigStoreError: LocalizedError {
    case invalidURL
    case decodeFailed(String)
    case encodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Invalid Agent Bar config path."
        case let .decodeFailed(details):
            "Failed to decode Agent Bar config: \(details)"
        case let .encodeFailed(details):
            "Failed to encode Agent Bar config: \(details)"
        }
    }
}

public struct CodexBarConfigStore: @unchecked Sendable {
    public static let pathEnvironmentKey = ProductIdentity.configPathEnvironmentKey
    public static let xdgConfigHomeEnvironmentKey = "XDG_CONFIG_HOME"

    public let fileURL: URL
    private let fileManager: FileManager
    private let secrets: (any ConfigSecretStoring)?

    public init(fileURL: URL = Self.defaultURL(), fileManager: FileManager = .default) {
        self.init(fileURL: fileURL, fileManager: fileManager, secrets: ConfigSecretStores.processDefault())
    }

    package init(
        fileURL: URL,
        fileManager: FileManager = .default,
        secrets: (any ConfigSecretStoring)?)
    {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.secrets = secrets
    }

    public func load() throws -> CodexBarConfig? {
        try self.loadUnhydrated().map { ConfigSecretMigrator.hydrate($0.normalized(), store: self.secrets) }
    }

    private func loadUnhydrated() throws -> CodexBarConfig? {
        guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return nil }
        let data = try Data(contentsOf: self.fileURL)
        guard !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) else { return nil }
        do {
            return try CodexBarConfig.decode(from: data)
        } catch {
            throw CodexBarConfigStoreError.decodeFailed(error.localizedDescription)
        }
    }

    public func loadOrCreateDefault() throws -> CodexBarConfig {
        if let existing = try self.load() {
            return existing
        }
        let config = CodexBarConfig.makeDefault()
        try self.save(config)
        return config
    }

    public func save(_ config: CodexBarConfig) throws {
        _ = try self.save(config, beforePublish: {})
    }

    /// Encoding is side-effect free. Only an authorized, locked publication may update the secret store.
    public func encodedData(for config: CodexBarConfig) throws -> Data {
        do {
            return try ConfigSecretMigrator.prepareForEncoding(config.normalized()).encodedData()
        } catch {
            throw CodexBarConfigStoreError.encodeFailed(error.localizedDescription)
        }
    }

    /// Revalidate after staging and before any secret mutation. Returns the exact published bytes for file watchers.
    @discardableResult
    package func save(_ config: CodexBarConfig, beforePublish: @escaping () throws -> Void) throws -> Data {
        var published = Data()
        try self.withWriteLock {
            published = try self.saveWhileLocked(config, beforePublish: beforePublish)
        }
        return published
    }

    private func saveWhileLocked(
        _ config: CodexBarConfig,
        beforePublish: @escaping () throws -> Void = {}) throws -> Data
    {
        let prepared = ConfigSecretMigrator.prepareForEncoding(config.normalized())
        var data = try self.encodedData(for: prepared)
        try CredentialFileWriter.writePrivate(data, to: self.fileURL) { staged in
            try beforePublish()
            guard prepared.secretStorage == .keychain else { return }
            let result = ConfigSecretMigrator.dehydrate(prepared, store: self.secrets)
            for path in result.report.failed {
                CodexBarLog.logger("config-secrets").error("store-failed:\(path)")
            }
            let finalData = try self.encodedData(for: result.config)
            if finalData != data {
                try CredentialFileWriter.writePrivate(finalData, to: staged)
                data = finalData
            }
        }
        return data
    }

    /// A preview reads only the config file; it never reads or writes a secret store.
    package func migrationPlan() throws -> [SecretMove] {
        try self.loadUnhydrated().map(ConfigSecretMigrator.plan) ?? []
    }

    /// Reload under the ordinary config lock. A failed migration never publishes a partial config.
    package func migrateSecrets() throws -> SecretMigrationReport {
        var report = SecretMigrationReport(moved: [], kept: [], failed: [])
        try self.withWriteLock {
            guard let config = try self.loadUnhydrated() else { return }
            let paths = ConfigSecretMigrator.plan(config).map(\.path)
            let result = ConfigSecretMigrator.apply(config, store: self.secrets)
            guard result.report.failed.isEmpty else {
                report = SecretMigrationReport(moved: [], kept: paths, failed: result.report.failed)
                return
            }
            try CredentialFileWriter.writePrivate(result.config.encodedData(), to: self.fileURL)
            report = result.report
        }
        return report
    }

    public func saveEncodedData(_ data: Data) throws {
        try self.saveEncodedData(data, beforePublish: {})
    }

    /// App writers can revalidate a snapshot after staging, while still holding the file lock.
    package func saveEncodedData(_ data: Data, beforePublish: @escaping () throws -> Void) throws {
        try self.withWriteLock {
            try CredentialFileWriter.writePrivate(data, to: self.fileURL) { _ in
                try beforePublish()
            }
        }
    }

    /// Best-effort refreshes must compare and publish under the same lock as ordinary config writes.
    /// Skip contention rather than delaying an interactive writer or publishing a stale credential.
    package func updateIfAvailable(_ update: (inout CodexBarConfig) throws -> Bool) throws {
        try self.withWriteLock(wait: false) {
            guard var config = try self.load(), try update(&config) else { return }
            _ = try self.saveWhileLocked(config)
        }
    }

    /// Each value is encoded JSON. Reload and merge under the ordinary config lock so unrelated fields survive.
    /// An absent or blank file starts with the shared config's version and empty providers array.
    /// Malformed input or output is never published.
    package func updateRawJSON(_ update: (inout [String: Data]) throws -> Void) throws {
        try self.withWriteLock {
            var values = try [
                "version": JSONEncoder().encode(CodexBarConfig.currentVersion),
                "providers": Data("[]".utf8),
            ]
            if self.fileManager.fileExists(atPath: self.fileURL.path) {
                let data = try Data(contentsOf: self.fileURL)
                if !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
                    values = try OpaqueConfigJSON.objectValues(in: data)
                }
            }
            try update(&values)
            let data = try OpaqueConfigJSON.objectData(values)
            try CredentialFileWriter.writePrivate(data, to: self.fileURL)
        }
    }

    public func deleteIfPresent() throws {
        guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return }
        try self.withWriteLock {
            if self.fileManager.fileExists(atPath: self.fileURL.path) {
                try self.fileManager.removeItem(at: self.fileURL)
            }
        }
    }

    private func withWriteLock(wait: Bool = true, _ body: () throws -> Void) throws {
        try self.fileManager.createDirectory(
            at: self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        // Keep this inode: unlinking the lock could give simultaneous writers different locks.
        let descriptor = open(
            self.fileURL.appendingPathExtension("lock").path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), metadata.st_uid == geteuid()
        else { throw POSIXError(.EINVAL) }
        while flock(descriptor, LOCK_EX | (wait ? 0 : LOCK_NB)) != 0 {
            if errno == EINTR { continue }
            if !wait, errno == EWOULDBLOCK { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        try body()
    }

    public static func defaultURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default) -> URL
    {
        if let override = environment[pathEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty
        {
            let expanded = (override as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }

        if let xdgConfigHome = environment[xdgConfigHomeEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !xdgConfigHome.isEmpty
        {
            let expanded = (xdgConfigHome as NSString).expandingTildeInPath
            if (expanded as NSString).isAbsolutePath {
                return URL(fileURLWithPath: expanded, isDirectory: true)
                    .appendingPathComponent(ProductIdentity.configDirectoryName, isDirectory: true)
                    .appendingPathComponent("config.json")
            }
        }

        return home
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(ProductIdentity.configDirectoryName, isDirectory: true)
            .appendingPathComponent("config.json")
    }
}

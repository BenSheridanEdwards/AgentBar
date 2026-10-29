import AgentBarBridge
import CodexBarCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Every credential location and executable is supplied explicitly. Construction performs no I/O.
struct GrokAccountsCommandRuntime: Sendable {
    let paths: AgentBarStatePaths
    let homes: AgentBarHomes
    let executable: URL?
    private var fileManager: FileManager {
        .default
    }

    let now: @Sendable () -> Date
    let newID: @Sendable () -> UUID

    init(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        executable: URL?,
        now: @escaping @Sendable () -> Date = Date.init,
        newID: @escaping @Sendable () -> UUID = UUID.init)
    {
        self.paths = paths
        self.homes = homes
        self.executable = executable
        self.now = now
        self.newID = newID
    }

    private var store: FileManagedGrokAccountStore {
        FileManagedGrokAccountStore(fileURL: self.paths.managedGrokAccounts)
    }

    func list() throws -> [GrokAccountListRow] {
        try self.store.loadAccounts().accounts.map(GrokAccountListRow.init)
    }

    func add() async throws -> GrokAccountListRow {
        guard let executable, self.fileManager.isExecutableFile(atPath: executable.path) else {
            throw GrokAccountsCommandError.executableUnavailable
        }
        // Refuse an unreadable registry before launching an interactive login.
        _ = try self.store.loadAccounts()
        try self.prepareDirectory(self.paths.root)
        try self.prepareDirectory(self.paths.managedGrokHomes)
        let id = self.newID()
        let home = self.paths.managedGrokHomes.appendingPathComponent(id.uuidString, isDirectory: true)
        guard !self.fileManager.fileExists(atPath: home.path) else { throw GrokAccountsCommandError.unsafeHome }
        try self.prepareDirectory(home)
        var committed = false
        defer { if !committed { try? self.removeManagedHome(home) } }

        // Provider-specific by design: Grok login must preserve its unscoped system home.
        let systemHome = self.homes.userHome.appendingPathComponent(".grok", isDirectory: true)
        let before = try self.systemHomeStamp(systemHome)
        var environment = GrokHomeScope.scopedEnvironment(base: self.homes.baseEnvironment, grokHome: home.path)
        environment["HOME"] = self.homes.userHome.path
        do {
            try await Self.login(executable: executable, environment: environment, directory: home)
        } catch {
            throw GrokAccountsCommandError.loginFailed
        }
        guard try before == self.systemHomeStamp(systemHome) else {
            throw GrokAccountsCommandError.systemHomeChanged
        }
        try self.validateManagedHome(home)
        let data = try self.readAuth(home: home)
        guard let credentials = try? GrokCredentialsStore.parse(data: data),
              let userID = credentials.userId?.trimmingCharacters(in: .whitespacesAndNewlines), !userID.isEmpty,
              let email = credentials.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty
        else { throw GrokAccountsCommandError.missingOwner }
        let timestamp = self.now().timeIntervalSince1970
        let account = ManagedGrokAccount(
            id: id,
            email: email,
            userID: userID,
            managedHomePath: home.path,
            createdAt: timestamp,
            updatedAt: timestamp,
            lastAuthenticatedAt: timestamp)
        try self.store.updateAccounts { current in
            guard !current.accounts.contains(where: { $0.userID == userID }) else {
                throw GrokAccountsCommandError.duplicateOwner
            }
            return (ManagedGrokAccountSet(version: current.version, accounts: current.accounts + [account]), ())
        }
        committed = true
        return GrokAccountListRow(account)
    }

    func remove(selector: String) throws -> GrokAccountListRow {
        try self.store.withLock {
            let current = try self.store.loadAccounts()
            let account = try Self.resolve(selector: selector, accounts: current.accounts)
            let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
            try self.validateManagedHome(home)
            if let link = try ManagedLiveCredentialHome.linkedHomeForRemoval(home) {
                let result = try link.commitRemoval {
                    try self.store.storeAccounts(ManagedGrokAccountSet(
                        version: current.version, accounts: current.accounts.filter { $0.id != account.id }))
                }
                guard result != .cleanupFailed else { throw GrokAccountsCommandError.unsafeHome }
                return GrokAccountListRow(account)
            }
            return try GrokManagedHomeFiles.withRoot(self.paths.managedGrokHomes) { directory in
                let quarantine = ".removing-\(UUID().uuidString)"
                let exists = try GrokManagedHomeFiles.quarantine(
                    home.lastPathComponent, to: quarantine, directory: directory)
                do {
                    try self.store.storeAccounts(ManagedGrokAccountSet(
                        version: current.version, accounts: current.accounts.filter { $0.id != account.id }))
                } catch {
                    if exists {
                        try? GrokManagedHomeFiles.move(quarantine, to: home.lastPathComponent, directory: directory)
                    }
                    throw error
                }
                if exists { try GrokManagedHomeFiles.remove(quarantine, directory: directory) }
                return GrokAccountListRow(account)
            }
        }
    }

    static func resolve(selector: String, accounts: [ManagedGrokAccount]) throws -> ManagedGrokAccount {
        let normalized = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID(uuidString: normalized)
        let matches = accounts.filter {
            id == nil ? $0.email.caseInsensitiveCompare(normalized) == .orderedSame : $0.id == id
        }
        guard matches.count == 1, let account = matches.first else {
            throw matches.isEmpty ? GrokAccountsCommandError.unknownAccount : GrokAccountsCommandError.ambiguousAccount
        }
        return account
    }

    static func resolveExecutable(override: String?, environment: [String: String]) throws -> URL {
        let candidates: [String]
        if let override {
            guard override.hasPrefix("/") else { throw GrokAccountsCommandError.executableUnavailable }
            candidates = [override]
        } else {
            candidates = (environment["PATH"] ?? "").split(separator: ":")
                .filter { $0.hasPrefix("/") }.map { "\($0)/grok" }
        }
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw GrokAccountsCommandError.executableUnavailable
        }
        return URL(fileURLWithPath: path)
    }

    private static func login(executable: URL, environment: [String: String], directory: URL) async throws {
        // Complete the external mutation even if the caller is cancelled. Login output goes to stderr
        // so device-auth instructions stay visible without corrupting the command's JSON stdout.
        try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["login"]
            process.environment = environment
            process.currentDirectoryURL = directory
            process.standardInput = FileHandle.standardInput
            process.standardOutput = FileHandle.standardError
            process.standardError = FileHandle.standardError
            try process.run()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                throw GrokAccountsCommandError.loginFailed
            }
        }.value
    }

    private func prepareDirectory(_ url: URL) throws {
        do {
            guard let descriptor = try GrokStoreFile.openDirectory(url, create: true) else {
                throw GrokAccountsCommandError.unsafeHome
            }
            _ = close(descriptor)
        } catch { throw GrokAccountsCommandError.unsafeHome }
    }

    private func validateManagedHome(_ url: URL) throws {
        let root = self.paths.managedGrokHomes.standardizedFileURL
        let home = url.standardizedFileURL
        guard home.deletingLastPathComponent() == root, UUID(uuidString: home.lastPathComponent) != nil
        else { throw GrokAccountsCommandError.unsafeHome }
        do {
            if try ManagedLiveCredentialHome.linkedHomeForRemoval(home) != nil { return }
            if let descriptor = try GrokStoreFile.openDirectory(home, create: false) { _ = close(descriptor) }
        } catch { throw GrokAccountsCommandError.unsafeHome }
    }

    private func readAuth(home: URL) throws -> Data {
        guard let directory = try GrokStoreFile.openDirectory(home, create: false) else {
            throw GrokAccountsCommandError.missingOwner
        }
        defer { _ = close(directory) }
        let descriptor = openat(directory, "auth.json", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw GrokAccountsCommandError.missingOwner }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_uid == getuid(), status.st_nlink == 1, fchmod(descriptor, mode_t(0o600)) == 0
        else { throw GrokAccountsCommandError.missingOwner }
        return try handle.readToEnd() ?? Data()
    }

    private func removeManagedHome(_ url: URL) throws {
        try self.validateManagedHome(url)
        try GrokManagedHomeFiles.withRoot(self.paths.managedGrokHomes) { directory in
            try GrokManagedHomeFiles.remove(url.lastPathComponent, directory: directory)
        }
    }

    private func systemHomeStamp(_ home: URL) throws -> [HomeFileStamp] {
        try [home, home.appendingPathComponent("auth.json")].map { url in
            guard self.fileManager.fileExists(atPath: url.path) else { return HomeFileStamp() }
            let attributes = try self.fileManager.attributesOfItem(atPath: url.path)
            return HomeFileStamp(
                modified: attributes[.modificationDate] as? Date,
                size: attributes[.size] as? UInt64,
                inode: attributes[.systemFileNumber] as? UInt64)
        }
    }
}

private struct HomeFileStamp: Equatable {
    var modified: Date?
    var size: UInt64?
    var inode: UInt64?
}

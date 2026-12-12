import Foundation

package protocol ManagedCodexLoginRunning: Sendable {
    func run(homePath: String, timeout: TimeInterval) async -> CLILoginRunner.Result
}

package protocol ManagedCodexIdentityReading: Sendable {
    func loadAccountIdentity(homePath: String) throws -> CodexAuthBackedAccount
}

package protocol ManagedCodexWorkspaceSelecting: Sendable {
    @MainActor
    func selectWorkspace(
        email: String,
        currentWorkspaceID: String?,
        workspaces: [CodexOpenAIWorkspaceIdentity]) async -> CodexOpenAIWorkspaceIdentity?
}

package enum ManagedCodexAccountServiceError: Error, Equatable {
    case loginFailed(CLILoginRunner.Result)
    case missingEmail
    case savedAccountConflict
    case workspaceSelectionCancelled
    case unsafeManagedHome(String)
}

package struct ManagedCodexRemovalReceipt: Equatable, Sendable {
    package let removedAccountID: UUID
    /// Set when the registry no longer lists the account but its private home could not be deleted.
    package let cleanupWarning: String?

    package static let cleanupWarningMessage =
        "Removed the managed account, but its private home remains in quarantine."
}

@MainActor
package final class ManagedCodexAccountService {
    private let store: any ManagedCodexAccountStoring
    private let homeFactory: any ManagedCodexHomeProducing
    private let loginRunner: any ManagedCodexLoginRunning
    private let identityReader: any ManagedCodexIdentityReading
    private let workspaceResolver: any ManagedCodexWorkspaceResolving
    private let workspaceSelector: any ManagedCodexWorkspaceSelecting
    private let files: any ManagedCodexHomeOperating
    private let fileManager: FileManager
    private let protectedHomes: @Sendable () throws -> [URL]
    private let now: @Sendable () -> Date
    private let newID: @Sendable () -> UUID
    private let removeWebsiteData: @MainActor (ManagedCodexAccount, @MainActor () -> Bool) async -> Void

    package init(
        store: any ManagedCodexAccountStoring,
        homeFactory: any ManagedCodexHomeProducing,
        loginRunner: any ManagedCodexLoginRunning,
        identityReader: any ManagedCodexIdentityReading,
        workspaceResolver: any ManagedCodexWorkspaceResolving,
        workspaceSelector: any ManagedCodexWorkspaceSelecting,
        files: any ManagedCodexHomeOperating = ManagedCodexHomeFilesystem(),
        protectedHomes: @escaping @Sendable () throws -> [URL] = { [] },
        fileManager: FileManager,
        now: @escaping @Sendable () -> Date,
        newID: @escaping @Sendable () -> UUID,
        removeWebsiteData: @escaping @MainActor (ManagedCodexAccount, @MainActor () -> Bool) async -> Void = { _, _ in
        })
    {
        self.store = store
        self.homeFactory = homeFactory
        self.loginRunner = loginRunner
        self.identityReader = identityReader
        self.workspaceResolver = workspaceResolver
        self.workspaceSelector = workspaceSelector
        self.files = files
        self.protectedHomes = protectedHomes
        self.fileManager = fileManager
        self.now = now
        self.newID = newID
        self.removeWebsiteData = removeWebsiteData
    }

    package func authenticateManagedAccount(
        existingAccountID: UUID? = nil,
        label: String? = nil,
        timeout: TimeInterval = 120)
        async throws -> ManagedCodexAccount
    {
        let validatedLabel = try label.map(ManagedCodexAccount.validatedLabel)
        try self.preflightRegistry()
        let homeURL = self.homeFactory.makeHomeURL()
        try self.stageNewHome(homeURL)
        do {
            let committed = try await self.loginAndCommit(
                homeURL: homeURL,
                existingAccountID: existingAccountID,
                label: validatedLabel,
                timeout: timeout)
            self.cleanupReplacedHomes(committed.replacedHomes, keeping: homeURL.path)
            return committed.account
        } catch {
            self.cleanupUncommittedHome(homeURL)
            throw error
        }
    }

    package func removeManagedAccount(id: UUID) async throws -> ManagedCodexRemovalReceipt {
        let (account, receipt) = try ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
            let account = try self.store.loadAccounts().account(id: id)
            return try (account, self.removeManagedAccountLocked(id: id))
        }
        if let account {
            await self.removeWebsiteData(account) {
                (try? self.store.loadAccounts()).map { $0.account(id: id) == nil } ?? false
            }
        }
        return receipt
    }

    private func selectedWorkspaceIdentity(
        email: String,
        homePath: String,
        authenticatedProviderAccountID: String?) async throws -> CodexOpenAIWorkspaceIdentity?
    {
        let workspaces = await self.workspaceResolver.availableWorkspaceIdentities(homePath: homePath)
        guard workspaces.count > 1 else {
            return workspaces.first { $0.workspaceAccountID == authenticatedProviderAccountID }
        }
        guard let selected = await self.workspaceSelector.selectWorkspace(
            email: email,
            currentWorkspaceID: authenticatedProviderAccountID,
            workspaces: workspaces)
        else {
            throw ManagedCodexAccountServiceError.workspaceSelectionCancelled
        }
        return selected
    }

    private func resolvedWorkspaceIdentity(
        homePath: String,
        providerAccountID: String?) async -> CodexOpenAIWorkspaceIdentity?
    {
        guard let providerAccountID else { return nil }
        return await self.workspaceResolver.resolveWorkspaceIdentity(
            homePath: homePath,
            providerAccountID: providerAccountID)
    }

    private func reconciledExistingAccount(
        authenticatedEmail: String,
        providerAccountID: String?,
        existingAccountID: UUID?,
        snapshot: ManagedCodexAccountSet)
        -> ManagedCodexAccount?
    {
        if let providerAccountID,
           let existingByProviderAccountID = snapshot.account(
               email: authenticatedEmail,
               providerAccountID: providerAccountID)
        {
            return existingByProviderAccountID
        }
        if let existingAccountID,
           let existingByID = snapshot.account(id: existingAccountID),
           existingByID.email == Self.normalizeEmail(authenticatedEmail),
           providerAccountID == nil || existingByID.effectiveWorkspaceAccountID == nil
        {
            return existingByID
        }
        guard providerAccountID == nil else {
            return nil
        }
        // Email-only reconciliation is a legacy/hardening fallback. Once an auth payload carries a
        // provider account ID, matching must stay on that ID so same-email workspaces can coexist.
        return snapshot.account(email: authenticatedEmail)
    }

    private func replacedAccountIDs(
        authenticatedEmail: String,
        providerAccountID: String?,
        matchedAccountID: UUID?,
        snapshot: ManagedCodexAccountSet) -> Set<UUID>
    {
        var ids: Set<UUID> = []
        let normalizedEmail = Self.normalizeEmail(authenticatedEmail)
        if let matchedAccountID {
            ids.insert(matchedAccountID)
        }

        if providerAccountID != nil {
            let legacySameEmailIDs = snapshot.accounts
                .filter {
                    $0.id != matchedAccountID &&
                        $0.effectiveWorkspaceAccountID == nil &&
                        $0.email == normalizedEmail
                }
                .map(\.id)
            ids.formUnion(legacySameEmailIDs)
        }

        return ids
    }

    private func canReplaceLegacyAccount(_ account: ManagedCodexAccount, providerAccountID: String?) -> Bool {
        do {
            let data = try CodexCredentialFileAccess.read(at: CodexAuthFingerprint.authFileURL(
                homePath: account.managedHomePath))
            let identity = try PreparedPromotionContextBuilder.runtimeAccount(from: data)
            // Email-only metadata cannot authorize deleting another workspace or owner's credentials.
            guard identity.email == nil || identity.email == account.email else { return false }
            switch identity.identity {
            case let .providerAccount(id):
                return id == providerAccountID
            case let .emailOnly(normalizedEmail):
                return providerAccountID == nil && normalizedEmail == account.email
            case .unresolved:
                return false
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    private static func normalizeEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func persistedProviderMetadata(
        authenticatedProviderAccountID: String?,
        resolvedWorkspaceIdentity: CodexOpenAIWorkspaceIdentity?,
        existingAccount: ManagedCodexAccount?) -> (
        providerAccountID: String?,
        workspaceLabel: String?,
        workspaceAccountID: String?)
    {
        if let authenticatedProviderAccountID {
            let isExistingProviderMatch =
                existingAccount?.effectiveWorkspaceAccountID == authenticatedProviderAccountID
            return (
                providerAccountID: authenticatedProviderAccountID,
                workspaceLabel: resolvedWorkspaceIdentity?.workspaceLabel
                    ?? (isExistingProviderMatch ? existingAccount?.workspaceLabel : nil),
                workspaceAccountID: resolvedWorkspaceIdentity?.workspaceAccountID ??
                    (isExistingProviderMatch ? existingAccount?.workspaceAccountID : nil) ??
                    authenticatedProviderAccountID)
        }

        guard let existingAccount, existingAccount.effectiveWorkspaceAccountID != nil else {
            return (providerAccountID: nil, workspaceLabel: nil, workspaceAccountID: nil)
        }

        return (
            providerAccountID: existingAccount.providerAccountID,
            workspaceLabel: existingAccount.workspaceLabel,
            workspaceAccountID: existingAccount.effectiveWorkspaceAccountID)
    }
}

private struct AuthenticatedCommit {
    var account: ManagedCodexAccount
    var replacedHomes: [String]
}

private struct LoginCommitRequest {
    var homeURL: URL
    var rawEmail: String
    var providerAccountID: String?
    var workspaceIdentity: CodexOpenAIWorkspaceIdentity?
    var existingAccountID: UUID?
    var label: String?
}

extension ManagedCodexAccountService {
    private func preflightRegistry() throws {
        if let metadataStore = self.store as? any ManagedCodexAccountMetadataLoading {
            _ = try metadataStore.loadAccountMetadata()
            return
        }
        _ = try self.store.loadAccounts()
    }

    private func stageNewHome(_ homeURL: URL) throws {
        do {
            try self.files.prepareNewHome(homeURL, root: self.homeFactory.root)
        } catch {
            throw self.refusingUnsafe(error, path: homeURL.path)
        }
    }

    private func loginAndCommit(
        homeURL: URL,
        existingAccountID: UUID?,
        label: String?,
        timeout: TimeInterval) async throws -> AuthenticatedCommit
    {
        let result = await self.loginRunner.run(homePath: homeURL.path, timeout: timeout)
        guard case .success = result.outcome else { throw ManagedCodexAccountServiceError.loginFailed(result) }
        try self.harden(homeURL)
        let identity = try self.identityReader.loadAccountIdentity(homePath: homeURL.path)
        guard let rawEmail = identity.email?.trimmingCharacters(in: .whitespacesAndNewlines), !rawEmail.isEmpty else {
            throw ManagedCodexAccountServiceError.missingEmail
        }
        let authenticatedProviderAccountID = Self.providerAccountID(from: identity)
        let selectedWorkspace = try await self.selectedWorkspaceIdentity(
            email: rawEmail,
            homePath: homeURL.path,
            authenticatedProviderAccountID: authenticatedProviderAccountID)
        let providerAccountID = selectedWorkspace?.workspaceAccountID ?? authenticatedProviderAccountID
        let workspaceIdentity = await self.workspaceIdentity(
            selected: selectedWorkspace,
            homePath: homeURL.path,
            providerAccountID: providerAccountID)
        return try self.commitLogin(LoginCommitRequest(
            homeURL: homeURL,
            rawEmail: rawEmail,
            providerAccountID: providerAccountID,
            workspaceIdentity: workspaceIdentity,
            existingAccountID: existingAccountID,
            label: label))
    }

    private func harden(_ homeURL: URL) throws {
        do {
            try self.files.hardenStagedHome(homeURL)
        } catch {
            throw self.refusingUnsafe(error, path: homeURL.path)
        }
    }

    private static func providerAccountID(from identity: CodexAuthBackedAccount) -> String? {
        switch identity.identity {
        case let .providerAccount(id):
            ManagedCodexAccount.normalizeWorkspaceAccountID(id)
        case .emailOnly, .unresolved:
            nil
        }
    }

    private func workspaceIdentity(
        selected: CodexOpenAIWorkspaceIdentity?,
        homePath: String,
        providerAccountID: String?) async -> CodexOpenAIWorkspaceIdentity?
    {
        if let selected { return selected }
        return await self.resolvedWorkspaceIdentity(homePath: homePath, providerAccountID: providerAccountID)
    }

    private func commitLogin(_ request: LoginCommitRequest) throws -> AuthenticatedCommit {
        let now = self.now().timeIntervalSince1970
        return try ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
            let snapshot = try self.store.loadAccounts()
            let replacementSnapshot = try ManagedCodexAccountSet(
                version: snapshot.version,
                accounts: snapshot.accounts.filter {
                    guard $0.email == Self.normalizeEmail(request.rawEmail), $0.effectiveWorkspaceAccountID == nil
                    else { return true }
                    let canReplace = self.canReplaceLegacyAccount($0, providerAccountID: request.providerAccountID)
                    guard canReplace || request.providerAccountID != nil else {
                        throw ManagedCodexAccountServiceError.savedAccountConflict
                    }
                    return canReplace
                })
            let existing = self.reconciledExistingAccount(
                authenticatedEmail: request.rawEmail,
                providerAccountID: request.providerAccountID,
                existingAccountID: request.existingAccountID,
                snapshot: replacementSnapshot)
            let persistedMetadata = self.persistedProviderMetadata(
                authenticatedProviderAccountID: request.providerAccountID,
                resolvedWorkspaceIdentity: request.workspaceIdentity,
                existingAccount: existing)
            let account = ManagedCodexAccount(
                id: existing?.id ?? self.newID(),
                email: request.rawEmail,
                providerAccountID: persistedMetadata.providerAccountID,
                workspaceLabel: persistedMetadata.workspaceLabel,
                workspaceAccountID: persistedMetadata.workspaceAccountID,
                authFingerprint: CodexAuthFingerprint.fingerprint(
                    homePath: request.homeURL.path,
                    fileManager: self.fileManager),
                managedHomePath: request.homeURL.path,
                createdAt: existing?.createdAt ?? now,
                updatedAt: now,
                lastAuthenticatedAt: now,
                label: request.label ?? existing?.label)
            let replacedAccountIDs = self.replacedAccountIDs(
                authenticatedEmail: request.rawEmail,
                providerAccountID: request.providerAccountID,
                matchedAccountID: existing?.id,
                snapshot: replacementSnapshot)
            let replacedHomes = snapshot.accounts
                .filter { replacedAccountIDs.contains($0.id) }
                .map(\.managedHomePath)
            let updatedSnapshot = ManagedCodexAccountSet(
                version: snapshot.version,
                accounts: snapshot.accounts.filter { replacedAccountIDs.contains($0.id) == false } + [account])
            try self.persist(updatedSnapshot, mutation: .addOrReauth)
            return AuthenticatedCommit(account: account, replacedHomes: replacedHomes)
        }
    }

    private func cleanupReplacedHomes(_ paths: [String], keeping currentPath: String) {
        try? ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
            let referencedHomes = try Set(self.store.loadAccounts().accounts.map(\.managedHomePath))
            for path in paths where path != currentPath && referencedHomes.contains(path) == false {
                self.cleanupUncommittedHome(URL(fileURLWithPath: path, isDirectory: true))
            }
        }
    }

    private func cleanupUncommittedHome(_ homeURL: URL) {
        do {
            let removed = try self.files.removeUncommittedHome(
                homeURL,
                root: self.homeFactory.root,
                protected: self.protectedHomes())
            if removed {
                FileManagedCodexAccountStore.logHomeDeletion(mutation: .addOrReauth)
            }
        } catch {
            return
        }
    }

    private func removeManagedAccountLocked(id: UUID) throws -> ManagedCodexRemovalReceipt {
        let snapshot = try self.store.loadAccounts()
        guard let account = snapshot.account(id: id) else {
            return ManagedCodexRemovalReceipt(removedAccountID: id, cleanupWarning: nil)
        }
        let remaining = snapshot.accounts.filter { $0.id != id }
        if remaining.contains(where: { $0.managedHomePath == account.managedHomePath }) {
            try self.persist(
                ManagedCodexAccountSet(version: snapshot.version, accounts: remaining),
                mutation: .remove)
            return ManagedCodexRemovalReceipt(removedAccountID: id, cleanupWarning: nil)
        }
        let homeURL = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        let result: ManagedHomeCommitResult
        do {
            result = try self.files.commitRemoval(
                home: homeURL,
                root: self.homeFactory.root,
                protected: self.protectedHomes())
            {
                try self.persist(
                    ManagedCodexAccountSet(version: snapshot.version, accounts: remaining),
                    mutation: .remove)
            }
        } catch {
            throw self.refusingUnsafe(error, path: account.managedHomePath)
        }
        if result == .removed {
            FileManagedCodexAccountStore.logHomeDeletion(mutation: .remove)
        }
        let warning = result == .cleanupFailed ? ManagedCodexRemovalReceipt.cleanupWarningMessage : nil
        return ManagedCodexRemovalReceipt(removedAccountID: id, cleanupWarning: warning)
    }

    private func persist(
        _ accounts: ManagedCodexAccountSet,
        mutation: FileManagedCodexAccountStore.Mutation) throws
    {
        try FileManagedCodexAccountStore.$mutation.withValue(mutation) {
            try self.store.storeAccounts(accounts)
        }
    }

    private func refusingUnsafe(_ error: Error, path: String) -> Error {
        guard error is ManagedPrivateDirectoryError else { return error }
        return ManagedCodexAccountServiceError.unsafeManagedHome(path)
    }
}

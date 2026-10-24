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
    case workspaceSelectionCancelled
    case unsafeManagedHome(String)
}

@MainActor
package final class ManagedCodexAccountService {
    private let store: any ManagedCodexAccountStoring
    private let homeFactory: any ManagedCodexHomeProducing
    private let loginRunner: any ManagedCodexLoginRunning
    private let identityReader: any ManagedCodexIdentityReading
    private let workspaceResolver: any ManagedCodexWorkspaceResolving
    private let workspaceSelector: any ManagedCodexWorkspaceSelecting
    private let fileManager: FileManager
    private let now: @Sendable () -> Date
    private let newID: @Sendable () -> UUID

    package init(
        store: any ManagedCodexAccountStoring,
        homeFactory: any ManagedCodexHomeProducing,
        loginRunner: any ManagedCodexLoginRunning,
        identityReader: any ManagedCodexIdentityReading,
        workspaceResolver: any ManagedCodexWorkspaceResolving,
        workspaceSelector: any ManagedCodexWorkspaceSelecting,
        fileManager: FileManager,
        now: @escaping @Sendable () -> Date,
        newID: @escaping @Sendable () -> UUID)
    {
        self.store = store
        self.homeFactory = homeFactory
        self.loginRunner = loginRunner
        self.identityReader = identityReader
        self.workspaceResolver = workspaceResolver
        self.workspaceSelector = workspaceSelector
        self.fileManager = fileManager
        self.now = now
        self.newID = newID
    }

    package func authenticateManagedAccount(
        existingAccountID: UUID? = nil,
        timeout: TimeInterval = 120)
        async throws -> ManagedCodexAccount
    {
        let homeURL = self.homeFactory.makeHomeURL()
        try self.fileManager.createDirectory(at: homeURL, withIntermediateDirectories: true)
        let account: ManagedCodexAccount
        let existingHomePathsToDelete: [String]

        do {
            let result = await self.loginRunner.run(homePath: homeURL.path, timeout: timeout)
            guard case .success = result.outcome else { throw ManagedCodexAccountServiceError.loginFailed(result) }

            let identity = try self.identityReader.loadAccountIdentity(homePath: homeURL.path)
            guard let rawEmail = identity.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawEmail.isEmpty
            else {
                throw ManagedCodexAccountServiceError.missingEmail
            }
            let authenticatedProviderAccountID: String? = switch identity.identity {
            case let .providerAccount(id):
                ManagedCodexAccount.normalizeWorkspaceAccountID(id)
            case .emailOnly, .unresolved:
                nil
            }
            let selectedWorkspace = try await self.selectedWorkspaceIdentity(
                email: rawEmail,
                homePath: homeURL.path,
                authenticatedProviderAccountID: authenticatedProviderAccountID)
            let providerAccountID = selectedWorkspace?.workspaceAccountID ?? authenticatedProviderAccountID
            let workspaceIdentity: CodexOpenAIWorkspaceIdentity? = if let selectedWorkspace {
                selectedWorkspace
            } else {
                await self.resolvedWorkspaceIdentity(
                    homePath: homeURL.path,
                    providerAccountID: providerAccountID)
            }

            let now = self.now().timeIntervalSince1970
            let committed = try ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
                let snapshot = try self.store.loadAccounts()
                let existing = self.reconciledExistingAccount(
                    authenticatedEmail: rawEmail,
                    providerAccountID: providerAccountID,
                    existingAccountID: existingAccountID,
                    snapshot: snapshot)
                let persistedMetadata = self.persistedProviderMetadata(
                    authenticatedProviderAccountID: providerAccountID,
                    resolvedWorkspaceIdentity: workspaceIdentity,
                    existingAccount: existing)

                let account = ManagedCodexAccount(
                    id: existing?.id ?? self.newID(),
                    email: rawEmail,
                    providerAccountID: persistedMetadata.providerAccountID,
                    workspaceLabel: persistedMetadata.workspaceLabel,
                    workspaceAccountID: persistedMetadata.workspaceAccountID,
                    authFingerprint: CodexAuthFingerprint.fingerprint(
                        homePath: homeURL.path,
                        fileManager: self.fileManager),
                    managedHomePath: homeURL.path,
                    createdAt: existing?.createdAt ?? now,
                    updatedAt: now,
                    lastAuthenticatedAt: now)
                let replacedAccountIDs = self.replacedAccountIDs(
                    authenticatedEmail: rawEmail,
                    providerAccountID: providerAccountID,
                    existingAccountID: existingAccountID,
                    matchedAccountID: existing?.id,
                    snapshot: snapshot)
                let existingHomePathsToDelete = snapshot.accounts
                    .filter { replacedAccountIDs.contains($0.id) }
                    .map(\.managedHomePath)

                let updatedSnapshot = ManagedCodexAccountSet(
                    version: snapshot.version,
                    accounts: snapshot.accounts.filter { replacedAccountIDs.contains($0.id) == false } + [account])
                try FileManagedCodexAccountStore.$mutation.withValue(.addOrReauth) {
                    try self.store.storeAccounts(updatedSnapshot)
                }
                return (account, existingHomePathsToDelete)
            }
            account = committed.0
            existingHomePathsToDelete = committed.1
        } catch {
            try? self.removeManagedHomeIfSafe(atPath: homeURL.path, mutation: .addOrReauth)
            throw error
        }

        try? ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
            let referencedHomes = try Set(self.store.loadAccounts().accounts.map(\.managedHomePath))
            for path in existingHomePathsToDelete where path != homeURL.path && !referencedHomes.contains(path) {
                try? self.removeManagedHomeIfSafe(atPath: path, mutation: .addOrReauth)
            }
        }
        return account
    }

    package func removeManagedAccount(id: UUID) async throws {
        try ManagedCodexAccountLock.withLock(at: self.store.lockURL) {
            try self.removeManagedAccountLocked(id: id)
        }
    }

    private func removeManagedAccountLocked(id: UUID) throws {
        let snapshot = try self.store.loadAccounts()
        guard let account = snapshot.account(id: id) else { return }

        let remaining = snapshot.accounts.filter { $0.id != id }
        try FileManagedCodexAccountStore.$mutation.withValue(.remove) {
            try self.store.storeAccounts(ManagedCodexAccountSet(
                version: snapshot.version,
                accounts: remaining))
        }

        let homeStillReferenced = remaining.contains { $0.managedHomePath == account.managedHomePath }
        if homeStillReferenced == false {
            try? self.removeManagedHomeIfSafe(atPath: account.managedHomePath, mutation: .remove)
        }
    }

    private func removeManagedHomeIfSafe(atPath path: String, mutation: FileManagedCodexAccountStore.Mutation) throws {
        let homeURL = URL(fileURLWithPath: path, isDirectory: true)
        try self.homeFactory.validateManagedHomeForDeletion(homeURL)
        if self.fileManager.fileExists(atPath: homeURL.path) {
            try self.fileManager.removeItem(at: homeURL)
            FileManagedCodexAccountStore.logHomeDeletion(mutation: mutation)
        }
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
        existingAccountID: UUID?,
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

        guard let existingAccountID,
              existingAccountID != matchedAccountID,
              let existingByID = snapshot.account(id: existingAccountID)
        else {
            return ids
        }

        if existingByID.effectiveWorkspaceAccountID == nil,
           existingByID.email == normalizedEmail,
           providerAccountID != nil
        {
            ids.insert(existingAccountID)
        }
        return ids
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

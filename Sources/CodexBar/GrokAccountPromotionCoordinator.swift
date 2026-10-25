import AgentBarBridge
import CodexBarCore
import Foundation

/// App-only machine promotion. GrokHomeSwitcher continues to return environments for bots.
@MainActor
struct GrokAccountPromotionCoordinator {
    let store: FileManagedGrokAccountStore
    let homes: AgentBarHomes
    let audit: AppAccountSwitchAudit

    private var liveAuth: URL {
        self.homes.userHome.appendingPathComponent(".grok", isDirectory: true)
            .resolvingSymlinksInPath().appendingPathComponent("auth.json")
    }

    func liveManagedAccountID() throws -> UUID? {
        let accounts = try self.store.loadAccounts().accounts
        let ref = try GrokLiveAccountMatcher(homes: .init(baseEnvironment: [:], userHome: self.homes.userHome))
            .liveAccount(in: accounts)
        return ref.flatMap { UUID(uuidString: $0.opaqueID) }
    }

    @discardableResult
    func promote(managedAccountID: UUID) async throws -> String? {
        do {
            try self.store.withLock { try self.promoteLocked(id: managedAccountID) }
        } catch {
            await self.audit.record(provider: .grok, targetID: managedAccountID.uuidString, succeeded: false)
            throw AppAccountPromotionError(
                message: "Could not safely switch Grok. Check saved authentication and retry.")
        }
        let audited = await self.audit.record(provider: .grok, targetID: managedAccountID.uuidString, succeeded: true)
        return audited ? nil : "Grok switched, but the switch audit could not be written."
    }

    private func promoteLocked(id: UUID) throws {
        let accounts = try self.store.loadAccounts().accounts
        guard let target = accounts.first(where: { $0.id == id }) else { throw self.refusal }
        let targetURL = try self.authURL(target)
        guard let targetData = try AppLiveCredentialFile.read(targetURL) else { throw self.refusal }
        let targetCredentials = try GrokCredentialsStore.parse(data: targetData)
        guard let targetUser = targetCredentials.userId, !targetUser.isEmpty,
              target.matchesOwner(userID: targetUser, email: targetCredentials.email),
              accounts.filter({ $0.matchesOwner(userID: targetUser, email: targetCredentials.email) }).count == 1
        else { throw self.refusal }
        let original = try AppLiveCredentialFile.read(self.liveAuth)
        if let original {
            let current = try GrokCredentialsStore.parse(data: original)
            guard let user = current.userId, !user.isEmpty else { throw self.refusal }
            let owners = accounts.filter { $0.matchesOwner(userID: user, email: current.email) }
            // Unknown live accounts need an explicit managed import before they can be displaced.
            guard owners.count == 1, let owner = owners.first else { throw self.refusal }
            if owner.id == target.id { return }
            let ownerURL = try self.authURL(owner)
            if let previous = try AppLiveCredentialFile.read(ownerURL) {
                let credentials = try GrokCredentialsStore.parse(data: previous)
                guard owner.matchesOwner(userID: credentials.userId, email: credentials.email)
                else { throw self.refusal }
            }
            try AppLiveCredentialFile.backup(original, beside: self.liveAuth)
            try AppLiveCredentialFile.write(original, to: ownerURL) {
                guard try AppLiveCredentialFile.read(self.liveAuth) == original else { throw self.refusal }
            }
        }
        try AppLiveCredentialFile.write(targetData, to: self.liveAuth) {
            guard try AppLiveCredentialFile.read(self.liveAuth) == original,
                  try AppLiveCredentialFile.read(targetURL) == targetData else { throw self.refusal }
        }
    }

    private func authURL(_ account: ManagedGrokAccount) throws -> URL {
        guard let path = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: self.homes.userHome)
        else { throw self.refusal }
        let home = URL(fileURLWithPath: path)
        guard !ManagedPrivateDirectory.referencesProtectedHome(
            home, protected: [self.liveAuth.deletingLastPathComponent()]),
            try !(self.store.loadAccounts()).accounts.contains(where: {
                $0.id != account.id && URL(fileURLWithPath: $0.managedHomePath).standardizedFileURL == home
                    .standardizedFileURL
            })
        else { throw self.refusal }
        return home.appendingPathComponent("auth.json")
    }

    private var refusal: AppAccountPromotionError {
        AppAccountPromotionError(message: "Grok account ownership could not be preserved safely.")
    }
}

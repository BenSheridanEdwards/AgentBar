import AgentBarBridge
import CodexBarCore
import Foundation

/// App-only machine promotion. Bots retain their existing home paths and account identities.
struct GrokAccountPromotionCoordinator: Sendable {
    let store: FileManagedGrokAccountStore
    let homes: AgentBarHomes
    let audit: AppAccountSwitchAudit

    private var liveHome: URL {
        get throws { try self.homes.grokLiveHome().resolvingSymlinksInPath() }
    }

    func liveManagedAccountID() throws -> UUID? {
        let accounts = try self.store.loadAccounts().accounts
        let ref = try GrokLiveAccountMatcher(homes: self.homes).liveAccount(in: accounts)
        return ref.flatMap { UUID(uuidString: $0.opaqueID) }
    }

    @discardableResult
    @concurrent
    func promote(managedAccountID: UUID) async throws -> String? {
        let from = try? self.liveManagedAccountID()?.uuidString
        do {
            try self.store.withLock { try self.promoteLocked(id: managedAccountID) }
        } catch {
            await self.audit.record(
                provider: .grok,
                targetID: managedAccountID.uuidString,
                fromID: from,
                succeeded: false,
                refusal: AppAccountSwitchAudit.refusal(for: error))
            throw error
        }
        let audited = await self.audit.record(
            provider: .grok,
            targetID: managedAccountID.uuidString,
            fromID: from,
            succeeded: true)
        return AppAccountSwitchAudit.restartWarning(provider: "grok", audited: audited)
    }

    private func promoteLocked(id: UUID) throws {
        let liveHome = try self.liveHome
        let liveAuth = liveHome.appendingPathComponent("auth.json")
        let accounts = try self.store.loadAccounts().accounts
        guard let target = accounts.first(where: { $0.id == id }) else {
            throw AppAccountPromotionError(
                message: "The selected Grok account is no longer available.",
                refusal: .unknownTarget)
        }
        let targetHome = try self.home(target, accounts: accounts, liveHome: liveHome)
        let targetLink = ManagedLiveCredentialHome(home: targetHome, live: liveHome)
        let targetLinked = try targetLink.isLinked()
        let targetURL = (targetLinked ? liveHome : targetHome).appendingPathComponent("auth.json")
        guard let targetData = try AppLiveCredentialFile.read(targetURL) else {
            throw AppAccountPromotionError(
                message: "Saved Grok authentication is missing. Re-authenticate this account.")
        }
        let targetCredentials = try GrokCredentialsStore.parse(data: targetData)
        guard let targetUser = targetCredentials.userId, !targetUser.isEmpty,
              target.matchesOwner(userID: targetUser, email: targetCredentials.email),
              accounts.filter({ $0.matchesOwner(userID: targetUser, email: targetCredentials.email) }).count == 1
        else { throw self.refusal }
        let original = try AppLiveCredentialFile.read(liveAuth)
        var ownerURL: URL?
        var ownerPrevious: Data?
        var ownerPublished: Data?
        var ownerLink: ManagedLiveCredentialHome?
        var ownerWasLinked = false
        if let original {
            let current = try GrokCredentialsStore.parse(data: original)
            guard let user = current.userId, !user.isEmpty else { throw self.refusal }
            let owners = accounts.filter { $0.matchesOwner(userID: user, email: current.email) }
            guard owners.count == 1, let owner = owners.first else { throw self.refusal }
            if owner.id == target.id {
                if !targetLinked {
                    let newest = try CredentialFreshness.newest(live: original, managed: targetData, format: .grok)
                    try AppLiveCredentialFile.backup(original, beside: liveAuth)
                    try AppLiveCredentialFile.write(newest, to: liveAuth) {
                        guard try AppLiveCredentialFile.read(liveAuth) == original else { throw self.refusal }
                    }
                    do {
                        try targetLink.attach(expectedAuth: targetData)
                    } catch {
                        try self.restoreLiveIfUnchanged(original: original, published: newest, at: liveAuth)
                        throw error
                    }
                }
                return
            }
            let home = try self.home(owner, accounts: accounts, liveHome: liveHome)
            let link = ManagedLiveCredentialHome(home: home, live: liveHome)
            ownerWasLinked = try link.isLinked()
            let previousURL = (ownerWasLinked ? liveHome : home).appendingPathComponent("auth.json")
            let previous = try AppLiveCredentialFile.read(previousURL)
            if let previous {
                let credentials = try GrokCredentialsStore.parse(data: previous)
                guard owner.matchesOwner(userID: credentials.userId, email: credentials.email)
                else { throw self.refusal }
                try AppLiveCredentialFile.backup(previous, beside: previousURL)
            }
            let preserved = try previous
                .map { try CredentialFreshness.newest(live: original, managed: $0, format: .grok) }
                ?? original
            try AppLiveCredentialFile.backup(original, beside: liveAuth)
            guard try AppLiveCredentialFile.read(liveAuth) == original,
                  try AppLiveCredentialFile.read(previousURL) == previous else { throw self.changed }
            if ownerWasLinked {
                try link.detach(auth: preserved)
            } else {
                try AppLiveCredentialFile.write(preserved, to: previousURL) {
                    guard try AppLiveCredentialFile.read(liveAuth) == original,
                          try AppLiveCredentialFile.read(previousURL) == previous else { throw self.changed }
                }
            }
            ownerURL = home.appendingPathComponent("auth.json")
            ownerPrevious = previous
            ownerPublished = preserved
            ownerLink = link
        }
        do {
            try AppLiveCredentialFile.write(targetData, to: liveAuth) {
                guard try AppLiveCredentialFile.read(liveAuth) == original,
                      try AppLiveCredentialFile.read(targetURL) == targetData,
                      try ownerURL.map({ try AppLiveCredentialFile.read($0) == ownerPublished }) ?? true
                else { throw self.changed }
            }
            try targetLink.attach(expectedAuth: targetData)
        } catch {
            // Never overwrite an external refresh while undoing our own partial publication.
            try self.restoreLiveIfUnchanged(original: original, published: targetData, at: liveAuth)
            try self.rollbackOwner(
                url: ownerURL,
                previous: ownerPrevious,
                published: ownerPublished,
                link: ownerWasLinked ? ownerLink : nil)
            throw error
        }
    }

    private func restoreLiveIfUnchanged(original: Data?, published: Data, at url: URL) throws {
        guard try AppLiveCredentialFile.read(url) == published else { return }
        if let original {
            try AppLiveCredentialFile.write(original, to: url) {
                guard try AppLiveCredentialFile.read(url) == published else { throw self.changed }
            }
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func rollbackOwner(url: URL?, previous: Data?, published: Data?, link: ManagedLiveCredentialHome?) throws {
        guard let url, try AppLiveCredentialFile.read(url) == published else { return }
        if let link, let published {
            try link.attach(expectedAuth: published)
        } else if let previous {
            try AppLiveCredentialFile.write(previous, to: url) {
                guard try AppLiveCredentialFile.read(url) == published else { throw self.changed }
            }
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func home(_ account: ManagedGrokAccount, accounts: [ManagedGrokAccount], liveHome: URL) throws -> URL {
        guard let path = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: self.homes.userHome)
        else { throw AppAccountPromotionError(message: "The saved Grok home must be an absolute path.") }
        let home = URL(fileURLWithPath: path)
        let linked = try ManagedLiveCredentialHome(home: home, live: liveHome).isLinked()
        guard !accounts.contains(where: {
            $0.id != account.id && URL(fileURLWithPath: $0.managedHomePath).resolvingSymlinksInPath()
                .standardizedFileURL == home.resolvingSymlinksInPath().standardizedFileURL
        }), linked || !ManagedPrivateDirectory.referencesProtectedHome(home, protected: [liveHome])
        else { throw self.refusal }
        return home
    }

    private var changed: AppAccountPromotionError {
        .init(message: "Grok authentication changed during the switch. Try again.", refusal: .liveAccountInUse)
    }

    private var refusal: AppAccountPromotionError {
        .init(
            message: "Grok account ownership could not be preserved safely. Import or repair the saved accounts first.")
    }
}

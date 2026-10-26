import AgentBarKit
import CodexBarCore
import Foundation

/// Reads identity evidence without refreshing credentials or consulting a process-wide home.
public struct CodexLiveAccountMatcher: Sendable {
    private let liveHomeURL: URL
    private let reader: any CodexAuthMaterialReading

    public init(liveHomeURL: URL) {
        self.init(liveHomeURL: liveHomeURL, reader: DefaultCodexAuthMaterialReader())
    }

    package init(liveHomeURL: URL, reader: any CodexAuthMaterialReading) {
        self.liveHomeURL = liveHomeURL
        self.reader = reader
    }

    /// Resolve runtime identity, preferring a managed reference over the unmatched system account.
    @MainActor
    public func liveAccount(in accounts: [ManagedCodexAccount]) throws(SwitchRefusal) -> AccountRef? {
        guard try self.inspect(self.liveHomeURL) != nil else { return nil }
        for account in accounts where (try? self.isLive(account)) == true {
            return AccountRef(provider: .codex, source: .codexManaged, opaqueID: account.id.uuidString)
        }
        return AccountRef(provider: .codex, source: .codexSystem, opaqueID: "live")
    }

    @MainActor
    public func isLive(_ account: ManagedCodexAccount) throws(SwitchRefusal) -> Bool {
        do {
            try ManagedCodexLinkedHomeOwner.validate(account)
        } catch {
            throw SwitchRefusal(code: .credential, detail: "The saved account no longer owns its linked Codex home")
        }
        let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        guard let target = try self.inspect(home, expectedAccount: account) else {
            throw SwitchRefusal(code: .credential, detail: "Target account credentials are unavailable")
        }
        if let selectedWorkspace = account.effectiveWorkspaceAccountID,
           target.identity != .providerAccount(id: selectedWorkspace)
        {
            // A home override cannot select a workspace different from its native auth default.
            // Comparing the selected workspace alone could miss a duplicate of the live credential.
            throw SwitchRefusal(code: .adapterFailed, detail: "The selected workspace differs from the saved account")
        }
        guard let live = try self.inspect(self.liveHomeURL) else { return false }
        let identity = account.effectiveWorkspaceAccountID.map { CodexIdentity.providerAccount(id: $0) }
            ?? target.identity
        return CodexIdentityMatcher.matches(identity, lhsEmail: target.email, live.identity, rhsEmail: live.email)
    }

    @MainActor
    private func inspect(_ home: URL, expectedAccount: ManagedCodexAccount? = nil)
        throws(SwitchRefusal) -> CodexAuthBackedAccount?
    {
        let binding = expectedAccount.map { ManagedCodexLinkedHomeOwner.environment(base: [:], account: $0) }
        do {
            guard let data = try self.reader.readAuthData(homeURL: home) else { return nil }
            if let binding { try ManagedCodexLinkedHomeOwner.validateRead(data, home: home, environment: binding) }
            _ = try CodexOAuthCredentialsStore.parse(data: data)
            let account = try PreparedPromotionContextBuilder.runtimeAccount(from: data)
            guard account.identity != .unresolved else { throw CodexOAuthCredentialsError.missingTokens }
            return account
        } catch {
            throw SwitchRefusal(code: .credential, detail: "Account identity could not be read safely")
        }
    }

    /// Supply an explicit CODEX_HOME even when the caller uses the default home. The upstream promotion
    /// transaction otherwise asks FileManager for the real user's home instead of the injected userHome.
    package static func liveHomeURL(homes: AgentBarHomes) throws(SwitchRefusal) -> URL {
        guard let home = CodexHomeScope.homeURL(env: homes.baseEnvironment, userHome: homes.userHome) else {
            throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar requires an absolute Codex home path")
        }
        return home
    }
}

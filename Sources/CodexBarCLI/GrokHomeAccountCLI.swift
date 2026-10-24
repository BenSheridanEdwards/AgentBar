import CodexBarCore
import Foundation

/// A home with account ownership metadata, never a copied token.
struct GrokHomeCLIAccount: Equatable, Sendable {
    static let systemID = "system"

    let id: String
    let email: String?
    let userID: String?
    let homePath: String
    let active: Bool
    var owner: ManagedGrokAccount?

    var label: String {
        self.email ?? (self.id == Self.systemID ? "System" : self.id)
    }

    var cacheKey: String {
        "grok-home:\(self.id)"
    }

    var dashboardAccount: DashboardUsageAccount {
        DashboardUsageAccount(id: self.cacheKey, label: self.label, active: self.active)
    }

    func validate(credentials: GrokCredentials, snapshot: UsageSnapshot? = nil) throws {
        guard let owner else { return }
        guard owner.matchesOwner(userID: credentials.userId, email: credentials.email) else {
            throw GrokHomeAccountCLIError.foreignCredential
        }
        // Provider-specific by design: Grok's usage identity must agree with the selected home owner.
        if let snapshot {
            guard let fetchedEmail = snapshot.identity(for: .grok)?.accountEmail,
                  !ManagedGrokAccount.normalizeEmail(fetchedEmail).isEmpty,
                  ManagedGrokAccount.normalizeEmail(fetchedEmail) == ManagedGrokAccount.normalizeEmail(owner.email)
            else { throw GrokHomeAccountCLIError.foreignCredential }
        }
    }
}

enum GrokHomeAccountCLIError: LocalizedError, Equatable {
    case accountNotFound(String)
    case unreadableAccountStore
    case foreignCredential

    var errorDescription: String? {
        switch self {
        case .accountNotFound:
            "No Grok account matches the selector. Use an account email, id, or 'system'."
        case .unreadableAccountStore:
            "Agent Bar could not read the managed Grok account list."
        case .foreignCredential:
            "foreign-credential"
        }
    }
}

enum GrokHomeAccountCLI {
    typealias CredentialLoader = @Sendable ([String: String]) throws -> GrokCredentials

    static func resolve(
        selection: TokenAccountCLISelection,
        config: CodexBarConfig,
        baseEnvironment: [String: String],
        userHome: URL,
        store: any ManagedGrokAccountStoring,
        loadCredentials: CredentialLoader = { try GrokCredentialsStore.load(env: $0) }) throws -> [GrokHomeCLIAccount]?
    {
        // Provider-specific by design: pasted Grok tokens take precedence over managed OAuth homes.
        let provider = config.providerConfig(for: UsageProvider.grok.instanceID)
        guard provider?.tokenAccounts?.accounts.isEmpty ?? true, selection.index == nil else { return nil }
        let managed: [ManagedGrokAccount]
        do {
            managed = try store.loadAccounts().accounts
        } catch {
            if selection.usesOverride || provider?.grokActiveSource?.usesManagedHome == true {
                throw GrokHomeAccountCLIError.unreadableAccountStore
            }
            return nil
        }
        let accounts = Self.accounts(
            managed: managed,
            persisted: provider?.grokActiveSource ?? .liveSystem,
            baseEnvironment: baseEnvironment,
            userHome: userHome,
            loadCredentials: loadCredentials)
        if selection.allAccounts { return managed.isEmpty ? nil : accounts }
        if let selector = selection.label?.trimmingCharacters(in: .whitespacesAndNewlines), !selector.isEmpty {
            guard !managed.isEmpty else { return nil }
            let normalized = selector.lowercased()
            guard let match = accounts.first(where: {
                $0.id.lowercased() == normalized || $0.email.map(ManagedGrokAccount.normalizeEmail) == normalized
            }) else { throw GrokHomeAccountCLIError.accountNotFound(selector) }
            return [match]
        }
        guard let active = accounts.first(where: { $0.active && $0.id != GrokHomeCLIAccount.systemID }) else {
            return nil
        }
        return [active]
    }

    static func accounts(
        managed: [ManagedGrokAccount],
        persisted: GrokActiveSource,
        baseEnvironment: [String: String],
        userHome: URL,
        loadCredentials: CredentialLoader = { try GrokCredentialsStore.load(env: $0) }) -> [GrokHomeCLIAccount]
    {
        // Provider-specific by design: the Grok System selector uses the CLI's default home.
        let systemHome = userHome.appendingPathComponent(".grok", isDirectory: true)
        let environment = GrokHomeScope.scopedEnvironment(base: baseEnvironment, grokHome: systemHome.path)
        let credentials = try? loadCredentials(environment)
        let activeID: UUID? = if case let .managedAccount(id) = persisted,
                                 managed.contains(where: { $0.id == id })
        {
            id
        } else { nil }
        let system = GrokHomeCLIAccount(
            id: GrokHomeCLIAccount.systemID,
            email: credentials?.email,
            userID: credentials?.userId,
            homePath: systemHome.path,
            active: activeID == nil)
        return [system] + managed.compactMap { account in
            guard let home = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: userHome) else {
                return nil
            }
            return GrokHomeCLIAccount(
                id: account.id.uuidString.lowercased(),
                email: account.email,
                userID: account.userID,
                homePath: credentials.map { account.matchesOwner(userID: $0.userId, email: $0.email) } == true
                    ? systemHome.path : home,
                active: account.id == activeID,
                owner: account)
        }
    }

    /// The policy inventory has only managed owners when present, with the live owner's original home.
    static func inventory(
        managed: [ManagedGrokAccount],
        baseEnvironment: [String: String],
        userHome: URL,
        loadCredentials: CredentialLoader = { try GrokCredentialsStore.load(env: $0) }) -> [GrokHomeCLIAccount]
    {
        let liveHome = GrokHomeScope.ambientHomeURL(env: baseEnvironment, userHome: userHome)
        let environment = GrokHomeScope.scopedEnvironment(base: baseEnvironment, grokHome: liveHome.path)
        let live = try? loadCredentials(environment)
        guard !managed.isEmpty else {
            return [GrokHomeCLIAccount(
                id: GrokHomeCLIAccount.systemID,
                email: live?.email,
                userID: live?.userId,
                homePath: liveHome.path,
                active: true)]
        }
        return managed.compactMap { account in
            guard let home = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: userHome) else {
                return nil
            }
            let isLive = live.map { account.matchesOwner(userID: $0.userId, email: $0.email) } ?? false
            return GrokHomeCLIAccount(
                id: account.id.uuidString.lowercased(),
                email: account.email,
                userID: account.userID,
                homePath: isLive ? liveHome.path : home,
                active: isLive,
                owner: account)
        }
    }
}

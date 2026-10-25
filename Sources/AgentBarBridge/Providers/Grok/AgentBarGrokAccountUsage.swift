import CodexBarCore
import Foundation

/// Managed homes must agree with both the saved owner and the returned usage identity.
public enum AgentBarGrokAccountUsage {
    public enum Failure: Error, LocalizedError {
        case foreignCredential
        case invalidHome

        public var errorDescription: String? {
            switch self {
            case .foreignCredential: "Grok account ownership changed. Re-authenticate this account."
            case .invalidHome: "The saved Grok home must be an absolute path."
            }
        }
    }

    /// The live owner's default home is the sole refreshing copy; its managed copy is preservation only.
    public static func home(for account: ManagedGrokAccount, homes: AgentBarHomes) throws -> URL {
        let matcher = GrokLiveAccountMatcher(homes: homes)
        if (try? matcher.isLive(account)) == true {
            return try homes.grokLiveHome()
        }
        guard let path = GrokHomeScope.normalizedHomePath(account.managedHomePath, userHome: homes.userHome)
        else { throw Failure.invalidHome }
        return URL(fileURLWithPath: path)
    }

    public static func fetch(
        account: ManagedGrokAccount,
        environment: [String: String],
        loadCredentials: @Sendable ([String: String]) throws
            -> GrokCredentials = { try GrokCredentialsStore.load(env: $0) },
        resolveHome: (@Sendable (ManagedGrokAccount, AgentBarHomes) throws -> URL)? = nil,
        perform: @Sendable ([String: String]) async -> ProviderFetchOutcome) async -> ProviderFetchOutcome
    {
        do {
            let home = try (resolveHome ?? { account, _ in URL(fileURLWithPath: account.managedHomePath) })(
                account,
                AgentBarHomes(
                    baseEnvironment: environment,
                    userHome: environment["HOME"].map { URL(fileURLWithPath: $0) }
                        ?? FileManager.default.homeDirectoryForCurrentUser))
            let environment = GrokHomeScope.scopedEnvironment(base: environment, grokHome: home.path)
            let credentials = try loadCredentials(environment)
            guard account.matchesOwner(userID: credentials.userId, email: credentials.email) else {
                throw Failure.foreignCredential
            }
            let outcome = await perform(environment)
            if case let .success(result) = outcome.result {
                let current = try loadCredentials(environment)
                guard account.matchesOwner(userID: current.userId, email: current.email)
                else { throw Failure.foreignCredential }
                // OAuth billing may omit email; scoped credentials still prove the owner on both sides.
                if let email = result.usage.accountEmail(for: .grok),
                   ManagedGrokAccount.normalizeEmail(email) != account.email
                { throw Failure.foreignCredential }
            }
            return outcome
        } catch {
            return ProviderFetchOutcome(result: .failure(error), attempts: [])
        }
    }
}

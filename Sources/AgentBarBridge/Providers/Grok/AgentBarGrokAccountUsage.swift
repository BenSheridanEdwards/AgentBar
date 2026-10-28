import CodexBarCore
import Foundation

/// Managed homes must agree with both the saved owner and the returned usage identity.
public enum AgentBarGrokAccountUsage {
    public enum Failure: Error, LocalizedError {
        case foreignCredential

        public var errorDescription: String? {
            "Grok account ownership changed. Re-authenticate this account."
        }
    }

    public static func fetch(
        account: ManagedGrokAccount,
        environment: [String: String],
        loadCredentials: @Sendable ([String: String]) throws
            -> GrokCredentials = { try GrokCredentialsStore.load(env: $0) },
        perform: @Sendable ([String: String]) async -> ProviderFetchOutcome) async -> ProviderFetchOutcome
    {
        let environment = GrokHomeScope.scopedEnvironment(base: environment, grokHome: account.managedHomePath)
        do {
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

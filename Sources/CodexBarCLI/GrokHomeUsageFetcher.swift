import CodexBarCore
import Foundation

/// The same owner checks surround account and dashboard fetches. No result survives identity drift.
enum GrokHomeUsageFetcher {
    static func fetch(
        account: GrokHomeCLIAccount?,
        environment: [String: String],
        loadCredentials: GrokHomeAccountCLI.CredentialLoader = { try GrokCredentialsStore.load(env: $0) },
        perform: () async -> ProviderFetchOutcome) async -> ProviderFetchOutcome
    {
        guard let account, account.owner != nil else { return await perform() }
        do {
            try account.validate(credentials: loadCredentials(environment))
            let outcome = await perform()
            if case let .success(result) = outcome.result {
                try account.validate(credentials: loadCredentials(environment), snapshot: result.usage)
            }
            return outcome
        } catch {
            return ProviderFetchOutcome(result: .failure(error), attempts: [])
        }
    }
}

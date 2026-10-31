import Foundation

struct ClaudeNativeFetchStrategy: ProviderFetchStrategy {
    let id = "claude.native-login"
    let kind: ProviderFetchKind = .oauth
    func isAvailable(_: ProviderFetchContext) async -> Bool { true }
    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool { false }
    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let login = await ClaudeNativeUsageService.shared.refresh(environment: context.env)
        guard let usage = login.usage, login.state == .signedIn else {
            throw ClaudeNativeUsageError(message: ClaudeNativePresentation.message(
                state: login.state,
                credentialsUnavailable: login.issue?.isCredentialUnavailable == true && login.identity != nil,
                changing: login.issue == .changing,
                usageUnavailable: login.issue != nil))
        }
        return self.makeResult(usage: usage, sourceLabel: "Claude Code")
    }
}

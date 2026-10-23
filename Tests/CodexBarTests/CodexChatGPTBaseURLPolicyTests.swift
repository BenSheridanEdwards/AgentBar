import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite(CodexCredentialFixtures())
struct CodexChatGPTBaseURLPolicyTests {
    @Test(arguments: [
        ("https://chatgpt.com", "https://chatgpt.com"),
        ("https://chatgpt.com/", "https://chatgpt.com/"),
        ("https://chatgpt.com/backend-api", "https://chatgpt.com/backend-api"),
        ("https://chat.openai.com", "https://chat.openai.com"),
        ("HTTPS://ChatGPT.com", "https://chatgpt.com"),
        ("https://chatgpt.com:443", "https://chatgpt.com:443"),
        ("https://CHAT.OPENAI.COM/backend-api/", "https://chat.openai.com/backend-api/"),
        ("https://chatgpt.com/custom%20path", "https://chatgpt.com/custom%20path"),
    ])
    func `allows only canonical OpenAI origins and preserves the path`(raw: String, expected: String) {
        #expect(CodexChatGPTBaseURLPolicy.evaluate(raw) == .allowed(expected))
    }

    @Test(arguments: [
        "http://chatgpt.com",
        "https://chatgpt.com:8443",
        "https://user:pw@chatgpt.com",
        "https://@chatgpt.com",
        "https://chatgpt.com.evil.com",
        "https://evilchatgpt.com",
        "https://api.chatgpt.com",
        "https://chatgpt.com.",
        "https://xn--chatgpt-xxx.com",
        "https://chatgрt.com",
        "https://ｃｈａｔｇｐｔ.com",
        "https://chatgpt.com%2eevil.com",
        "https://%63hatgpt.com",
        "https://chatgpt%2ecom",
        "https://chatgpt.com#@evil.com",
        "https://chatgpt.com?x=1",
        "https://chatgpt.com?",
        "https://chatgpt.com#",
        "https://api.openai.com",
        "https://127.0.0.1:8788",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "https://chatgpt.com:invalid",
        "https://chatgpt.com\\@evil.com",
        "",
        " \t\n",
    ])
    func `rejects unsafe or ambiguous base URLs`(raw: String) {
        guard case .rejected = CodexChatGPTBaseURLPolicy.evaluate(raw) else {
            Issue.record("Expected the base URL to be rejected")
            return
        }
    }

    @Test(arguments: [
        ("HTTPS://ChatGPT.com", "https://chatgpt.com/backend-api/wham/usage"),
        ("https://chatgpt.com:443", "https://chatgpt.com:443/backend-api/wham/usage"),
        ("https://chat.openai.com/", "https://chat.openai.com/backend-api/wham/usage"),
        ("https://chatgpt.com/custom%20path", "https://chatgpt.com/custom%20path/backend-api/wham/usage"),
    ])
    func `normalizes allowed overrides without a warning`(raw: String, expected: String) {
        let messages = WarningMessages()
        let warning = CodexChatGPTBaseURLWarning(log: { messages.append($0) })
        CodexChatGPTBaseURLWarning.$overrideForTesting.withValue(warning) {
            let url = CodexOAuthUsageFetcher._resolveUsageURLForTesting(
                configContents: "chatgpt_base_url = \"\(raw)\"")
            #expect(url.absoluteString == expected)
        }
        #expect(messages.values.isEmpty)
    }

    @Test
    func `all five authorized builders ignore a rejected override and share one warning`() async throws {
        let home = CodexCredentialFixtures.root
        let rejected = "https://untrusted.example/backend-api"
        try "chatgpt_base_url = \"\(rejected)\"".write(
            to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let environment = ["CODEX_HOME": home.path]
        let messages = WarningMessages()
        let warning = CodexChatGPTBaseURLWarning(log: { messages.append($0) })
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            let body = url.path.hasSuffix("rate-limit-reset-credits")
                ? #"{"credits":[],"available_count":0}"# : "{}"
            return (Data(body.utf8), response)
        }

        try await CodexChatGPTBaseURLWarning.$overrideForTesting.withValue(warning) {
            _ = try await CodexOAuthUsageFetcher.fetchUsage(
                accessToken: "fixture-token", accountId: "fixture-account", env: environment, session: transport)
            _ = try await CodexOAuthUsageFetcher.fetchRateLimitResetCredits(
                accessToken: "fixture-token", accountId: "fixture-account", env: environment, session: transport)
            _ = try await CodexOAuthUsageFetcher.fetchWorkspaceRemainingBalance(
                accessToken: "fixture-token", accountId: "fixture-account", env: environment, session: transport)
            _ = try await CodexOAuthUsageFetcher.fetchSpendControlsMonthlyUsage(
                accessToken: "fixture-token", accountId: "fixture-account", env: environment, session: transport)
            _ = try await CodexPATUsageFetcher.fetchUsage(
                credentials: CodexPATCredentials(token: "fixture-token"),
                cliVersion: "1.2.3",
                env: environment,
                session: transport)
        }

        let requests = await transport.requests()
        #expect(requests.map { $0.url?.absoluteString } == [
            "https://chatgpt.com/backend-api/wham/usage",
            "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits",
            "https://chatgpt.com/backend-api/accounts/fixture-account/remaining_balance",
            "https://chatgpt.com/backend-api/accounts/fixture-account/spend-controls/current-user/monthly-usage",
            "https://auth.openai.com/api/accounts/v1/user-auth-credential/whoami",
            "https://chatgpt.com/backend-api/wham/usage",
        ])
        #expect(messages.values == [
            "Ignoring chatgpt_base_url from config.toml (hostNotAllowed): not an OpenAI host",
        ])
        #expect(!messages.values.joined().contains(rejected))
    }

    @Test
    func `concurrent rejections log only once across reasons`() async {
        let messages = WarningMessages()
        let warning = CodexChatGPTBaseURLWarning(log: { messages.append($0) })
        await CodexChatGPTBaseURLWarning.$overrideForTesting.withValue(warning) {
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<64 {
                    group.addTask {
                        let raw = index.isMultiple(of: 2) ? "http://chatgpt.com" : "https://untrusted.example"
                        let url = CodexOAuthUsageFetcher._resolveUsageURLForTesting(
                            configContents: "chatgpt_base_url = \"\(raw)\"")
                        #expect(url.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
                    }
                }
            }
        }
        #expect(messages.values.count == 1)
    }

    private final class WarningMessages: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []

        var values: [String] {
            self.lock.withLock { self.messages }
        }

        func append(_ message: String) {
            self.lock.withLock { self.messages.append(message) }
        }
    }
}

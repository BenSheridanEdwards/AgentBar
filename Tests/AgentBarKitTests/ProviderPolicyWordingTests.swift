import Foundation
import Testing
@testable import AgentBarKit

struct ProviderPolicyWordingTests {
    @Test
    func `OpenCode Go is a paid subscription with no restrictions`() {
        let text = ProviderPolicyDescription.summary(for: .opencodego, policy: .default)
        #expect(text.contains("OpenCode Go"))
        #expect(text.contains("paid subscription"))
        #expect(text.contains("no restrictions"))
        #expect(text.range(of: "\\bfree\\b", options: [.regularExpression, .caseInsensitive]) == nil)
    }

    @Test(arguments: AccountProvider.allCases)
    func `wording reflects provider policy and never describes paid capacity as free`(_ provider: AccountProvider) {
        var policy = AccountPolicy.default
        policy.providers[provider] = ProviderPolicy(
            floor: .percent(12.5), unrestricted: true, requiresApproval: true)
        let text = ProviderPolicyDescription.summary(for: provider, policy: policy)
        #expect(text.contains(provider.displayName))
        #expect(text.contains("no restrictions"))
        #expect(text.contains("recommendation floor 12.5%"))
        #expect(text.contains("approval required"))
        #expect(text.range(of: "\\bfree\\b", options: [.regularExpression, .caseInsensitive]) == nil)
    }

    @Test(arguments: [AccountProvider.codex, .claude, .grok])
    func `floored providers have their resolved floor in the summary`(_ provider: AccountProvider) {
        let text = ProviderPolicyDescription.summary(for: provider, policy: .default)
        #expect(text.contains("recommendation floor 15%"))
        #expect(!text.contains("no restrictions"))
        #expect(!text.contains("approval required"))
    }
}

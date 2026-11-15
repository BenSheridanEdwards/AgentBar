import Foundation
import Testing
@testable import AgentBarKit

struct DefaultBuildChainTests {
    private let order = ["codex-1", "codex-2", "claude-1", "claude-2", "opencodego", "opencodego-2"]

    @Test func `the default build chain is Codex then Claude then OpenCode Go`() {
        #expect(AccountPolicy.default.resolvedRole(.executor).links == self.order.map { .account(key($0)) })
    }

    private func outcome(_ claude: Double) -> RecommendationOutcome {
        let accounts = [
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 15)]),
            Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 15)]),
            Fixtures.view("claude-1", windows: [Fixtures.sample(.session, claude)]),
            Fixtures.view("claude-2", windows: [Fixtures.sample(.session, 12)]),
            Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 100)]),
        ]
        return Fixtures.policyEngine(policy: .default).recommend(.init(
            role: .executor, accounts: accounts, now: Fixtures.now))
    }

    @Test func `a default build with both Codex accounts at the floor goes to Claude`() {
        #expect(self.outcome(60).recommendation.accountKey == key("claude-1"))
    }

    @Test func `a default build with Codex and Claude at the floor goes to OpenCode Go`() {
        #expect(self.outcome(12).recommendation.accountKey == key("opencodego"))
    }

    @Test func `a default build handed to Claude asks for Opus, never Haiku`() {
        let document = RecommendationDocument(machine: Fixtures.mini, outcome: self.outcome(60))
        #expect(document.modelHint == .opus)
    }

    @Test func `the default build chain never includes Grok`() {
        #expect(!AccountPolicy.default.resolvedRole(.executor).links.contains(.account(key("grok-1"))))
    }

    @Test func `default selection stays priority`() {
        #expect(AccountPolicy.default.selection == .priority)
    }

    @Test func `a config without roles decodes to the new default build chain`() throws {
        let policy = try AgentBarConfigLoader.decode(Data("{}".utf8)).config.accountPolicy
        #expect(policy.resolvedRole(.executor).links == self.order.map { .account(key($0)) })
    }

    @Test func `a config with its own executor chain keeps it`() throws {
        let json = #"{"accountPolicy":{"roles":{"executor":{"chain":[{"accountKey":"codex-2"}]}}}}"#
        let policy = try AgentBarConfigLoader.decode(Data(json.utf8)).config.accountPolicy
        #expect(policy.resolvedRole(.executor).links == [.account(key("codex-2"))])
    }
}

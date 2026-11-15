import Foundation
import Testing
@testable import AgentBarKit

struct DefaultSubagentChainTests {
    private let order = ["codex-1", "codex-2", "claude-1", "claude-2", "opencodego", "opencodego-2"]

    @Test func `the default subagent chain is Codex then Claude then OpenCode Go`() {
        #expect(AccountPolicy.default.resolvedRole(.subagent).links == self.order.map { .account(key($0)) })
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
            role: .subagent, accounts: accounts, now: Fixtures.now))
    }

    @Test func `a default subagent with both Codex accounts at the floor goes to Claude`() {
        #expect(self.outcome(60).recommendation.accountKey == key("claude-1"))
    }

    @Test func `a default subagent with Codex and Claude at the floor goes to OpenCode Go at rank five`() {
        #expect(self.outcome(12).recommendation.accountKey == key("opencodego"))
        #expect(self.outcome(12).recommendation.preferenceRank == 5)
    }

    @Test func `a default subagent handed to Claude asks for Opus, never Haiku`() {
        let document = RecommendationDocument(machine: Fixtures.mini, outcome: self.outcome(60))
        #expect(document.modelHint == .opus)
    }

    @Test func `the default subagent chain never includes Grok`() {
        #expect(!AccountPolicy.default.resolvedRole(.subagent).links.contains(.account(key("grok-1"))))
    }

    @Test func `default selection stays priority`() {
        #expect(AccountPolicy.default.selection == .priority)
    }

    @Test func `a config without roles decodes to the new default subagent chain`() throws {
        let policy = try AgentBarConfigLoader.decode(Data("{}".utf8)).config.accountPolicy
        #expect(policy.resolvedRole(.subagent).links == self.order.map { .account(key($0)) })
    }

    @Test func `a config with its own subagent chain keeps it`() throws {
        let json = #"""
        {"accountPolicy":{"roles":{"subagent":{"chain":[{"accountKey":"codex-1"},{"accountKey":"opencodego"}]}}}}
        """#
        let policy = try AgentBarConfigLoader.decode(Data(json.utf8)).config.accountPolicy
        #expect(policy.resolvedRole(.subagent).links == [.account(key("codex-1")), .account(key("opencodego"))])
    }

    @Test func `a config with the previous explicit subagent chain keeps it and decodes without warnings`() throws {
        let json = #"""
        {"accountPolicy":{"roles":{"subagent":{"chain":[
        {"accountKey":"codex-1"},{"accountKey":"codex-2"},{"accountKey":"opencodego"}]}}}}
        """#
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        #expect(!loaded.issues.contains { $0.code == .fallbackWithoutChain })
        #expect(loaded.config.accountPolicy.resolvedRole(.subagent).links ==
            ["codex-1", "codex-2", "opencodego"].map { .account(key($0)) })
    }

    @Test func `a custom executor chain without a fallback decodes without a fallback warning`() throws {
        let json = #"{"accountPolicy":{"roles":{"executor":{"chain":[{"accountKey":"codex-2"}]}}}}"#
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        #expect(!loaded.issues.contains { $0.code == .fallbackWithoutChain })
    }

    @Test func `a planner falling back to the subagent chain skips the Claude accounts it already tried`() {
        var policy = Fixtures.workedPolicy
        policy.roles[.planner]?.fallbackChain = .some(.role(.subagent))
        let accounts = Fixtures.workedInventory.map { account in
            account.ref.provider == .claude
                ? Fixtures.view(account.accountKey!.rawValue, windows: [Fixtures.sample(.session, 15)]) : account
        }
        let engine = Fixtures.policyEngine(policy: policy)
        let result = engine.evaluate(.init(role: .planner, accounts: accounts, now: Fixtures.now))
        #expect(result.chain.map(\.accountKey) ==
            ["claude-1", "claude-2", "codex-1", "codex-2", "opencodego"].map(key))
        let outcome = engine.recommend(.init(role: .planner, accounts: accounts, now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == key("codex-2"))
    }
}

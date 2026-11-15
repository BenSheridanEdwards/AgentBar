import Foundation
import Testing
@testable import AgentBarKit

struct DefaultBalancedSelectionTests {
    private func view(
        _ name: String,
        _ remaining: Double?,
        active: Bool = false,
        stale: Bool = false) -> AccountUsageView
    {
        Fixtures.view(
            name,
            isActive: active,
            windows: [Fixtures.sample(.session, remaining)],
            measuredAt: stale ? Fixtures.now.addingTimeInterval(-601) : Fixtures.now)
    }

    private func recommend(
        _ accounts: [AccountUsageView],
        role: AgentRole = .executor,
        policy: AccountPolicy = .default,
        claims: ClaimSnapshot = .none,
        latches: [AccountKey: FloorLatch] = [:]) -> RecommendationOutcome
    {
        Fixtures.policyEngine(policy: policy).recommend(.init(
            role: role, accounts: accounts, claims: claims, latches: latches, now: Fixtures.now))
    }

    @Test func `the shipped default selection is balanced`() {
        #expect(AccountPolicy.default.selection == .balanced)
    }

    @Test(arguments: ["{}", #"{"accountPolicy":{}}"#, #"{"accountPolicy":{"switchFloorPercent":15}}"#])
    func `a config without a selection key decodes as balanced`(_ json: String) throws {
        #expect(try AgentBarConfigLoader.decode(Data(json.utf8)).config.accountPolicy.selection == .balanced)
        #expect(try JSONDecoder().decode(AccountPolicy.self, from: Data("{}".utf8)).selection == .balanced)
    }

    @Test func `an explicit priority selection decodes as priority and keeps strict chain order`() throws {
        let policy = try AgentBarConfigLoader.decode(Data(#"{"accountPolicy":{"selection":"priority"}}"#.utf8))
            .config.accountPolicy
        #expect(policy.selection == .priority)
        #expect(self.recommend([self.view("codex-1", 40), self.view("codex-2", 80)], policy: policy)
            .recommendation.accountKey == key("codex-1"))
    }

    @Test func `an unknown selection value warns and uses the balanced default`() throws {
        let loaded = try AgentBarConfigLoader.decode(Data(#"{"accountPolicy":{"selection":"strict"}}"#.utf8))
        #expect(loaded.config.accountPolicy.selection == .balanced)
        #expect(loaded.issues.contains { $0.path == "accountPolicy.selection" && $0.code == .unknownValue })
    }

    @Test func `a default build goes to the Codex account with the most room above 15%`() {
        #expect(self.recommend([self.view("codex-1", 40), self.view("codex-2", 80)])
            .recommendation.accountKey == key("codex-2"))
    }

    @Test func `a default planner picks the Claude account with the most room`() {
        #expect(self.recommend([self.view("claude-1", 30), self.view("claude-2", 70)], role: .planner)
            .recommendation.accountKey == key("claude-2"))
    }

    @Test func `a new Claude job stays on the signed-in Claude account within the stay margin`() {
        #expect(self.recommend([self.view("claude-1", 68), self.view("claude-2", 62, active: true)], role: .planner)
            .recommendation.accountKey == key("claude-2"))
    }

    // swiftlint:disable:next line_length
    @Test func `a new Claude job leaves the signed-in account when the other has more than the stay margin more room`() {
        #expect(self.recommend([self.view("claude-1", 70), self.view("claude-2", 30, active: true)], role: .planner)
            .recommendation.accountKey == key("claude-1"))
    }

    @Test func `the signed-in incumbent rule never applies to agent-scoped Codex`() {
        #expect(self.recommend([self.view("codex-1", 62, active: true), self.view("codex-2", 68)])
            .recommendation.accountKey == key("codex-2"))
    }

    @Test func `a lease penalty spreads default planner jobs across both Claude accounts`() {
        #expect(self.recommend(
            [self.view("claude-1", 60), self.view("claude-2", 50)],
            role: .planner,
            claims: .init(counts: [key("claude-1"): 6]))
            .recommendation.accountKey == key("claude-2"))
    }

    // swiftlint:disable:next line_length
    @Test func `a default build with a stale Codex reading takes the Codex account with a fresh reading and never waits`() {
        #expect(self.recommend([self.view("codex-1", 90, stale: true), self.view("codex-2", 40)])
            .recommendation.accountKey == key("codex-2"))
        let unknown = self.recommend([self.view("codex-1", nil), self.view("codex-2", nil)])
        #expect(unknown.recommendation.accountKey == key("codex-1"))
        #expect(unknown.recommendation.action != .wait)
        #expect(unknown.warnings.contains(.usageUnknown))
    }

    @Test func `an account on cooldown is never chosen by the default balanced selection`() {
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Fixtures.now.addingTimeInterval(3600),
            latchedAt: Fixtures.now)
        #expect(self.recommend(
            [self.view("codex-1", 60), self.view("codex-2", 30)],
            latches: [key("codex-1"): latch]).recommendation.accountKey == key("codex-2"))
    }

    @Test func `default balanced selection never chooses Grok`() {
        let result = self.recommend([self.view("grok-1", 100)])
        #expect(result.recommendation.provider != .grok)
        #expect(!result.evaluation.chain.contains { $0.provider == .grok })
    }
}

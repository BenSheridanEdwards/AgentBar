import Foundation
import Testing
@testable import AgentBarKit

struct ExecutorOpenCodeRecommendationTests {
    @Test(arguments: [0.0, 5.0])
    func `executor reaches the first unexhausted OpenCode Go account`(_ remaining: Double) throws {
        let outcome = self.recommend(firstRemaining: remaining, secondRemaining: 60)
        let target = try #require(outcome.target)
        #expect(outcome.recommendation.accountKey == key(remaining == 0 ? "opencodego-2" : "opencodego"))
        #expect(outcome.recommendation.provider == .opencodego)
        #expect(!target.atOrBelowFloor)
        #expect(!target.exhausted)
        let first = try #require(outcome.evaluation.evaluation(for: key("opencodego")))
        #expect(first.exhausted == (remaining == 0))
        #expect(first.eligibleAt == (remaining == 0 ? utc("2026-11-03T10:00:00Z") : nil))
    }

    @Test
    func `executor waits rather than picking Grok outside its configured chain`() {
        let outcome = self.recommend(firstRemaining: 0, secondRemaining: 0)
        #expect(outcome.recommendation.action == .wait)
        #expect(outcome.recommendation.provider != .grok)
        #expect(!outcome.evaluation.chain.contains { $0.provider == .grok })
    }

    @Test func `a default balanced build prefers the OpenCode Go account with more room`() {
        let outcome = self.recommend(firstRemaining: 5, secondRemaining: 60, selection: AccountPolicy.default.selection)
        #expect(outcome.recommendation.accountKey == key("opencodego-2"))
    }

    private func recommend(
        firstRemaining: Double,
        secondRemaining: Double,
        selection: AccountSelection = .priority) -> RecommendationOutcome
    {
        let chain = ["codex-1", "codex-2", "claude-2", "claude-1", "opencodego", "opencodego-2"]
        var policy = AccountPolicy.default
        policy.selection = selection
        policy.switchFloorPercent = 15
        policy.roles[.executor] = RolePolicy(chain: .links(chain.map { .account(key($0)) }), onExhausted: .wait)
        let second = AccountMapping(
            accountKey: key("opencodego-2"),
            provider: .opencodego,
            label: "OpenCode Go 2",
            source: AccountSourceRef(kind: .tokenAccount, id: "synthetic-second"))
        let mappings = Fixtures.standardConfig.accounts + [second]
        let remaining: [String: Double] = [
            "codex-1": 15, "codex-2": 15, "claude-2": 14, "claude-1": 10,
            "opencodego": firstRemaining, "opencodego-2": secondRemaining, "grok-1": 100,
        ]
        let observations = mappings.map { mapping in
            AccountUsageObservation(
                ref: mapping.ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [Fixtures.sample(
                    mapping.provider == .grok ? .credits : .session,
                    remaining[mapping.accountKey.rawValue],
                    resetsAt: utc("2026-11-03T10:00:00Z"))],
                dataConfidence: .exact,
                measuredAt: Fixtures.now)
        }
        return Fixtures.policyEngine(policy: policy).recommend(PolicyInput(
            role: .executor,
            accounts: AccountInventoryBuilder.build(mappings: mappings, observations: observations),
            current: key("codex-1"),
            now: Fixtures.now))
    }
}

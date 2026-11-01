import AgentBarKit
import Foundation
import Testing

struct AgentPlannerFallbackServiceTests {
    @Test
    func `low Claude planner accounts recommend the executor fallback and retain registered tiers`() async throws {
        let fixture = ServiceFixture()
        let initial = try await fixture.service.register(ServiceFixture.request(
            current: "claude-2", role: .planner, provider: .claude))
        #expect(initial.tier == .claude)
        #expect(initial.preferenceRank == 2)
        #expect(initial.plannerTier == .claude)

        let heartbeat = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(heartbeat.tier == .claude)
        #expect(heartbeat.preferenceRank == 2)
        #expect(heartbeat.shouldSwitch)
        let advice = try await fixture.service.recommend(agentID: ServiceFixture.id)
        #expect(advice.recommendedNext.action == .switchProvider)
        #expect(advice.recommendedNext.accountKey == key("codex-2"))
        #expect(advice.recommendedNext.preferenceRank == 4)
        #expect(advice.recommendedNext.handoffRequired)
        #expect(advice.recommendedNext.reason.rawValue == "planner-fallback")
        #expect(advice.recommendedNext.waitUntil == utc("2026-10-23T16:40:00Z"))

        let fallback = try await fixture.service.register(ServiceFixture.request(current: "codex-2", role: .planner))
        #expect(fallback.tier == .codex)
        #expect(fallback.preferenceRank == 4)
        #expect(fallback.plannerTier == .claude)
        #expect(fallback.registeredAt == initial.registeredAt)
        let settled = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(settled.tier == .codex)
        #expect(settled.preferenceRank == 4)
        #expect(!settled.shouldSwitch)
    }

    @Test
    func `a planner configured to wait has no reachable Codex tier or rank`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy = Fixtures.policy(plannerMode: .wait)
        let fixture = ServiceFixture(config: config)
        let agent = try await fixture.service.register(ServiceFixture.request(current: "codex-2", role: .planner))
        #expect(agent.tier == .offChain)
        #expect(agent.preferenceRank == nil)
        let heartbeat = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(heartbeat.tier == .offChain)
        #expect(heartbeat.preferenceRank == nil)
        let listed = try await fixture.service.agents()
        #expect(listed.agents.first?.tier == .offChain)
        #expect(listed.agents.first?.preferenceRank == nil)
    }

    @Test(arguments: [0.0, 1.0, 25.0])
    func `OpenCode Go keeps executor rank three and accepts an explicit switch without a floor`(
        _ remaining: Double) async throws
    {
        let observations = Fixtures.observations.map { observation in
            observation.ref.provider == .opencodego
                ? Fixtures.observation("opencodego", windows: [Fixtures.sample(.weekly, remaining)]) : observation
        }
        let fixture = ServiceFixture(usage: StubUsageSource(observations))
        let agent = try await fixture.service.register(ServiceFixture.request(
            current: "opencodego", provider: .opencodego))
        #expect(agent.tier == .opencodego)
        #expect(agent.preferenceRank == 3)
        let usage = try await fixture.service.usage(role: .executor)
        let row = try #require(usage.accounts.first { $0.accountKey == key("opencodego") })
        #expect(row.floorPercent == nil)
        #expect(!row.atOrBelowFloor)
        let result = try await fixture.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "opencodego", apply: false),
            current: key("codex-1"))
        #expect(result.refusal == nil)
        #expect(result.to == key("opencodego"))
        #expect(result.handoffRequired)
        #expect(!result.warnings.contains("floor-override"))
        if remaining == 0 { #expect(result.warnings.contains("opencodego-exhausted")) }
    }
}

import AgentBarKit
import Foundation
import Testing

struct AgentBarServiceConcurrencyTests {
    @Test(arguments: [false, true])
    func `an older refresh cannot replace a newer floor latch decision`(_ olderIsLow: Bool) async throws {
        let claims = SuspendedFirstClaimSource()
        let usage = StubUsageSource(Self.observations(remaining: olderIsLow ? 22 : 35))
        let fixture = ServiceFixture(usage: usage, claims: claims)
        let olderRefresh = Task { try await fixture.service.usage() }
        await claims.waitUntilSuspended()
        await usage.replace(Self.observations(remaining: olderIsLow ? 35 : 22))
        do {
            _ = try await fixture.service.usage()
        } catch {
            await claims.release()
            _ = try await olderRefresh.value
            throw error
        }
        await claims.release()
        _ = try await olderRefresh.value

        await usage.replace(Self.observations(remaining: 28))
        let result = try await fixture.service.usage()
        let row = try #require(result.accounts.first { $0.accountKey == key("codex-1") })
        #expect(row.remainingPercentBinding == 28)
        #expect(row.reason == (olderIsLow ? nil : .hysteresis))
        #expect(row.allowedNow == olderIsLow)
    }

    @Test(arguments: [599.0, 600.0, 1199.0, 1200.0])
    func `usage excludes agents that expire during an observation refresh`(_ elapsed: Double) async throws {
        let fixture = try await Self.advancingFixture(elapsed: elapsed)
        let result = try await fixture.usage(include: [.agents])
        #expect(result.generatedAt == Fixtures.now.addingTimeInterval(elapsed))
        #expect(result.agents?.count == (elapsed < 600 ? 1 : 0))
        #expect(result.agents?.allSatisfy { !$0.stale } == true)
        let row = try #require(result.accounts.first { $0.accountKey == key("codex-2") })
        #expect(row.inUseBy == (elapsed < 600 ? ["mini/exec-auth-refactor"] : []))
    }

    @Test(arguments: [599.0, 600.0, 1199.0, 1200.0], [false, true])
    func `agent lists apply stale and prune deadlines at the refresh instant`(
        _ elapsed: Double,
        _ includeStale: Bool) async throws
    {
        let fixture = try await Self.advancingFixture(elapsed: elapsed)
        let result = try await fixture.agents(includeStale: includeStale)
        let isVisible = elapsed < 1200 && (includeStale || elapsed < 600)
        #expect(result.agents.count == (isVisible ? 1 : 0))
        if isVisible {
            #expect(result.agents.first?.stale == (elapsed >= 600))
        }
    }

    private static func observations(remaining: Double) -> [AccountUsageObservation] {
        Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[0].ref
                ? Fixtures.observation("codex-1", windows: [Fixtures.sample(.session, remaining)]) : observation
        }
    }

    private static func advancingFixture(elapsed: Double) async throws -> AgentBarService {
        let clock = ManualClock()
        let registry = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: AgentsPolicy(), clock: clock)
        _ = try await registry.register(AgentRegistrationValidator.validate(ServiceFixture.request(current: "codex-2")))
        return AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: AdvancingUsageSource(clock: clock, elapsed: elapsed),
                registry: registry,
                clock: clock))
    }
}

private actor SuspendedFirstClaimSource: ClaimSource {
    private var calls = 0
    private var continuation: CheckedContinuation<ClaimSnapshot, Never>?
    private var waitingForSuspension: CheckedContinuation<Void, Never>?

    func claims(now _: Date, caller _: AgentID?) async -> ClaimSnapshot {
        self.calls += 1
        guard self.calls == 1 else { return .none }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.waitingForSuspension?.resume()
            self.waitingForSuspension = nil
        }
    }

    func waitUntilSuspended() async {
        guard self.continuation == nil else { return }
        await withCheckedContinuation { self.waitingForSuspension = $0 }
    }

    func release() {
        self.continuation?.resume(returning: .none)
        self.continuation = nil
    }
}

private struct AdvancingUsageSource: UsageSource {
    let clock: ManualClock
    let elapsed: Double

    func observations() async throws -> [AccountUsageObservation] {
        self.clock.advance(by: self.elapsed)
        return Fixtures.observations
    }
}

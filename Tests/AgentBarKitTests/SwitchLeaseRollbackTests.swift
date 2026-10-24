import AgentBarKit
import Foundation
import Testing

struct SwitchLeaseRollbackTests {
    @Test func `failed switching restores the old claim after a concurrent heartbeat renewal`() async throws {
        let clock = ManualClock()
        let previous = Self.lease(account: "codex-1", agent: ServiceFixture.id, suffix: "000001")
        let unrelated = try Self.lease(
            account: "grok-1",
            agent: #require(AgentID(rawValue: "other-agent")),
            suffix: "000002")
        let leases = InMemoryLeaseStore(leases: [previous])
        let switcher = SuspendedFailingLeaseSwitcher()
        let registry = InMemoryAgentRegistryStore(
            machine: Fixtures.mini, policy: Fixtures.standardConfig.accountPolicy.agents, clock: clock)
        _ = try await registry.register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        let service = AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(), registry: registry, switcher: switcher, clock: clock, leases: leases))
        let task = Task {
            try await service.switchAccount(SwitchRequest(
                agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: true))
        }
        await switcher.waitUntilSuspended()
        let granted = try #require(await leases.leases(now: clock.now()).first)
        #expect(granted.accountKey == key("codex-2"))
        #expect(granted.leaseId != previous.leaseId)
        clock.advance(by: 30)
        _ = try await service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        let renewed = try #require(await leases.leases(now: clock.now()).first)
        #expect(renewed.expiresAt > granted.expiresAt)
        try await leases.mutate { ($0 + [unrelated], ()) }
        await switcher.release()
        let result = try await task.value
        #expect(result.refusal?.code == .adapterFailed)
        #expect(!result.applied)
        let stored = await leases.leases(now: clock.now())
        let restored = try #require(stored.first { $0.agentId == ServiceFixture.id })
        #expect(restored.leaseId == previous.leaseId)
        #expect(restored.accountKey == previous.accountKey)
        #expect(restored.claimedAt == previous.claimedAt)
        #expect(restored.expiresAt == renewed.expiresAt)
        #expect(stored.count == 2)
        #expect(stored.contains(unrelated))
        #expect(!stored.contains { $0.accountKey == key("codex-2") })
    }

    private static func lease(account: String, agent: AgentID, suffix: String) -> Lease {
        Lease(
            leaseId: LeaseID(rawValue: "lse_" + suffix)!,
            accountKey: key(account),
            machine: Fixtures.mini,
            agentId: agent,
            scope: .agent,
            claimedAt: Fixtures.now.addingTimeInterval(-60),
            expiresAt: Fixtures.now.addingTimeInterval(120))
    }
}

private actor SuspendedFailingLeaseSwitcher: AccountSwitcher {
    private var suspended = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var continuation: CheckedContinuation<Void, Never>?

    func perform(_: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.suspended = true
            self.waiter?.resume()
            self.waiter = nil
        }
        throw SwitchRefusal(code: .adapterFailed, detail: "Fixture switch failed")
    }

    func waitUntilSuspended() async {
        if self.suspended { return }
        await withCheckedContinuation { self.waiter = $0 }
    }

    func release() {
        self.continuation?.resume()
        self.continuation = nil
    }
}

import AgentBarKit
import Foundation
import Testing

struct AgentBarServiceLeasesTests {
    @Test
    func `lease listing filters by agent and account while preserving remote claims`() async throws {
        let first = Self.lease(1)
        let otherAgent = Self.lease(2, agent: "other-agent")
        let otherAccount = Self.lease(3, account: "codex-2")
        let remote = Self.lease(4, machine: "other-mac")
        let values = [first, otherAgent, otherAccount, remote]
        let service = Self.service(leases: InMemoryLeaseStore(leases: values))

        #expect(try await service.leases().leases == values)
        #expect(try await service.leases(agentID: first.agentId).leases == [first, otherAccount, remote])
        #expect(try await service.leases(accountKey: first.accountKey).leases == [first, otherAgent, remote])
        #expect(try await service.leases(agentID: first.agentId, accountKey: first.accountKey).leases == [
            first,
            remote,
        ])
        #expect(try await service.leases(accountKey: key("missing")).leases.isEmpty)
    }

    @Test
    func `lease listing preserves the CLI document JSON`() async throws {
        let service = Self.service(leases: InMemoryLeaseStore(leases: [Self.lease(1)]))
        let document = try await service.leases()
        let expected = """
        {"leases":[{"accountKey":"codex-1","agentId":"fixture-agent",\
        "claimedAt":"2026-10-23T14:01:50Z","expiresAt":"2026-10-23T14:02:30Z",\
        "kind":"claim","leaseId":"lse_000001","machine":"mini","scope":"agent"}],\
        "machine":"mini","schemaVersion":1}
        """

        #expect(try AgentBarJSON.encoder().encode(document) == Data(expected.utf8))
    }

    @Test
    func `lease listing uses the injected clock without fetching usage`() async throws {
        let clock = ManualClock()
        let usage = StubUsageSource()
        let service = Self.service(leases: InMemoryLeaseStore(leases: [Self.lease(1)]), clock: clock, usage: usage)

        #expect(try await service.leases().leases.count == 1)
        clock.advance(by: 30)
        #expect(try await service.leases().leases.isEmpty)
        #expect(await usage.calls == 0)
    }

    @Test
    func `an unreadable lease store fails closed without exposing its error`() async {
        let service = Self.service(leases: UnavailableLeaseStore())

        await #expect(throws: AgentBarServiceError.registryUnavailable) {
            try await service.leases()
        }
    }

    private static func service(
        leases: any LeaseStoring,
        clock: ManualClock = ManualClock(),
        usage: StubUsageSource = StubUsageSource()) -> AgentBarService
    {
        AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: usage,
                registry: InMemoryAgentRegistryStore(
                    machine: Fixtures.mini, policy: Fixtures.standardConfig.accountPolicy.agents, clock: clock),
                clock: clock,
                leases: leases))
    }

    private static func lease(
        _ number: Int,
        agent: String = "fixture-agent",
        account: String = "codex-1",
        machine: String = "mini") -> Lease
    {
        Lease(
            leaseId: LeaseID(rawValue: "lse_00000\(number)")!,
            accountKey: key(account),
            machine: MachineID(rawValue: machine)!,
            agentId: AgentID(rawValue: agent)!,
            scope: .agent,
            claimedAt: Fixtures.now.addingTimeInterval(-10),
            expiresAt: Fixtures.now.addingTimeInterval(30))
    }
}

private struct UnavailableLeaseStore: LeaseStoring {
    func leases(now _: Date) async throws -> [Lease] {
        throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: "private-fixture-path"])
    }

    func mutate<T: Sendable>(
        _: @Sendable ([Lease]) throws(SwitchRefusal) -> ([Lease], T)) async throws(SwitchRefusal) -> T
    {
        Issue.record("Lease listing must not mutate the lease store")
        throw SwitchRefusal(code: .adapterFailed, detail: "Unavailable fixture store")
    }
}

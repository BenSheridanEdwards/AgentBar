import AgentBarKit
import Foundation
import Testing

struct AgentLeaseLifecycleTests {
    @Test(arguments: SwitchSurface.allCases)
    func `unregister releases and audits only the agents local leases`(_ surface: SwitchSurface) async throws {
        let first = AgentLifecycleFixture.lease()
        let second = AgentLifecycleFixture.lease("000002", account: "codex-2")
        let peer = try AgentLifecycleFixture.lease("000003", machine: #require(MachineID(rawValue: "peer")))
        let other = AgentLifecycleFixture.lease("000004", agent: AgentLifecycleFixture.second)
        let fixture = AgentLifecycleFixture(leases: [first, second, peer, other])
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        _ = try await fixture.service.register(AgentLifecycleFixture.request(AgentLifecycleFixture.second))
        fixture.trace.clear()

        let result = try await fixture.service.unregister(
            UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue), surface: surface)

        #expect(result.ok)
        #expect(result.registered)
        #expect(result.agentId == AgentLifecycleFixture.first)
        #expect(Set(result.releasedLeases) == [first.leaseId, second.leaseId])
        #expect(await fixture.leases.values == [peer, other])
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) == nil)
        #expect(await fixture.registry.agent(AgentLifecycleFixture.second) != nil)
        let audit = await fixture.audit.records
        #expect(audit.count == 2)
        #expect(Set(audit.compactMap(\.lease)) == [first.leaseId, second.leaseId])
        for record in audit {
            #expect(record.action == .leaseRelease)
            #expect(record.actor.kind == .agent)
            #expect(record.actor.agentId == AgentLifecycleFixture.first)
            #expect(record.surface == surface)
            #expect(record.machine == Fixtures.mini)
            #expect(record.provider == .codex)
            #expect(record.applied)
            #expect(record.result == .ok)
        }
        Self.expectReleaseUnderSwitchLock(fixture.trace)
    }

    @Test
    func `unregister rejects an unknown agent with no remaining leases`() async throws {
        let fixture = AgentLifecycleFixture()
        do {
            _ = try await fixture.service
                .unregister(UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
            Issue.record("An unknown agent without leases must fail")
        } catch {
            #expect(error == .unknownAgent(AgentLifecycleFixture.first))
        }
        #expect(await fixture.audit.records.isEmpty)
    }

    @Test
    func `unregister releases stray local leases without a registry record`() async throws {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease])
        let result = try await fixture.service.unregister(
            UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
        #expect(result.ok)
        #expect(!result.registered)
        #expect(result.releasedLeases == [lease.leaseId])
        #expect(await fixture.leases.values.isEmpty)
        #expect(await fixture.audit.records.count == 1)
        Self.expectReleaseUnderSwitchLock(fixture.trace)
    }

    @Test
    func `unmapped leases are released without inventing an audit provider`() async throws {
        let lease = AgentLifecycleFixture.lease(account: "unmapped")
        let fixture = AgentLifecycleFixture(leases: [lease])
        let result = try await fixture.service.unregister(
            UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
        #expect(result.releasedLeases == [lease.leaseId])
        #expect(await fixture.leases.values.isEmpty)
        #expect(await fixture.audit.records.isEmpty)
    }

    @Test(arguments: [false, true])
    func `registration prunes expired agents and releases leases unless the switch lock is busy`(
        _ busy: Bool) async throws
    {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease], busy: busy)
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        fixture.clock.advance(by: 1200)
        fixture.trace.clear()
        let registered = try await fixture.service.register(AgentLifecycleFixture.request(AgentLifecycleFixture.second))
        #expect(registered.id == AgentLifecycleFixture.second)
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) == nil)
        #expect(await fixture.leases.values == (busy ? [lease] : []))
        let audit = await fixture.audit.records
        #expect(audit.count == (busy ? 0 : 1))
        if !busy {
            #expect(audit.first?.actor.kind == .cli)
            #expect(audit.first?.surface == .cli)
            #expect(audit.first?.action == .leaseRelease)
            Self.expectReleaseUnderSwitchLock(fixture.trace)
        }
        let names = fixture.trace.events.map(\.name)
        let pruneExit = try #require(names.firstIndex(of: "registry.prune.exit"))
        let acquire = try #require(names.firstIndex(of: "switch.acquire"))
        #expect(pruneExit < acquire)
    }

    @Test
    func `heartbeats renew live leases and keep their registrations past the original prune deadline`() async throws {
        let lease = AgentLifecycleFixture.lease(ttl: 600)
        let fixture = AgentLifecycleFixture(leases: [lease])
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        for _ in 0..<2 {
            fixture.clock.advance(by: 500)
            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: AgentLifecycleFixture.first.rawValue))
        }
        fixture.clock.advance(by: 200)
        _ = try await fixture.service.register(AgentLifecycleFixture.request(AgentLifecycleFixture.second))
        let kept = try #require(await fixture.leases.values.first)
        #expect(kept.leaseId == lease.leaseId)
        #expect(kept.expiresAt == Fixtures.now.addingTimeInterval(1600))
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) != nil)
        #expect(await fixture.audit.records.isEmpty)
    }

    @Test(arguments: [false, true])
    func `a heartbeat at the prune deadline cannot renew an expired agents lease`(_ busy: Bool) async throws {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease], busy: busy)
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        fixture.clock.advance(by: 1200)
        do {
            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: AgentLifecycleFixture.first.rawValue))
            Issue.record("A pruned agent must register again before renewing a lease")
        } catch {
            #expect(error == .unknownAgent(AgentLifecycleFixture.first))
        }
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) == nil)
        #expect(await fixture.leases.values == (busy ? [lease] : []))
    }

    @Test(arguments: [("Bad ID", "pattern"), (String(repeating: "x", count: 1025), "too-long")])
    func `unregister bounds and validates raw identifiers before acquiring locks`(
        _ item: (String, String)) async throws
    {
        let fixture = AgentLifecycleFixture()
        do {
            _ = try await fixture.service.unregister(UnregisterAgentRequest(agentId: item.0))
            Issue.record("Invalid unregister identifiers must fail")
        } catch {
            #expect(error == .invalidRequest(field: "agentId", code: item.1))
        }
        #expect(fixture.trace.events.isEmpty)
    }

    @Test
    func `unregister remains available without usage observations`() async throws {
        let fixture = AgentLifecycleFixture(leases: [AgentLifecycleFixture.lease()])
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        await fixture.usage.setFailing(true)
        let calls = await fixture.usage.calls
        let result = try await fixture.service.unregister(
            UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
        #expect(result.registered)
        #expect(result.releasedLeases.count == 1)
        #expect(await fixture.usage.calls == calls)
    }

    @Test
    func `a busy switch lock refuses unregister without removing the registration or leases`() async throws {
        let lease = AgentLifecycleFixture.lease()
        let fixture = AgentLifecycleFixture(leases: [lease], busy: true)
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        do {
            _ = try await fixture.service
                .unregister(UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
            Issue.record("Busy unregister must fail before mutation")
        } catch {
            #expect(error == .registryBusy)
        }
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) != nil)
        #expect(await fixture.leases.values == [lease])
        #expect(await fixture.audit.records.isEmpty)
    }

    @Test
    func `unregister releases unrelated pruned leases but returns only the target agents leases`() async throws {
        let expiredLease = AgentLifecycleFixture.lease()
        let targetLease = AgentLifecycleFixture.lease("000002", agent: AgentLifecycleFixture.second)
        let fixture = AgentLifecycleFixture(leases: [expiredLease, targetLease])
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        fixture.clock.advance(by: 600)
        _ = try await fixture.service.register(AgentLifecycleFixture.request(AgentLifecycleFixture.second))
        fixture.clock.advance(by: 600)
        fixture.trace.clear()

        let result = try await fixture.service.unregister(
            UnregisterAgentRequest(agentId: AgentLifecycleFixture.second.rawValue), surface: .http)

        #expect(result.ok)
        #expect(result.registered)
        #expect(result.agentId == AgentLifecycleFixture.second)
        #expect(result.releasedLeases == [targetLease.leaseId])
        #expect(await fixture.registry.agent(AgentLifecycleFixture.first) == nil)
        #expect(await fixture.registry.agent(AgentLifecycleFixture.second) == nil)
        #expect(await fixture.leases.values.isEmpty)
        let audit = await fixture.audit.records
        #expect(audit.count == 2)
        let expiredAudit = try #require(audit.first { $0.lease == expiredLease.leaseId })
        #expect(expiredAudit.actor.kind == .cli)
        #expect(expiredAudit.actor.agentId == nil)
        let targetAudit = try #require(audit.first { $0.lease == targetLease.leaseId })
        #expect(targetAudit.actor.kind == .agent)
        #expect(targetAudit.actor.agentId == AgentLifecycleFixture.second)
        for record in audit {
            #expect(record.action == .leaseRelease)
            #expect(record.surface == .http)
            #expect(record.result == .ok)
        }
        Self.expectReleaseUnderSwitchLock(fixture.trace, mutations: 2)
    }

    private static func expectReleaseUnderSwitchLock(_ trace: AgentLockTrace, mutations expected: Int = 1) {
        var held = false
        var mutations = 0
        for event in trace.events {
            switch event.name {
            case "switch.enter": held = true
            case "switch.exit": held = false
            case "lease.mutate.enter":
                #expect(held)
                mutations += 1
            default: break
            }
        }
        #expect(mutations == expected)
        #expect(!held)
    }
}

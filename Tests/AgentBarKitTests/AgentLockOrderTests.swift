import AgentBarKit
import Foundation
import Testing

struct AgentLockOrderTests {
    enum Operation: CaseIterable, Sendable {
        case register, heartbeat, heartbeatPruning, unregister, switchAccount, list, usage
    }

    @Test(arguments: Operation.allCases)
    func `agent operations keep registry and lease locks as independent leaves`(_ operation: Operation) async throws {
        let fixture = AgentLifecycleFixture(leases: [
            AgentLifecycleFixture.lease(agent: AgentLifecycleFixture.second),
        ])
        if operation == .heartbeatPruning {
            _ = try await fixture.service.register(AgentLifecycleFixture.request(AgentLifecycleFixture.second))
            fixture.clock.advance(by: 600)
        }
        _ = try await fixture.service.register(AgentLifecycleFixture.request())
        if operation == .heartbeatPruning { fixture.clock.advance(by: 600) }
        fixture.trace.clear()

        switch operation {
        case .register:
            _ = try await fixture.service.register(AgentLifecycleFixture.request())
        case .heartbeat, .heartbeatPruning:
            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: AgentLifecycleFixture.first.rawValue))
        case .unregister:
            _ = try await fixture.service
                .unregister(UnregisterAgentRequest(agentId: AgentLifecycleFixture.first.rawValue))
        case .switchAccount:
            let result = try await fixture.service.switchAccount(
                SwitchRequest(
                    agentId: AgentLifecycleFixture.first.rawValue, target: "codex-2", scope: .agent, apply: true),
                impliedHeartbeat: true)
            #expect(result.applied)
        case .list:
            _ = try await fixture.service.agents(includeStale: true)
        case .usage:
            _ = try await fixture.service.usage(include: [.agents])
        }

        let names = fixture.trace.events.map(\.name)
        #expect(names.contains { $0.hasPrefix("registry.") })
        Self.expectValidLockOrder(fixture.trace)
        if [.unregister, .switchAccount, .heartbeatPruning].contains(operation) {
            #expect(names.contains("switch.enter"))
            #expect(names.contains("lease.mutate.enter"))
        }
        if operation == .heartbeat || operation == .heartbeatPruning {
            let heartbeat = try #require(names.firstIndex(of: "registry.heartbeat.exit"))
            let renewal = try #require(names.lastIndex(of: "lease.mutate.enter"))
            #expect(heartbeat < renewal)
        }
        if operation == .switchAccount {
            let lease = try #require(names.lastIndex(of: "lease.mutate.exit"))
            let heartbeat = try #require(names.firstIndex(of: "registry.heartbeat.enter"))
            let completed = try #require(names.lastIndex(of: "registry.heartbeat.exit"))
            let unlocked = try #require(names.lastIndex(of: "switch.exit"))
            #expect(lease < heartbeat)
            #expect(completed < unlocked)
        }
        if operation == .list {
            #expect(!names.contains("switch.acquire"))
            #expect(!names.contains { $0.hasPrefix("lease.") })
        }
    }

    @Test
    func `fifty interleaved operations finish before the deadline without lock inversion`() async throws {
        let fixture = AgentLifecycleFixture()
        let ids = (0..<50).map { AgentID(rawValue: "worker-\($0)")! }
        for id in ids {
            _ = try await fixture.service.register(AgentLifecycleFixture.request(id))
        }
        fixture.trace.clear()
        var random = SeededGenerator(seed: 0xA63E17)
        let operations = ids.map { _ in random.element(of: Operation.allCases.filter { $0 != .heartbeatPruning }) }
        let completed = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await Self.runInterleaved(ids: ids, operations: operations, fixture: fixture)
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return false
            }
            let completed = try await group.next() ?? false
            group.cancelAll()
            while try await group.next() != nil {}
            return completed
        }
        #expect(completed, "Interleaved agent operations exceeded the five second deadline")
        #expect(Set(fixture.trace.events.map(\.operation)).count == 50)
        Self.expectValidLockOrder(fixture.trace)
    }

    private static func runInterleaved(
        ids: [AgentID], operations: [Operation], fixture: AgentLifecycleFixture) async throws
    {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (id, operation) in zip(ids, operations) {
                group.addTask {
                    try await AgentLockTraceContext.$operation.withValue(id.rawValue) {
                        switch operation {
                        case .register:
                            _ = try await fixture.service.register(AgentLifecycleFixture.request(id))
                        case .heartbeat, .heartbeatPruning:
                            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: id.rawValue))
                        case .unregister:
                            _ = try await fixture.service.unregister(UnregisterAgentRequest(agentId: id.rawValue))
                        case .switchAccount:
                            _ = try await fixture.service.switchAccount(
                                SwitchRequest(
                                    agentId: id.rawValue, target: "codex-2", scope: .agent, apply: true),
                                impliedHeartbeat: true)
                        case .list:
                            _ = try await fixture.service.agents()
                        case .usage:
                            _ = try await fixture.service.usage(include: [.agents])
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    private static func expectValidLockOrder(_ trace: AgentLockTrace) {
        // Independent requests may hold different leaves concurrently; no request may nest them.
        for events in Dictionary(grouping: trace.events, by: \.operation).values {
            var held: [String] = []
            for event in events {
                let name = event.name
                if name == "switch.acquire" {
                    #expect(held.isEmpty, "The outer switch lock must not be acquired while a leaf is held")
                } else if name.hasSuffix(".enter") {
                    let lock = String(name.split(separator: ".")[0])
                    if lock == "switch" {
                        #expect(held.isEmpty)
                    } else {
                        #expect(!held.contains("registry"))
                        #expect(!held.contains("lease"))
                    }
                    held.append(lock)
                } else if name.hasSuffix(".exit") {
                    let lock = String(name.split(separator: ".")[0])
                    #expect(held.last == lock)
                    _ = held.popLast()
                }
            }
            #expect(held.isEmpty)
        }
    }
}

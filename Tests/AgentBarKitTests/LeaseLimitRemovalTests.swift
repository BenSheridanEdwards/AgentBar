import AgentBarKit
import Foundation
import Testing

struct LeaseLimitRemovalTests {
    @Test(arguments: [1, 2])
    func `legacy claim limits grant five concurrent claims without conflicts or switch refusals`(
        limit: Int) async throws
    {
        let loaded = try AgentBarConfigLoader.decode(Data("""
        {"machine":{"id":"mini"},"accountPolicy":{"leases":{"maxClaimsPerAccount":\(limit)}}}
        """.utf8))
        #expect(loaded.issues.isEmpty)
        let policy = loaded.config.accountPolicy
        let store = InMemoryLeaseStore()
        let granted = try await withThrowingTaskGroup(of: Lease.self) { group in
            for index in 1...5 {
                group.addTask {
                    try await store.mutate { leases throws(SwitchRefusal) in
                        let result = try LeaseLedger.claim(
                            LeaseClaim(
                                accountKey: key("codex-2"),
                                machine: Fixtures.mini,
                                agentId: AgentID(rawValue: "agent-\(index)")!,
                                scope: .agent),
                            in: leases,
                            policy: policy,
                            provider: .codex,
                            now: Fixtures.now,
                            newID: LeaseID(rawValue: "lse_00000\(index)")!).get()
                        return (result.leases, result.granted)
                    }
                }
            }
            var count = 0
            for try await _ in group {
                count += 1
            }
            return count
        }
        let leases = await store.leases(now: Fixtures.now)
        #expect(granted == 5)
        #expect(leases.count == 5)
        #expect(LeaseLedger.conflicts(leases, policy: policy, providerOf: { _ in .codex }).isEmpty)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(PolicyInput(
            accounts: Fixtures.workedInventory,
            claims: LeaseLedger.claimSnapshot(leases, caller: nil, now: Fixtures.now),
            now: Fixtures.now))
        #expect(outcome.evaluation.evaluation(for: key("codex-2"))?.allowedNow == true)
        let plan = try SwitchPlanner.plan(
            SwitchIntent(agentID: #require(AgentID(rawValue: "next-agent")), target: .account(key("codex-2"))),
            outcome: outcome,
            policy: policy).get()
        #expect(plan.to == key("codex-2"))
    }

    @Test(arguments: ["1", "2", "0", "-1", "true", "null", #""obsolete""#])
    func `deprecated claim keys are silently ignored and omitted from encoded policy`(value: String) throws {
        let loaded = try AgentBarConfigLoader.decode(Data("""
        {"machine":{"id":"mini"},"accountPolicy":{"leases":{"maxClaimsPerAccount":\(value)}}}
        """.utf8))
        #expect(loaded.issues.isEmpty)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config.accountPolicy)
        let text = try #require(String(bytes: encoded, encoding: .utf8))
        #expect(!text.contains("maxClaimsPerAccount"))
    }
}

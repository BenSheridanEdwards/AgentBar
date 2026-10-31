import AgentBarKit
import Foundation
import Testing

struct LeaseLedgerTests {
    private static var cappedPolicy: AccountPolicy {
        var policy = AccountPolicy.default
        policy.leases.maxClaimsPerAccount = 2
        return policy
    }

    @Test func `empty ledger grants a claim with the configured lifetime`() throws {
        var policy = AccountPolicy.default
        policy.leases.ttlSeconds = 120
        let result = try Self.claim(in: [], policy: policy)
        #expect(result.leases == [result.granted])
        #expect(result.granted.accountKey == key("codex-2"))
        #expect(result.granted.claimedAt == Fixtures.now)
        #expect(result.granted.expiresAt == Fixtures.now.addingTimeInterval(120))
    }

    @Test func `same agent and key renew the identity and preserve claim priority`() throws {
        let original = Self.lease("000001", agent: "caller", claimedAt: Fixtures.now.addingTimeInterval(-60))
        let result = try Self.claim(in: [original], scope: .machine)
        #expect(result.leases.count == 1)
        #expect(result.granted.leaseId == original.leaseId)
        #expect(result.granted.claimedAt == original.claimedAt)
        #expect(result.granted.scope == .machine)
        #expect(result.granted.expiresAt == Fixtures.now.addingTimeInterval(600))
    }

    @Test func `claiming another account replaces only the callers local lease`() throws {
        let local = Self.lease("000001", account: "codex-1", agent: "caller")
        let peer = Self.lease("000002", account: "codex-1", agent: "caller", machine: "studio")
        let other = Self.lease("000003", account: "codex-1", agent: "other")
        let result = try Self.claim(in: [local, peer, other])
        #expect(!result.leases.contains(local))
        #expect(result.leases.contains(peer))
        #expect(result.leases.contains(other))
        #expect(result.leases.count == 3)
    }

    @Test func `two other live claims refuse a capped account without releasing the callers old claim`() {
        let leases = [
            Self.lease("000001", agent: "other-1"),
            Self.lease("000002", agent: "other-2", machine: "studio"),
            Self.lease("000003", account: "codex-1", agent: "caller"),
        ]
        let result = LeaseLedger.claim(
            Self.request(),
            in: leases,
            policy: Self.cappedPolicy,
            provider: .codex,
            now: Fixtures.now,
            newID: Self.id("000004"))
        #expect(throws: SwitchRefusal(code: .leaseCap, detail: "Target account has reached its claim limit")) {
            try result.get()
        }
        #expect(leases.count == 3)
    }

    @Test func `unrestricted providers allow three simultaneous claims`() throws {
        var leases: [Lease] = []
        for index in 1...3 {
            let result = try Self.claim(
                in: leases,
                account: "opencodego",
                agent: "agent-\(index)",
                policy: Self.cappedPolicy,
                provider: .opencodego,
                suffix: "00000\(index)")
            leases = result.leases
        }
        #expect(leases.count == 3)
        #expect(LeaseLedger.conflicts(leases, policy: Self.cappedPolicy, providerOf: { _ in .opencodego }).isEmpty)
    }

    @Test func `expiry is exclusive and expired claims are pruned before the cap`() throws {
        let leases = [
            Self.lease("000001", agent: "other-1", expiresAt: Fixtures.now),
            Self.lease("000002", agent: "other-2", expiresAt: Fixtures.now.addingTimeInterval(-1)),
        ]
        #expect(LeaseLedger.live(leases, now: Fixtures.now).isEmpty)
        let result = try Self.claim(in: leases, policy: Self.cappedPolicy)
        #expect(result.leases == [result.granted])
    }

    @Test func `an expired same agent claim gets a fresh identity and priority`() throws {
        let old = Self.lease("000001", agent: "caller", expiresAt: Fixtures.now)
        let result = try Self.claim(in: [old])
        #expect(result.granted.leaseId != old.leaseId)
        #expect(result.granted.claimedAt == Fixtures.now)
    }

    @Test func `merge conflict loses the latest claim regardless of input ordering`() {
        let first = Self.lease("000001", agent: "one", claimedAt: Fixtures.now.addingTimeInterval(-2))
        let second = Self.lease("000002", agent: "two", claimedAt: Fixtures.now.addingTimeInterval(-1))
        let last = Self.lease("000003", agent: "three")
        for leases in [[first, second, last], [last, first, second], [second, last, first]] {
            #expect(LeaseLedger.conflicts(leases, policy: Self.cappedPolicy, providerOf: { _ in
                .codex
            }) == [last.leaseId])
        }
    }

    @Test func `merge priority breaks time ties by machine then lease identity`() {
        let lowerID = Self.lease("000001", agent: "one")
        let higherID = Self.lease("000002", agent: "two")
        let peer = Self.lease("000000", agent: "three", machine: "studio")
        let all = [higherID, peer, lowerID]
        #expect(LeaseLedger.conflicts(all, policy: Self.cappedPolicy, providerOf: { _ in .codex }) == [peer.leaseId])
        var policy = AccountPolicy.default
        policy.leases.maxClaimsPerAccount = 1
        #expect(LeaseLedger.conflicts(all, policy: policy, providerOf: { _ in .codex }) == [
            higherID.leaseId,
            peer.leaseId,
        ])
    }

    @Test func `merge caps are per account and unknown providers are ignored`() {
        let leases = [
            Self.lease("000001", account: "codex-1", agent: "one"),
            Self.lease("000002", account: "codex-1", agent: "two"),
            Self.lease("000003", account: "codex-2", agent: "three"),
        ]
        #expect(LeaseLedger.conflicts(leases, policy: Self.cappedPolicy, providerOf: { _ in .codex }).isEmpty)
        var policy = AccountPolicy.default
        policy.leases.maxClaimsPerAccount = 1
        #expect(LeaseLedger.conflicts(leases, policy: policy, providerOf: { _ in nil }).isEmpty)
    }

    @Test func `claim snapshot includes caller holdings and evaluation excludes their own claim`() throws {
        let leases = [
            Self.lease("000001", agent: "caller"), Self.lease("000002", agent: "other"),
            Self.lease("000003", account: "codex-1", agent: "expired", expiresAt: Fixtures.now),
        ]
        let caller = try AgentID(validating: "caller")
        let snapshot = LeaseLedger.claimSnapshot(leases, caller: caller, now: Fixtures.now)
        #expect(snapshot.counts == [key("codex-2"): 2])
        #expect(snapshot.heldByCaller == [key("codex-2")])
        let evaluation = try #require(Fixtures.policyEngine(policy: Self.cappedPolicy).evaluate(PolicyInput(
            accounts: Fixtures.workedInventory, claims: snapshot, now: Fixtures.now)).evaluation(for: key("codex-2")))
        #expect(evaluation.claims == 2)
        #expect(evaluation.claimsOthers == 1)
        #expect(evaluation.allowedNow)
        #expect(LeaseLedger.claimSnapshot(leases, caller: nil, now: Fixtures.now).heldByCaller.isEmpty)
    }

    @Test func `renewal updates only live caller leases and cannot revive expired claims`() throws {
        let own = Self.lease("000001", agent: "caller")
        let other = Self.lease("000002", agent: "other")
        let expired = Self.lease("000003", account: "codex-1", agent: "caller", expiresAt: Fixtures.now)
        let renewed = try LeaseLedger.renew(
            agent: AgentID(validating: "caller"), in: [own, other, expired], ttl: 900, now: Fixtures.now)
        #expect(renewed.count == 2)
        #expect(renewed.first?.leaseId == own.leaseId)
        #expect(renewed.first?.claimedAt == own.claimedAt)
        #expect(renewed.first?.expiresAt == Fixtures.now.addingTimeInterval(900))
        #expect(renewed.last == other)
    }

    @Test func `release can target one account or all of the callers leases`() throws {
        let first = Self.lease("000001", account: "codex-1", agent: "caller")
        let second = Self.lease("000002", agent: "caller", machine: "studio")
        let other = Self.lease("000003", agent: "other")
        let caller = try AgentID(validating: "caller")
        #expect(LeaseLedger.release(agent: caller, accountKey: key("codex-1"), in: [first, second, other]) == [
            second,
            other,
        ])
        #expect(LeaseLedger.release(agent: caller, in: [first, second, other]) == [other])
    }

    @Test func `a duplicate generated identity is refused`() {
        let existing = Self.lease("999999", account: "codex-1", agent: "other")
        #expect(throws: SwitchRefusal(code: .leaseConflict, detail: "Agent Bar lease identity is already in use")) {
            try Self.claim(in: [existing])
        }
    }

    @Test func `in memory mutations are atomic and throwing mutations preserve state`() async throws {
        let original = Self.lease("000001", agent: "caller")
        let store = InMemoryLeaseStore(leases: [original])
        do {
            let _: Int = try await store.mutate { _ throws(SwitchRefusal) in
                throw SwitchRefusal(code: .leaseCap, detail: "Fixture refusal")
            }
            Issue.record("Expected the mutation to fail")
        } catch {
            #expect(error.code == .leaseCap)
        }
        #expect(await store.leases(now: Fixtures.now) == [original])
        await withTaskGroup(of: Void.self) { group in
            for index in 2...9 {
                group.addTask {
                    let lease = Self.lease("00000\(index)", account: "opencodego", agent: "agent-\(index)")
                    _ = try? await store.mutate { ($0 + [lease], true) }
                }
            }
        }
        #expect(await store.leases(now: Fixtures.now).count == 9)
    }

    @Test func `store claim source supplies caller aware snapshots`() async throws {
        let own = Self.lease("000001", agent: "caller")
        let source = LeaseStoreClaimSource(store: InMemoryLeaseStore(leases: [own]))
        let snapshot = try await source.claims(now: Fixtures.now, caller: AgentID(validating: "caller"))
        #expect(snapshot.counts == [key("codex-2"): 1])
        #expect(snapshot.heldByCaller == [key("codex-2")])
    }

    @Test(arguments: ["", "fixture", "lse_00000", "lse_0000000", "lse_oooooo", "lse_IIIIII", "lse_00000U"])
    func `lease IDs reject malformed or ambiguous characters`(_ raw: String) {
        #expect(LeaseID(rawValue: raw) == nil)
    }

    @Test func `lease IDs encode as strings and the default generator produces valid IDs`() throws {
        let identifier = Self.id("7Q2M4K")
        #expect(try String(data: JSONEncoder().encode(identifier), encoding: .utf8) == "\"lse_7Q2M4K\"")
        #expect(try JSONDecoder().decode(LeaseID.self, from: Data("\"lse_7Q2M4K\"".utf8)) == identifier)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LeaseID.self, from: Data("\"invalid\"".utf8))
        }
        let generated = RandomLeaseIDGenerator().next()
        #expect(LeaseID(rawValue: generated.rawValue) == generated)
    }

    private static func id(_ suffix: String) -> LeaseID {
        guard let id = LeaseID(rawValue: "lse_" + suffix) else { preconditionFailure("Invalid fixture lease ID") }
        return id
    }

    private static func request(
        account: String = "codex-2", agent: String = "caller", scope: SwitchScope = .agent) -> LeaseClaim
    {
        LeaseClaim(accountKey: key(account), machine: Fixtures.mini, agentId: AgentID(rawValue: agent)!, scope: scope)
    }

    private static func claim(
        in leases: [Lease],
        account: String = "codex-2",
        agent: String = "caller",
        scope: SwitchScope = .agent,
        policy: AccountPolicy = .default,
        provider: AccountProvider = .codex,
        suffix: String = "999999") throws -> (leases: [Lease], granted: Lease)
    {
        try LeaseLedger.claim(
            self.request(account: account, agent: agent, scope: scope),
            in: leases,
            policy: policy,
            provider: provider,
            now: Fixtures.now,
            newID: self.id(suffix)).get()
    }

    private static func lease(
        _ suffix: String,
        account: String = "codex-2",
        agent: String,
        machine: String = "mini",
        claimedAt: Date = Fixtures.now,
        expiresAt: Date = Fixtures.now.addingTimeInterval(60)) -> Lease
    {
        Lease(
            leaseId: self.id(suffix),
            accountKey: key(account),
            machine: MachineID(rawValue: machine)!,
            agentId: AgentID(rawValue: agent)!,
            scope: .agent,
            claimedAt: claimedAt,
            expiresAt: expiresAt)
    }
}

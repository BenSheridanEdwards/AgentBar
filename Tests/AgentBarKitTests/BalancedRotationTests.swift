import Foundation
import Testing
@testable import AgentBarKit

struct BalancedRotationTests {
    private func policy(_ extra: String = "") throws -> AccountPolicy {
        let json = """
        {"accountPolicy": {"switchFloorPercent":15,\(extra)
          "roles": {
            "planner": {"fallbackChain":"executor","onExhausted":"fallback",
              "chain": [{"accountKey":"claude-2"},{"accountKey":"claude-1"}]},
            "reviewer": {"fallbackChain":"executor","onExhausted":"fallback",
              "chain": [{"accountKey":"claude-2"},{"accountKey":"claude-1"}]},
            "executor": {"chain": [{"accountKey":"codex-1"},{"accountKey":"codex-2"},
              {"accountKey":"claude-2"},{"accountKey":"claude-1"},
              {"accountKey":"opencodego"},{"accountKey":"opencodego-2"}]}
          }
        }}
        """
        var policy = try AgentBarConfigLoader.decode(Data(json.utf8)).config.accountPolicy
        if !extra.contains("selection") { policy.selection = .balanced }
        return policy
    }

    private func view(_ name: String, _ remaining: Double, reset: Date? = nil) -> AccountUsageView {
        Fixtures.view(name, windows: [Fixtures.sample(.session, remaining, resetsAt: reset)])
    }

    private func recommend(
        _ accounts: [AccountUsageView],
        current: String? = nil,
        claims: ClaimSnapshot = .none,
        role: AgentRole = .executor,
        latches: [AccountKey: FloorLatch] = [:],
        extra: String = "") throws -> RecommendationOutcome
    {
        try Fixtures.policyEngine(policy: self.policy(extra)).recommend(PolicyInput(
            role: role,
            accounts: accounts,
            claims: claims,
            latches: latches,
            current: current.map(key),
            now: Fixtures.now))
    }

    @Test(arguments: [AgentRole.executor, .subagent])
    func `new job chooses most remaining inside the first eligible tier`(_ role: AgentRole) throws {
        let result = try self.recommend([
            self.view("codex-1", 45), self.view("codex-2", 61), self.view("claude-1", 99),
        ], role: role)
        #expect(result.recommendation.accountKey == key("codex-2"))
        #expect(result.recommendation.preferenceRank == 2)
        #expect(result.recommendation.urgency == .now)
    }

    @Test
    func `no current executor never skips eligible Codex for Claude`() throws {
        let result = try self.recommend([
            self.view("codex-1", 15), self.view("codex-2", 61),
            self.view("claude-2", 80), self.view("claude-1", 100),
        ])
        #expect(result.recommendation.accountKey == key("codex-2"))
        #expect(result.recommendation.preferenceRank == 2)
        #expect(result.recommendation.action == .switchAccount)
    }

    @Test
    func `tiers are consecutive provider runs and stay applies only within selected tier`() throws {
        var policy = try self.policy()
        policy.roles[.executor]?.chain = .links([
            .account(key("codex-1")), .account(key("claude-1")), .account(key("codex-2")),
        ])
        let result = Fixtures.policyEngine(policy: policy).recommend(.init(
            role: .executor,
            accounts: [
                self.view("codex-1", 15),
                self.view("claude-1", 40),
                self.view("codex-2", 99),
            ],
            current: key("codex-2"),
            now: Fixtures.now)).recommendation
        #expect(result.accountKey == key("claude-1"))
        #expect(result.urgency == .atNextBoundary)
    }

    @Test(arguments: [7.0, 8.0, 8.5])
    func `stay margin moves only beyond margin and only at next boundary`(_ difference: Double) throws {
        let result = try self.recommend([
            self.view("codex-1", 45), self.view("codex-2", 45 + difference),
        ], current: "codex-1").recommendation
        #expect(result.accountKey == key(difference <= 8 ? "codex-1" : "codex-2"))
        #expect(result.action == (difference <= 8 ? .stay : .switchAccount))
        #expect(result.urgency == (difference <= 8 ? .none : .atNextBoundary))
    }

    @Test(arguments: [15.0, 0.0])
    func `floor and exhausted current move immediately`(_ remaining: Double) throws {
        let result = try self.recommend([
            self.view("codex-1", remaining), self.view("codex-2", 40),
        ], current: "codex-1").recommendation
        #expect(result.accountKey == key("codex-2"))
        #expect(result.urgency == .now)
    }

    @Test
    func `lease penalty spreads four new jobs evenly and excludes own claim`() throws {
        let accounts = [self.view("codex-1", 60), self.view("codex-2", 60)]
        var leases: [Lease] = []
        var chosen: [AccountKey] = []
        for index in 0..<4 {
            let result = try self.recommend(accounts, claims: LeaseLedger.claimSnapshot(
                leases, caller: nil, now: Fixtures.now))
            let target = try #require(result.recommendation.accountKey)
            chosen.append(target)
            let request = try LeaseClaim(
                accountKey: target,
                machine: Fixtures.mini,
                agentId: #require(AgentID(rawValue: "job-\(index)")),
                scope: .agent)
            leases = try LeaseLedger.claim(
                request,
                in: leases,
                policy: self.policy(),
                provider: .codex,
                now: Fixtures.now,
                newID: #require(LeaseID(rawValue: "lse_00000\(index)"))).get().leases
        }
        #expect(chosen == [key("codex-1"), key("codex-2"), key("codex-1"), key("codex-2")])
        let own = try self.recommend(accounts, claims: LeaseLedger.claimSnapshot(
            Array(leases.prefix(1)), caller: AgentID(rawValue: "job-0"), now: Fixtures.now))
        #expect(own.recommendation.accountKey == key("codex-1"))
    }

    @Test
    func `equal scores prefer earliest binding reset then chain order`() throws {
        let earlier = Fixtures.now.addingTimeInterval(1800)
        let later = Fixtures.now.addingTimeInterval(3600)
        let result = try self.recommend([
            self.view("codex-1", 60, reset: later), self.view("codex-2", 60, reset: earlier),
        ])
        #expect(result.recommendation.accountKey == key("codex-2"))
        let tied = try self.recommend([self.view("codex-2", 60), self.view("codex-1", 60)])
        #expect(tied.recommendation.accountKey == key("codex-1"))
    }

    @Test(arguments: [AgentRole.planner, .reviewer])
    func `Ben chain only config balances Claude and falls back to balanced Codex`(_ role: AgentRole) throws {
        let accounts = [
            self.view("claude-2", 40),
            self.view("claude-1", 70),
            self.view("codex-1", 40),
            self.view("codex-2", 61),
        ]
        #expect(try self.recommend(accounts, role: role).recommendation.accountKey == key("claude-1"))
        let latches = Dictionary(uniqueKeysWithValues: ["claude-1", "claude-2"].map {
            (key($0), FloorLatch(
                accountKey: key($0),
                window: .session,
                releaseAt: Fixtures.now.addingTimeInterval(3600),
                latchedAt: Fixtures.now))
        })
        let fallback = try self.recommend(accounts, role: role, latches: latches).recommendation
        #expect(fallback.accountKey == key("codex-2"))
        #expect(fallback.handoffRequired)
        var policy = try self.policy()
        policy.roles[role]?.fallbackChain = .some(nil)
        let wait = Fixtures.policyEngine(policy: policy).recommend(.init(
            role: role, accounts: accounts, latches: latches, now: Fixtures.now))
        #expect(wait.recommendation.action == .wait)
    }

    @Test
    func `priority selection retains strict chain preference`() throws {
        let result = try self.recommend(
            [
                self.view("codex-1", 40), self.view("codex-2", 90), self.view("claude-1", 100),
            ],
            current: "codex-2",
            extra: #""selection":"priority","#).recommendation
        #expect(result.accountKey == key("codex-1"))
        #expect(result.urgency == .atNextBoundary)
        #expect(result.reason == .chainPreferred)
    }

    @Test
    func `malformed balance field keeps valid sibling`() throws {
        let policy = try self.policy(#""balance":{"stayMarginPercent":"bad","leasePenaltyPercent":4},"#)
        let json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(policy)) as? [String: Any])
        let balance = try #require(json["balance"] as? [String: Any])
        #expect(balance["stayMarginPercent"] as? Double == 8)
        #expect(balance["leasePenaltyPercent"] as? Double == 4)
    }

    @Test
    func `recommendation JSON adds selection and nullable candidate scores`() throws {
        let outcome = try self.recommend([self.view("codex-1", 15), self.view("codex-2", 61)])
        let document = RecommendationDocument(machine: Fixtures.mini, outcome: outcome)
        let data = try AgentBarJSON.encoder().encode(document)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 1)
        #expect(json["selection"] as? String == "balanced")
        let rows = try #require(json["fallbackChain"] as? [[String: Any]])
        #expect(rows[0]["score"] is NSNull)
        #expect(rows[1]["score"] as? Double == 46)
    }

    @Test
    func `schema one recommendations from priority clients still decode`() throws {
        let outcome = try self.recommend([self.view("codex-1", 60)])
        var json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(
            RecommendationDocument(machine: Fixtures.mini, outcome: outcome))) as? [String: Any])
        json.removeValue(forKey: "selection")
        var rows = try #require(json["fallbackChain"] as? [[String: Any]])
        rows[0].removeValue(forKey: "score")
        json["fallbackChain"] = rows
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: data)
        #expect(decoded.recommendedNext.accountKey == key("codex-1"))
        let encoded = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(decoded)) as? [String: Any])
        #expect(encoded["selection"] as? String == "priority")
    }

    @Test(arguments: [false, true])
    func `unknown loses to a reading and remains eligible alone`(_ withFlooredPeer: Bool) throws {
        let unknown = Fixtures.view("codex-1")
        #expect(try self.recommend([unknown, self.view("codex-2", 40)])
            .recommendation.accountKey == key("codex-2"))
        #expect(try self.recommend([unknown, self.view("codex-2", 15), self.view("claude-1", 80)])
            .recommendation.accountKey == key("codex-1"))
        let alone = try self.recommend([unknown] + (withFlooredPeer ? [self.view("codex-2", 15)] : []))
        #expect(alone.recommendation.accountKey == key("codex-1"))
        #expect(alone.recommendation.action != .wait)
    }

    @Test
    func `Grok is excluded in an all accounts link`() throws {
        var policy = try self.policy()
        policy.roles[.executor]?.chain = .links([.allAccounts(of: .grok)])
        let result = Fixtures.policyEngine(policy: policy).recommend(.init(
            accounts: [self.view("grok-1", 100)], now: Fixtures.now))
        #expect(result.recommendation.action == .wait)
    }

    @Test
    func `Codex accounts at the floor hand the job to Claude`() throws {
        let result = try self.recommend([
            self.view("codex-1", 15), self.view("codex-2", 10), self.view("claude-1", 80),
        ])
        #expect(result.recommendation.accountKey == key("claude-1"))
    }
}

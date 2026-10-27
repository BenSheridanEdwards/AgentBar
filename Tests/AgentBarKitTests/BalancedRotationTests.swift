import Foundation
import Testing
@testable import AgentBarKit

struct BalancedRotationTests {
    private func policy(_ extra: String = "") throws -> AccountPolicy {
        let json = """
        {"accountPolicy": {\(extra)
          "roles": {
            "planner": {"chain": [{"accountKey":"claude-2"},{"accountKey":"claude-1"}]},
            "reviewer": {"chain": [{"accountKey":"claude-2"},{"accountKey":"claude-1"}]},
            "executor": {"chain": [{"accountKey":"codex-1"},{"accountKey":"codex-2"},
              {"accountKey":"claude-2"},{"accountKey":"claude-1"},
              {"accountKey":"opencodego"},{"accountKey":"opencodego-2"}]}
          }
        }}
        """
        return try AgentBarConfigLoader.decode(Data(json.utf8)).config.accountPolicy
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

    @Test
    func `default selection is balanced with a fifteen percent floor`() throws {
        let object = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(AccountPolicy.default)) as? [String: Any])
        #expect(object["selection"] as? String == "balanced")
        #expect(AccountPolicy.default.switchFloorPercent == 15)
        let balance = try #require(object["balance"] as? [String: Any])
        #expect(balance["stayMarginPercent"] as? Double == 8)
        #expect(balance["leasePenaltyPercent"] as? Double == 2)
    }

    @Test(arguments: [AgentRole.executor, .subagent])
    func `new job chooses most remaining inside the first eligible tier`(_ role: AgentRole) throws {
        let result = try self.recommend([
            self.view("codex-1", 45), self.view("codex-2", 61), self.view("claude-1", 99),
        ], role: role)
        #expect(result.recommendation.accountKey == key("codex-2"))
        #expect(result.recommendation.preferenceRank == 2)
        #expect(result.recommendation.urgency == .now)
        #expect(result.recommendation.detail.contains("balanced: codex-2 46 > codex-1 30"))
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

    @Test
    func `unfloored accounts still need fresh known usage and score with zero floor`() throws {
        for account in [Fixtures.view("opencodego"), Fixtures.view(
            "opencodego",
            windows: [Fixtures.sample(.session, 99)],
            measuredAt: Fixtures.now.addingTimeInterval(-601))]
        {
            let result = try self.recommend([account])
            #expect(result.recommendation.action == .wait)
        }
        let result = try self.recommend([self.view("opencodego", 60)])
        let json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(result.evaluation.chain)) as? [[String: Any]])
        #expect(json.first?["score"] as? Double == 60)
    }

    @Test(arguments: [7.0, 8.0, 8.5])
    func `stay margin moves only beyond margin and only at next boundary`(_ difference: Double) throws {
        let result = try self.recommend([
            self.view("codex-1", 45), self.view("codex-2", 45 + difference),
        ], current: "codex-1").recommendation
        #expect(result.accountKey == key(difference <= 8 ? "codex-1" : "codex-2"))
        #expect(result.action == (difference <= 8 ? .stay : .switchAccount))
        #expect(result.urgency == (difference <= 8 ? .none : .atNextBoundary))
        #expect(result.detail.contains(difference <= 8 ? "within +8 margin" : "beyond +8 margin"))
    }

    @Test
    func `staying on the best account does not describe the runner up gap as within margin`() throws {
        let result = try self.recommend([
            self.view("codex-1", 90), self.view("codex-2", 40),
        ], current: "codex-1").recommendation
        #expect(result.action == .stay)
        #expect(result.detail.contains("balanced: codex-1 75 > codex-2 25"))
        #expect(!result.detail.contains("margin"))
    }

    @Test(arguments: [15.0, 0.0])
    func `floor and exhausted current move immediately`(_ remaining: Double) throws {
        let result = try self.recommend([
            self.view("codex-1", remaining), self.view("codex-2", 40),
        ], current: "codex-1").recommendation
        #expect(result.accountKey == key("codex-2"))
        #expect(result.urgency == .now)
        #expect(result.detail.contains("balanced: codex-2 25"))
    }

    @Test
    func `floor latched unknown stale and fully spent accounts are excluded`() throws {
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Fixtures.now.addingTimeInterval(3600),
            latchedAt: Fixtures.now)
        let unusable = [
            self.view("codex-1", 15), self.view("codex-1", 0), self.view("codex-1", 100),
            Fixtures.view("codex-1"),
            Fixtures.view(
                "codex-1",
                windows: [Fixtures.sample(.session, 99)],
                measuredAt: Fixtures.now.addingTimeInterval(-601)),
        ]
        for (index, account) in unusable.enumerated() {
            let result = try self.recommend(
                [account, self.view("codex-2", 30)],
                latches: index == 2 ? [key("codex-1"): latch] : [:])
            #expect(result.recommendation.accountKey == key("codex-2"))
            #expect(result.evaluation.chain.first?.allowedNow == false)
        }
        let spent = Fixtures.view("grok-1", windows: [Fixtures.sample(.credits, 0)])
        let result = Fixtures.policyEngine().recommend(.init(accounts: [spent], now: Fixtures.now))
        #expect(result.recommendation.action == .wait)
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

    @Test(arguments: [#""balanced""#, #""priority""#, #""future""#, "null", "7"])
    func `selection decodes independently and round trips`(_ selection: String) throws {
        let policy = try self.policy("\"selection\":\(selection),")
        let data = try AgentBarJSON.encoder().encode(policy)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["selection"] as? String == (selection == #""priority""# ? "priority" : "balanced"))
        #expect(try AgentBarJSON.decoder().decode(AccountPolicy.self, from: data) == policy)
    }

    @Test(arguments: [-1.0, 101.0, 0.0, 100.0, 2.5])
    func `balance percentages validate independently and ignore unknown keys`(_ percent: Double) throws {
        let policy = try self.policy("""
        "balance":{"stayMarginPercent":\(percent),"leasePenaltyPercent":\(percent),"future":true},
        """)
        let data = try AgentBarJSON.encoder().encode(policy)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let balance = try #require(json["balance"] as? [String: Any])
        #expect(balance["stayMarginPercent"] as? Double == ((0...100).contains(percent) ? percent : 8))
        #expect(balance["leasePenaltyPercent"] as? Double == ((0...100).contains(percent) ? percent : 2))
        #expect(balance["future"] == nil)
        #expect(try AgentBarJSON.decoder().decode(AccountPolicy.self, from: data) == policy)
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
}

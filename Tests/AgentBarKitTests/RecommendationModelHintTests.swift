import AgentBarKit
import Foundation
import Testing

struct RecommendationModelHintTests {
    @Test
    func `Claude plan recommends opus`() {
        let document = self.document(role: .planner, accounts: [self.healthy("claude-1")])
        #expect(document.recommendedNext.accountKey == key("claude-1"))
        #expect(document.modelHint == .opus)
    }

    @Test(arguments: [(AgentRole.executor, "codex-1"), (.executor, "grok-1"), (.experiment, "opencodego")])
    func `other providers recommend best`(_ role: AgentRole, _ account: String) {
        let accounts = [self.healthy(account)] + (account == "grok-1" ? ["codex-1", "codex-2"].map {
            Fixtures.view($0, windows: [Fixtures.sample(.session, 25)])
        } : [])
        let document = self.document(role: role, accounts: accounts)
        #expect(document.recommendedNext.accountKey == key(account))
        #expect(document.modelHint == .best)
    }

    @Test
    func `model hints never include haiku`() {
        #expect(Set(ModelHint.allCases.map(\.rawValue)) == ["opus", "best"])
    }

    @Test
    func `all at the floor preserves wait and omits the hint`() throws {
        let document = self.document(accounts: ["codex-1", "codex-2"].map {
            Fixtures.view($0, windows: [Fixtures.sample(.session, 25)])
        })
        #expect(document.exhausted)
        #expect(document.exhaustedReason == .allAtFloor)
        #expect(document.recommendedNext.action == .wait)
        #expect(document.recommendedNext.reason == .allExhausted)
        #expect(document.recommendedNext.waitUntil == utc("2026-10-23T16:40:00Z"))
        #expect(document.recommendedNext.accountKey == key("codex-1"))
        #expect(document.modelHint == nil)
        #expect(try self.object(document)["modelHint"] == nil)
        #expect(try self.object(document)["exhausted"] as? Bool == true)
        #expect(try self.object(document)["exhaustedReason"] as? String == "all-at-floor")
    }

    @Test(arguments: [false, true], [80.0, 10.0])
    func `disabled accounts and failed credentials are unavailable`(_ disabled: Bool, _ remaining: Double) {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, remaining)])
        let account = AccountUsageView(
            ref: view.ref,
            accountKey: view.accountKey,
            label: view.label,
            credentialState: disabled ? .ok : .expired,
            windows: view.windows,
            measuredAt: Fixtures.now,
            status: disabled ? .disabled : nil)
        let document = self.document(accounts: [account])
        #expect(document.exhausted)
        #expect(document.exhaustedReason == .allUnavailable)
    }

    @Test
    func `latched and manually exhausted accounts count as at the floor`() {
        let view = self.healthy("codex-2")
        let marked = AccountUsageView(
            ref: view.ref,
            accountKey: view.accountKey,
            label: view.label,
            credentialState: .ok,
            status: .exhausted)
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Fixtures.now.addingTimeInterval(600),
            latchedAt: Fixtures.now)
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: [self.healthy("codex-1"), marked], latches: [key("codex-1"): latch], now: Fixtures.now))
        let document = RecommendationDocument(machine: Fixtures.mini, outcome: outcome)
        #expect(document.exhausted)
        #expect(document.exhaustedReason == .allAtFloor)
    }

    @Test
    func `no mapped chain accounts reports an empty chain`() {
        let document = self.document(role: .experiment, accounts: [self.healthy("codex-1")])
        #expect(document.exhausted)
        #expect(document.exhaustedReason == .noChainAccounts)
        #expect(document.recommendedNext.reason == .allExhausted)
        #expect(document.recommendedNext.accountKey == nil)
    }

    @Test
    func `policy wait with an eligible evaluated fallback is not exhausted`() {
        let policy = Fixtures.policy(plannerMode: .wait, maxWaitMinutes: 1000)
        let document = self.document(role: .planner, accounts: Fixtures.workedInventory, policy: policy)
        #expect(document.recommendedNext.action == .wait)
        #expect(document.fallbackChain.contains { $0.allowedNow })
        #expect(!document.exhausted)
        #expect(document.exhaustedReason == nil)
        #expect(document.modelHint == nil)
    }

    @Test
    func `policy wait without an eligible fallback is exhausted`() {
        let policy = Fixtures.policy(plannerMode: .wait, maxWaitMinutes: 1000)
        let accounts = ["claude-1", "claude-2", "opencodego"].map {
            Fixtures.view($0, windows: [Fixtures.sample(.session, 0)])
        }
        let document = self.document(role: .planner, accounts: accounts, policy: policy)
        #expect(document.exhausted && document.recommendedNext.reason == .wait(.planner))
        #expect(document.exhaustedReason == .allAtFloor)
    }

    @Test
    func `staying on an off chain account is not exhausted`() {
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            role: .experiment, accounts: [self.healthy("codex-1")], current: key("codex-1"), now: Fixtures.now))
        let document = RecommendationDocument(machine: Fixtures.mini, outcome: outcome)
        #expect(document.recommendedNext.action == .stay)
        #expect(!document.exhausted)
        #expect(document.modelHint == .best)
    }

    @Test
    func `healthy JSON includes false and omits exhausted reason and round trips`() throws {
        let document = self.document(accounts: [self.healthy("codex-1")])
        let object = try self.object(document)
        #expect(object["exhausted"] as? Bool == false)
        #expect(object["exhaustedReason"] == nil)
        #expect(object["modelHint"] as? String == "best")
        let data = try AgentBarJSON.encoder().encode(document)
        #expect(try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: data) == document)
    }

    @Test
    func `old JSON defaults exhaustion to false`() throws {
        var object = try self.object(self.document(accounts: [self.healthy("codex-1")]))
        for field in ["exhausted", "exhaustedReason", "modelHint"] {
            object.removeValue(forKey: field)
        }
        let document = try AgentBarJSON.decoder().decode(
            RecommendationDocument.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!document.exhausted)
        #expect(document.exhaustedReason == nil)
        #expect(document.modelHint == nil)
    }

    private func healthy(_ account: String) -> AccountUsageView {
        Fixtures.view(account, windows: [Fixtures.sample(account == "grok-1" ? .credits : .session, 80)])
    }

    private func document(
        role: AgentRole = .executor, accounts: [AccountUsageView], policy: AccountPolicy = .default)
        -> RecommendationDocument
    {
        RecommendationDocument(machine: Fixtures.mini, outcome: Fixtures.policyEngine(policy: policy).recommend(
            PolicyInput(role: role, accounts: accounts, now: Fixtures.now)))
    }

    private func object(_ document: RecommendationDocument) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(document)) as? [String: Any])
    }
}

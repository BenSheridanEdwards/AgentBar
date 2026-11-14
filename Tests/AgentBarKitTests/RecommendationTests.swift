import Foundation
import Testing
@testable import AgentBarKit

struct RecommendationTests {
    @Test
    func `moving off a cooled-down account names the cooldown end`() {
        let input = PolicyInput(
            accounts: [
                Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 60)]),
                Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 80)]),
            ],
            latches: [key("codex-1"): FloorLatchTests.latch],
            current: key("codex-1"),
            now: Fixtures.now)
        let result = self.engine().recommend(input).recommendation
        #expect(result.detail == "Codex 1 is on cooldown until 16:40; switch to Codex 2")
    }

    enum EdgeCase: CaseIterable, Sendable {
        case currentBest, preferredRecovered, unknownCurrent, staleCurrent, expiredCurrent, claimedCurrent
        case offChain, offChainOnlyEligible, noKnownReset, defaultRole, emptyInventory, hysteresis
    }

    struct Expected {
        var action: RecommendationAction = .switchAccount
        var target: String? = "codex-2"
        var urgency: Urgency = .atNextBoundary
        var reason: ReasonCode = .currentUnavailable
        var waitUntil: Date?
        var warnings: [PolicyWarning] = []
    }

    @Test(arguments: EdgeCase.allCases)
    func `recommendation edge cases follow eligibility and preference`(_ test: EdgeCase) throws {
        var input = PolicyInput(
            role: .executor, accounts: Fixtures.workedInventory, current: key("codex-1"), now: Fixtures.now)
        var expected = Expected()
        switch test {
        case .currentBest:
            input.current = key("codex-2")
            expected.action = .stay
            expected.urgency = .none
            expected.reason = .currentPreferred
        case .preferredRecovered:
            input.accounts = self.replacing(self.healthy("codex-1"))
            input.current = key("codex-2")
            expected.target = "codex-1"
            expected.reason = .chainPreferred
        case .unknownCurrent:
            input.current = key("unknown")
            expected.urgency = .now
            expected.reason = .chainPreferred
            expected.warnings = [PolicyWarning(rawValue: "unknown-current")]
        case .staleCurrent:
            expected.reason = .chainPreferred
            input.accounts = self.replacing(Fixtures.view(
                "codex-1",
                windows: [Fixtures.sample(.session, 60)],
                measuredAt: Fixtures.now.addingTimeInterval(-601)))
        case .expiredCurrent:
            input.accounts = self.replacing(Fixtures.view(
                "codex-1", credentialState: .expired, windows: [Fixtures.sample(.session, 60)]))
            expected.urgency = .now
        case .claimedCurrent:
            input.accounts = self.replacing(self.healthy("codex-1"))
            input.claims = ClaimSnapshot(counts: [key("codex-1"): 2], heldByCaller: [])
            expected.action = .stay
            expected.target = "codex-1"
            expected.urgency = .none
            expected.reason = .currentPreferred
        case .offChain:
            input.accounts = self.replacing(self.healthy("claude-1"), in: self.replacing(self.healthy("codex-1")))
            input.current = key("claude-1")
            expected.action = .switchProvider
            expected.target = "codex-1"
        case .offChainOnlyEligible:
            input.accounts = [
                self.healthy("claude-1"),
                Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 25)]),
                Fixtures.view("opencodego", windows: [Fixtures.sample(.weekly, 0)]),
            ]
            input.current = key("claude-1")
            expected.action = .stay
            expected.target = "claude-1"
            expected.urgency = .none
            expected.reason = .currentPreferred
            expected.waitUntil = utc("2026-10-23T16:40:00Z")
        case .noKnownReset:
            input.current = nil
            input.accounts = [Fixtures.view("codex-1", windows: [
                WindowSample(kind: .session, usedPercent: 75, resetsAt: nil, windowMinutes: nil),
            ])]
            expected = Expected(action: .wait, target: nil, urgency: .now, reason: .allExhausted)
        case .defaultRole:
            input.role = nil
            expected.urgency = .now
            expected.reason = .currentAtFloor
        case .emptyInventory:
            input.current = nil
            input.accounts = []
            expected = Expected(action: .wait, target: nil, urgency: .now, reason: .allExhausted)
        case .hysteresis:
            input.accounts = self.replacing(Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 28)]))
            input.current = key("codex-2")
            input.latches = [key("codex-1"): FloorLatch(
                accountKey: key("codex-1"),
                window: .session,
                releaseAt: utc("2026-10-23T16:40:00Z"),
                latchedAt: Fixtures.now.addingTimeInterval(-30))]
            expected.action = .stay
            expected.urgency = .none
            expected.reason = .currentPreferred
        }
        let policy = Fixtures.workedPolicy
        let outcome = self.engine(policy: policy).recommend(input)
        let recommendation = outcome.recommendation
        #expect(recommendation.action == expected.action)
        #expect(recommendation.accountKey == expected.target.map(key))
        #expect(recommendation.urgency == expected.urgency)
        #expect(recommendation.reason == expected.reason)
        #expect(recommendation.waitUntil == expected.waitUntil)
        #expect(recommendation.handoffRequired == (expected.action == .switchProvider))
        #expect(outcome.target?.accountKey == recommendation.accountKey)
        #expect(outcome.warnings == expected.warnings)
        #expect(outcome.evaluation.role == .executor)
        #expect(outcome.evaluation.roleDefaulted == (test == .defaultRole))
        if let expectedTarget = expected.target {
            let target = try #require(outcome.evaluation.evaluation(for: key(expectedTarget)))
            #expect(recommendation.preferenceRank == target.preferenceRank)
            #expect(recommendation.provider == target.provider)
        }
        #expect(self.engine(policy: policy).recommend(input).recommendation == recommendation)
    }

    @Test
    func `exhaustion takes priority over the floor when choosing an immediate move`() {
        let input = PolicyInput(
            accounts: self.replacing(Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 0)])),
            current: key("codex-1"),
            now: Fixtures.now)
        let result = self.engine().recommend(input).recommendation
        #expect(result.accountKey == key("codex-2"))
        #expect(result.urgency == .now)
        #expect(result.reason == .currentExhausted)
    }

    @Test
    func `wait targets the lowest rank on an equal earliest reset`() {
        let inventory = [
            Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 20)]),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 20)]),
        ]
        let result = self.engine().recommend(PolicyInput(accounts: inventory, now: Fixtures.now)).recommendation
        #expect(result.action == .wait)
        #expect(result.accountKey == key("codex-1"))
        #expect(result.preferenceRank == 1)
        #expect(result.waitUntil == utc("2026-10-23T16:40:00Z"))
        #expect(!result.handoffRequired)
    }

    @Test
    func `wait detail names the window whose reset makes the account eligible`() {
        let reset = Fixtures.now.addingTimeInterval(3 * 24 * 60 * 60)
        let inventory = [Fixtures.view("codex-1", windows: [
            Fixtures.sample(.monthly, 0, resetsAt: reset),
            Fixtures.sample(.session, 10),
            Fixtures.sample(.weekly, 20, resetsAt: reset),
        ])]
        let result = self.engine().recommend(PolicyInput(accounts: inventory, now: Fixtures.now)).recommendation
        #expect(result.waitUntil == reset)
        #expect(result.detail == "Wait until 2026-10-26 14:02 (Codex 1 weekly resets)")
    }

    @Test
    func `fallback without a current account compares against the primary provider`() {
        let result = self.engine().recommend(PolicyInput(
            role: .planner, accounts: Fixtures.workedInventory, now: Fixtures.now)).recommendation
        #expect(result.action == .switchProvider)
        #expect(result.accountKey == key("opencodego"))
        #expect(result.handoffRequired)
        #expect(result.urgency == .now)
        #expect(result.reason == .fallback(.planner))
    }

    @Test
    func `staying in a fallback keeps the primary reset informational`() {
        let result = self.engine().recommend(PolicyInput(
            role: .planner,
            accounts: Fixtures.workedInventory,
            current: key("opencodego"),
            now: Fixtures.now)).recommendation
        #expect(result.action == .stay)
        #expect(result.reason == .fallback(.planner))
        #expect(result.waitUntil == utc("2026-10-23T16:40:00Z"))
        #expect(result.detail == "Stay on OpenCode Go")
    }

    @Test(arguments: [8.0, 0.0])
    func `outcome deduplicates warnings shared by current and target`(_ remaining: Double) {
        let result = self.engine().recommend(PolicyInput(
            accounts: [Fixtures.view("opencodego", windows: [Fixtures.sample(.session, remaining)])],
            current: key("opencodego"),
            now: Fixtures.now))
        let expected: [PolicyWarning] = remaining == 0
            ? [.low(.opencodego), .exhausted(.opencodego)] : [.low(.opencodego)]
        #expect(result.warnings == expected)
        #expect(result.recommendation.action == (remaining == 0 ? .wait : .stay))
    }

    static let timeCases: [(Double, String)] = [
        (158.0 * 60, "16:40"),
        (24.0 * 60 * 60 - 1, "14:01"),
        (24.0 * 60 * 60, "2026-10-24 14:02"),
        (3.0 * 24 * 60 * 60, "2026-10-26 14:02"),
    ]

    @Test(arguments: Self.timeCases)
    func `detail uses time within a day and date for later resets`(_ seconds: Double, _ expected: String) throws {
        let formatter = try RecommendationDetail(now: Fixtures.now, timeZone: #require(TimeZone(secondsFromGMT: 0)))
        #expect(formatter.time(Fixtures.now.addingTimeInterval(seconds)) == expected)
    }

    @Test
    func `detail uses the injected time zone`() throws {
        let formatter = try RecommendationDetail(now: Fixtures.now, timeZone: #require(TimeZone(secondsFromGMT: 3600)))
        #expect(formatter.time(utc("2026-10-23T16:40:00Z")) == "17:40")
        #expect(formatter.wait(until: nil, target: nil) == "No reset time known")
    }

    @Test
    func `recommendation encodes wire strings and explicit nullable fields`() throws {
        let result = self.engine().recommend(PolicyInput(accounts: [], now: Fixtures.now)).recommendation
        let data = try AgentBarJSON.encoder().encode(result)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["provider", "accountKey", "preferenceRank", "waitUntil"] {
            #expect(object[field] is NSNull)
        }
        #expect(object["action"] as? String == "wait")
        #expect(object["reason"] as? String == "all-exhausted")
        #expect(try AgentBarJSON.decoder().decode(Recommendation.self, from: data) == result)
        #expect(try AgentBarJSON.encoder().encode(result) == data)
        #expect(try AgentBarJSON.decoder().decode(ReasonCode.self, from: Data("\"future-reason\"".utf8))
            == ReasonCode("future-reason"))
    }

    @Test
    func `chain entry encodes an unknown binding value as null`() throws {
        let entry = ChainEntry(
            rank: 1,
            accountKey: key("opencodego"),
            provider: .opencodego,
            tier: .opencodego,
            allowedNow: true,
            remainingPercentBinding: nil)
        let data = try AgentBarJSON.encoder().encode(entry)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["remainingPercentBinding"] is NSNull)
        #expect(try AgentBarJSON.decoder().decode(ChainEntry.self, from: data) == entry)
    }

    private func engine(policy: AccountPolicy = Fixtures.workedPolicy) -> AccountPolicyEngine {
        AccountPolicyEngine(policy: policy, options: .init(timeZone: TimeZone(secondsFromGMT: 0)!))
    }

    private func healthy(_ account: String) -> AccountUsageView {
        Fixtures.view(account, windows: [Fixtures.sample(.session, 60)])
    }

    private func replacing(
        _ view: AccountUsageView,
        in inventory: [AccountUsageView] = Fixtures.workedInventory) -> [AccountUsageView]
    {
        inventory.map { $0.accountKey == view.accountKey ? view : $0 }
    }
}

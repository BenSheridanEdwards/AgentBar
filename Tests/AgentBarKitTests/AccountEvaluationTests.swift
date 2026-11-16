import AgentBarKit
import Foundation
import Testing

struct AccountEvaluationTests {
    @Test
    func `a cooled-down account reports its window reset as eligibleAt`() {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 60)])
        let latch = FloorLatchTests.latch
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let latches = engine.updatedLatches(previous: [key("codex-1"): latch], accounts: [view], now: Fixtures.now)
        let result = engine.evaluate(PolicyInput(accounts: [view], latches: latches, now: Fixtures.now)).accounts[0]
        #expect(result.reason == .hysteresis)
        #expect(result.eligibleAt == latch.releaseAt)
    }

    struct Scenario: Sendable {
        let name: String
        var account = "codex-1"
        var excludedProviders: [AccountProvider] = []
        var remaining: Double? = 40
        var confidence: UsageConfidence? = .exact
        var age: TimeInterval? = 0
        var credential: CredentialState = .ok
        var claims = 0
        var callerHoldsClaim = false
        var floor: FloorSetting?
        var unrestricted: Bool?
        var warnPercent: Double?
        var latched = false
        var reason: IneligibilityReason?
        var known = true
        var atFloor = false
        var exhausted = false
        var fresh = true
        var warnings: [String] = []
    }

    static let scenarios: [Scenario] = [
        Scenario(name: "E1 above floor"),
        Scenario(name: "E2 at floor", remaining: 25, reason: .atFloor, atFloor: true),
        Scenario(name: "E3 just above floor", remaining: 25.01),
        Scenario(name: "E4 exhausted", remaining: 0, reason: .exhausted, atFloor: true, exhausted: true),
        Scenario(name: "E5 stale", age: 601, known: false, fresh: false, warnings: ["usage-unknown"]),
        Scenario(name: "E6 freshness boundary", age: 600),
        Scenario(
            name: "E7 estimated floored",
            remaining: 80,
            confidence: .estimated,
            known: false,
            warnings: ["usage-unknown"]),
        Scenario(name: "E8 estimated OpenCode", account: "opencodego", remaining: 50, confidence: .estimated),
        Scenario(
            name: "E9 estimated OpenCode empty",
            account: "opencodego",
            remaining: 0,
            confidence: .estimated,
            reason: .exhausted,
            exhausted: true,
            warnings: ["opencodego-low", "opencodego-exhausted"]),
        Scenario(
            name: "E10 OpenCode unknown",
            account: "opencodego",
            remaining: nil,
            known: false,
            warnings: ["usage-unknown"]),
        Scenario(name: "E11 OpenCode low", account: "opencodego", remaining: 8, warnings: ["opencodego-low"]),
        Scenario(
            name: "E12 OpenCode soft floor",
            account: "opencodego",
            remaining: 9,
            floor: .percent(10),
            reason: .atFloor,
            atFloor: true,
            warnings: ["opencodego-low"]),
        Scenario(name: "E13 expired floored", credential: .expired, reason: .credential),
        Scenario(name: "E13 expired OpenCode", account: "opencodego", credential: .expired, reason: .credential),
        Scenario(name: "E14 OpenCode credentials unknown", account: "opencodego", credential: .unknown),
        Scenario(name: "E15 peer claims do not limit accounts", claims: 2),
        Scenario(name: "E15 caller claim subtracted", claims: 2, callerHoldsClaim: true),
        Scenario(name: "E15 OpenCode ignores claims", account: "opencodego", claims: 5),
        Scenario(name: "E18 hysteresis", remaining: 28, latched: true, reason: .hysteresis),
        Scenario(name: "E18b cooldown at 60", remaining: 60, latched: true, reason: .hysteresis),
        Scenario(
            name: "a stale reading at the floor is not at the floor and does not block",
            remaining: 10,
            age: 601,
            known: false,
            fresh: false,
            warnings: ["usage-unknown"]),
        Scenario(name: "E19 zero floor positive remaining", remaining: 0.5, floor: .percent(0)),
        Scenario(
            name: "E19 zero floor exhausted",
            remaining: 0,
            floor: .percent(0),
            reason: .exhausted,
            atFloor: true,
            exhausted: true),
        Scenario(
            name: "E20 explicitly excluded Grok remains excluded when unrestricted",
            account: "grok-1",
            excludedProviders: [.grok],
            remaining: 0.5,
            floor: FloorSetting.none,
            unrestricted: true,
            reason: .excludedProvider),
        Scenario(name: "E21 warning configurable", remaining: 28, warnPercent: 30, warnings: ["codex-low"]),
        Scenario(
            name: "configured Codex warning includes exhaustion",
            remaining: 0,
            warnPercent: 30,
            reason: .exhausted,
            atFloor: true,
            exhausted: true,
            warnings: ["codex-low", "codex-exhausted"]),
        Scenario(name: "missing measurement", age: nil, known: false, fresh: false, warnings: ["usage-unknown"]),
        Scenario(name: "future measurement fresh", age: -1),
        Scenario(
            name: "unknown confidence with known percentage",
            confidence: .unknown,
            known: false,
            warnings: ["usage-unknown"]),
        Scenario(name: "percent only confidence", confidence: .percentOnly),
        Scenario(name: "no confidence supplied", confidence: nil),
        Scenario(name: "floored credentials unknown", credential: .unknown, reason: .credential),
        Scenario(name: "floored needs reauth", credential: .needsReauth, reason: .credential),
        Scenario(name: "OpenCode needs reauth", account: "opencodego", credential: .needsReauth, reason: .credential),
        Scenario(
            name: "OpenCode stale zero becomes unknown",
            account: "opencodego",
            remaining: 0,
            age: 601,
            known: false,
            fresh: false,
            warnings: ["usage-unknown"]),
        Scenario(name: "warning equality included", account: "opencodego", remaining: 10, warnings: ["opencodego-low"]),
        Scenario(name: "no warning above threshold", account: "opencodego", remaining: 10.01),
    ]

    @Test(arguments: Self.scenarios)
    func `evaluation applies floors freshness credentials claims and warnings`(_ scenario: Scenario) throws {
        let account = key(scenario.account)
        let kind: QuotaWindowKind = scenario.account == "grok-1" ? .credits : .session
        let view = Fixtures.view(
            scenario.account,
            credentialState: scenario.credential,
            windows: scenario.remaining.map { [Fixtures.sample(kind, $0)] } ?? [],
            dataConfidence: scenario.confidence,
            measuredAt: scenario.age.map { Fixtures.now.addingTimeInterval(-$0) })
        var policy = Fixtures.workedPolicy
        policy.excludedProviders = scenario.excludedProviders
        var providerPolicy = policy.providerPolicy(view.provider)
        if let floor = scenario.floor { providerPolicy.floor = floor }
        if let unrestricted = scenario.unrestricted { providerPolicy.unrestricted = unrestricted }
        if let warnPercent = scenario.warnPercent { providerPolicy.warnPercent = warnPercent }
        policy.providers[view.provider] = providerPolicy
        let releaseAt = utc("2026-10-23T16:40:00Z")
        let latch = FloorLatch(accountKey: account, window: kind, releaseAt: releaseAt, latchedAt: Fixtures.now)
        let input = PolicyInput(
            accounts: [view],
            claims: ClaimSnapshot(
                counts: [account: scenario.claims],
                heldByCaller: scenario.callerHoldsClaim ? [account] : []),
            latches: scenario.latched ? [account: latch] : [:],
            now: Fixtures.now)
        let evaluation = try #require(AccountPolicyEngine(policy: policy).evaluate(input).evaluation(for: account))
        #expect(evaluation.reason == scenario.reason, "\(scenario.name)")
        #expect(evaluation.allowedNow == (scenario.reason == nil), "\(scenario.name)")
        #expect(evaluation.isEligible == (scenario.reason == nil), "\(scenario.name)")
        #expect(evaluation.atOrBelowFloor == scenario.atFloor, "\(scenario.name)")
        #expect(evaluation.exhausted == scenario.exhausted, "\(scenario.name)")
        #expect(evaluation.usageFresh == scenario.fresh, "\(scenario.name)")
        #expect(evaluation.claims == scenario.claims, "\(scenario.name)")
        if scenario.known, let remaining = scenario.remaining {
            #expect(try abs(#require(evaluation.remainingPercentBinding) - remaining) < 0.000001, "\(scenario.name)")
        } else {
            #expect(evaluation.remainingPercentBinding == nil, "\(scenario.name)")
        }
        #expect(Set(evaluation.warnings.map(\.rawValue)) == Set(scenario.warnings), "\(scenario.name)")
        #expect(evaluation.unrestricted == providerPolicy.unrestricted)
        #expect(evaluation.requiresApproval == providerPolicy.requiresApproval)
        #expect(evaluation.floorPercent == policy.floorPercent(for: view.provider))
        if scenario.latched { #expect(evaluation.eligibleAt == releaseAt) }
    }

    @Test(arguments: [CredentialState.expired, .needsReauth, .unknown])
    func `credential failure precedes usage floor latch and claim failures`(_ state: CredentialState) throws {
        let account = key("codex-1")
        let view = Fixtures.view("codex-1", credentialState: state, windows: [Fixtures.sample(.session, 0)])
        let latch = FloorLatch(accountKey: account, window: .session, releaseAt: nil, latchedAt: Fixtures.now)
        let policy = Fixtures.workedPolicy
        let result = AccountPolicyEngine(policy: policy).evaluate(PolicyInput(
            accounts: [view],
            claims: ClaimSnapshot(counts: [account: 9]),
            latches: [account: latch],
            now: Fixtures.now))
        #expect(try #require(result.evaluation(for: account)).reason == .credential)
    }

    @Test(arguments: [false, true])
    func `eligible time waits for every blocking window and requires every reset`(_ missingReset: Bool) throws {
        let sessionReset = Fixtures.now.addingTimeInterval(3600)
        let weeklyReset = Fixtures.now.addingTimeInterval(3 * 86400)
        let view = Fixtures.view("codex-1", windows: [
            WindowSample(
                kind: .session,
                usedPercent: 78,
                resetsAt: missingReset ? nil : sessionReset,
                windowMinutes: 300),
            Fixtures.sample(.weekly, 20, resetsAt: weeklyReset),
            Fixtures.sample(.monthly, 0, resetsAt: weeklyReset.addingTimeInterval(86400)),
        ])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).evaluate(PolicyInput(
            accounts: [view],
            now: Fixtures.now))
        #expect(try #require(result.evaluation(for: key("codex-1"))).eligibleAt == (missingReset ? nil : weeklyReset))
    }

    @Test
    func `exhausted unrestricted account waits for latest zero window only`() throws {
        let sessionReset = Fixtures.now.addingTimeInterval(3600)
        let weeklyReset = Fixtures.now.addingTimeInterval(3 * 86400)
        let view = Fixtures.view("opencodego", windows: [
            Fixtures.sample(.session, 0, resetsAt: sessionReset),
            Fixtures.sample(.weekly, 0, resetsAt: weeklyReset),
            Fixtures.sample(.monthly, 1),
        ])
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).evaluate(PolicyInput(
            accounts: [view],
            now: Fixtures.now))
        #expect(try #require(result.evaluation(for: key("opencodego"))).eligibleAt == weeklyReset)
    }

    @Test
    func `unrestricted approval metadata and off chain position do not block eligibility`() throws {
        var policy = Fixtures.workedPolicy
        policy.providers[.opencodego]?.requiresApproval = true
        policy.roles[.planner]?.onExhausted = .wait
        let view = Fixtures.view("opencodego", windows: [])
        let result = AccountPolicyEngine(policy: policy).evaluate(PolicyInput(
            role: .planner,
            accounts: [view],
            claims: ClaimSnapshot(counts: [key("opencodego"): 99]),
            now: Fixtures.now))
        let evaluation = try #require(result.evaluation(for: key("opencodego")))
        #expect(evaluation.allowedNow)
        #expect(evaluation.requiresApproval)
        #expect(evaluation.preferenceRank == nil)
    }

    struct SelectorScenario: Sendable {
        let remaining1: Double?
        let remaining2: Double?
        let expectedOrder: [String]
    }

    @Test(arguments: [
        SelectorScenario(remaining1: 30, remaining2: 70, expectedOrder: ["grok-2", "grok-1"]),
        SelectorScenario(remaining1: 70, remaining2: 70, expectedOrder: ["grok-1", "grok-2"]),
        SelectorScenario(remaining1: nil, remaining2: 70, expectedOrder: ["grok-2", "grok-1"]),
        SelectorScenario(remaining1: 70, remaining2: nil, expectedOrder: ["grok-1", "grok-2"]),
        SelectorScenario(remaining1: nil, remaining2: nil, expectedOrder: ["grok-1", "grok-2"]),
    ])
    func `provider selectors order known remaining descending then key ascending`(_ scenario: SelectorScenario) {
        let views = [
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80)]),
            Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 80)]),
            Self.grokView("grok-2", remaining: scenario.remaining2),
            Self.grokView("grok-1", remaining: scenario.remaining1),
            Fixtures.view("opencodego", windows: []),
        ]
        var policy = Fixtures.workedPolicy
        policy.roles[.executor]?.chain = .links([
            .account(key("codex-1")), .account(key("codex-2")),
            .allAccounts(of: .grok), .account(key("opencodego")),
        ])
        let result = AccountPolicyEngine(policy: policy).evaluate(PolicyInput(accounts: views, now: Fixtures.now))
        #expect(result.accounts.compactMap(\.accountKey) == views.compactMap(\.accountKey))
        #expect(result.chain.map(\.accountKey) == (["codex-1", "codex-2"] + scenario.expectedOrder + ["opencodego"])
            .map { key($0) })
        #expect(result.chain.map(\.rank) == [1, 2, 3, 4, 5])
        for entry in result.chain {
            #expect(result.evaluation(for: entry.accountKey)?.preferenceRank == entry.rank)
            #expect(result.evaluation(for: entry.accountKey)?.allowedNow == entry.allowedNow)
            #expect(result.evaluation(for: entry.accountKey)?.remainingPercentBinding == entry.remainingPercentBinding)
        }
    }

    @Test
    func `duplicates across links and fallback retain their first rank`() {
        var policy = Fixtures.workedPolicy
        policy.roles[.executor] = RolePolicy(
            chain: .links([.account(key("grok-1")), .allAccounts(of: .grok), .account(key("grok-2"))]),
            onExhausted: .fallback,
            fallbackChain: .some(.links([.account(key("grok-1")), .account(key("codex-1"))])))
        let views = [
            Self.grokView("grok-1", remaining: 30), Self.grokView("grok-2", remaining: 70),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80)]),
        ]
        let result = AccountPolicyEngine(policy: policy).evaluate(PolicyInput(accounts: views, now: Fixtures.now))
        #expect(result.chain.map(\.accountKey) == [key("grok-1"), key("grok-2"), key("codex-1")])
        #expect(result.chain.map(\.rank) == [1, 2, 3])
        #expect(result.primaryCount == 2)
    }

    @Test
    func `missing mapped keys close ranks and unmapped rows stay off chain`() {
        let unnamed = AccountUsageView(
            ref: AccountRef(provider: .grok, source: .grokManaged, opaqueID: "unmapped"),
            accountKey: nil,
            label: "Grok 3",
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.credits, 100))],
            measuredAt: Fixtures.now)
        let views = [Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 80)]), unnamed]
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).evaluate(PolicyInput(
            accounts: views,
            now: Fixtures.now))
        #expect(result.chain.map(\.accountKey) == [key("codex-2")])
        #expect(result.chain.map(\.rank) == [1])
        #expect(result.accounts[1].preferenceRank == nil)
        #expect(!result.accounts[1].allowedNow)
        #expect(result.accounts[1].reason == .excludedProvider)
    }

    @Test(arguments: [false, true])
    func `wait fallback ranks exist only when reachable through a wait limit`(_ hasLimit: Bool) {
        var policy = Fixtures.workedPolicy
        policy.roles[.planner]?.onExhausted = .wait
        policy.roles[.planner]?.maxWaitMinutes = .some(hasLimit ? 60 : nil)
        let result = AccountPolicyEngine(policy: policy).evaluate(PolicyInput(
            role: .planner, accounts: Fixtures.workedInventory, now: Fixtures.now))
        #expect(result.primaryCount == 2)
        #expect(result.chain.count == (hasLimit ? 3 : 2))
        #expect(result.evaluation(for: key("opencodego"))?.preferenceRank == (hasLimit ? 3 : nil))
    }

    @Test(arguments: [60.0, 601.0])
    func `Claude retry pauses collection without invalidating recent quota for routing`(age: TimeInterval) throws {
        let original = Fixtures.view(
            "claude-1",
            windows: [Fixtures.sample(.session, 80)],
            measuredAt: Fixtures.now.addingTimeInterval(-age))
        var json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(original)) as? [String: Any])
        json["usageRetryAt"] = "2026-10-23T14:51:35Z"
        let view = try AgentBarJSON.decoder().decode(
            AccountUsageView.self, from: JSONSerialization.data(withJSONObject: json))
        let engine = AccountPolicyEngine(policy: Fixtures.workedPolicy)
        let result = engine.evaluate(PolicyInput(accounts: [view], now: Fixtures.now))
        let evaluation = try #require(result.evaluation(for: key("claude-1")))
        #expect(evaluation.allowedNow)
        #expect(evaluation.reason == nil)
        #expect(evaluation.warnings.contains(.usageUnknown) == (age > 600))
        #expect(evaluation.remainingPercentBinding == (age <= 600 ? 80 : nil))
        #expect(view.usageRetryAt == utc("2026-10-23T14:51:35Z"))
        let latch = FloorLatch(
            accountKey: key("claude-1"),
            window: .session,
            releaseAt: view.window(.session)?.resetsAt,
            latchedAt: Fixtures.now.addingTimeInterval(-120))
        let updated = engine.updatedLatches(
            previous: [key("claude-1"): latch], accounts: [view], now: Fixtures.now)
        #expect(updated[key("claude-1")] == latch)
    }

    @Test func `unrestricted unknown usage ignores retry pauses`() {
        let view = AccountUsageView(
            ref: .init(provider: .opencodego, source: .opencodegoAmbient, opaqueID: "default"),
            accountKey: key("opencodego"),
            label: "OpenCode",
            credentialState: .ok,
            usageRetryAt: Fixtures.now.addingTimeInterval(60))
        let result = AccountPolicyEngine(policy: Fixtures.workedPolicy).evaluate(
            .init(accounts: [view], now: Fixtures.now)).accounts[0]
        #expect(result.allowedNow)
    }

    private static func grokView(_ account: String, remaining: Double?) -> AccountUsageView {
        AccountUsageView(
            ref: AccountRef(provider: .grok, source: .grokManaged, opaqueID: account),
            accountKey: key(account),
            label: account,
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.credits, remaining))],
            dataConfidence: .exact,
            measuredAt: Fixtures.now)
    }
}

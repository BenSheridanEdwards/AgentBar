import AgentBarKit
import Foundation
import Testing

struct CreditsExhaustionTests {
    @Test
    func `reusing account key clears prior login balance and spending cooldown`() {
        let engine = AccountPolicyEngine(policy: .default)
        let ref = Fixtures.observation("codex-1").ref
        func view(_ ref: AccountRef, balance: Double?, at date: Date) -> AccountUsageView {
            AccountUsageView(
                ref: ref,
                accountKey: key("codex-1"),
                label: "fixture",
                canSwitchTo: true,
                credentialState: .ok,
                windows: [AccountWindowView(sample: Fixtures.sample(.session, 80, resetsAt: Self.reset))],
                credits: AccountCredits(balance: balance),
                dataConfidence: .exact,
                measuredAt: date)
        }
        let baseline = engine.updatedPolicyState(
            previous: AccountPolicyState(), accounts: [view(ref, balance: 100, at: Fixtures.now)], now: Fixtures.now)
        let next = Fixtures.now.addingTimeInterval(1)
        let spent = engine.updatedPolicyState(
            previous: baseline, accounts: [view(ref, balance: 90, at: next)], now: next)
        #expect(spent.latches[key("codex-1")]?.spendingCredits == true)
        let replacement = AccountRef(provider: .codex, source: .codexManaged, opaqueID: "different-login")
        let later = next.addingTimeInterval(1)
        let cleared = engine.updatedPolicyState(
            previous: spent, accounts: [view(replacement, balance: nil, at: later)], now: later)
        #expect(cleared.creditBalances[key("codex-1")] == nil)
        #expect(cleared.latches[key("codex-1")] == nil)
        let fresh = later.addingTimeInterval(1)
        let rebased = engine.updatedPolicyState(
            previous: cleared, accounts: [view(replacement, balance: 10, at: fresh)], now: fresh)
        #expect(rebased.creditBalances[key("codex-1")]?.balance == 10)
        #expect(rebased.latches[key("codex-1")] == nil)
    }

    @Test
    func `reusing account key clears prior login floor cooldown without a balance`() {
        let engine = AccountPolicyEngine(policy: .default)
        let empty = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 0, resetsAt: Self.reset)])
        let latched = engine.updatedPolicyState(previous: AccountPolicyState(), accounts: [empty], now: Fixtures.now)
        #expect(latched.latches[key("codex-1")] != nil)
        let replacement = AccountUsageView(
            ref: AccountRef(provider: .codex, source: .codexManaged, opaqueID: "different-login"),
            accountKey: key("codex-1"),
            label: "replacement",
            canSwitchTo: true,
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.session, 80, resetsAt: Self.reset))],
            dataConfidence: .exact,
            measuredAt: Fixtures.now)
        let updated = engine.updatedPolicyState(previous: latched, accounts: [replacement], now: Fixtures.now)
        #expect(updated.latches[key("codex-1")] == nil)
        #expect(engine.evaluate(PolicyInput(
            accounts: [replacement], latches: updated.latches, now: Fixtures.now)).accounts.first?.isEligible == true)
    }

    @Test
    func `credit spending exhausts Codex even without a percentage floor`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.providers[.codex] = ProviderPolicy(floor: .none, unrestricted: true)
        let usage = StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(config: config, usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(row.floorPercent == nil)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
        #expect(row.reason?.rawValue == "credits")
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.reason?.rawValue == "credits")
    }

    @Test
    func `explicit provider plan limit exhausts quota and holds cooldown`() async throws {
        let usage = StubUsageSource([Self.observation(balance: nil, planLimitReached: true)])
        let fixture = ServiceFixture(usage: usage)
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
        #expect(row.eligibleAt == Self.reset)
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: nil, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == false)
    }

    @Test
    func `persisted credit cooldown makes healthy quota exhausted in pure policy`() throws {
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Self.reset,
            latchedAt: Fixtures.now,
            spendingCredits: true)
        let engine = AccountPolicyEngine(policy: .default)
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80, resetsAt: Self.reset)])
        let row = try #require(engine.evaluate(PolicyInput(
            accounts: [view], latches: [key("codex-1"): latch], now: Fixtures.now)).accounts.first)
        #expect(!row.isEligible)
        #expect(row.exhausted)
        #expect(row.reason?.rawValue == "credits")
        #expect(row.eligibleAt == Self.reset)
        #expect(engine.updatedLatches(previous: [key("codex-1"): latch], accounts: [view], now: Self.reset).isEmpty)
    }

    @Test
    func `falling credits exhaust healthy quota and remain latched until reset`() async throws {
        let usage = StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        let spent = try #require(try await fixture.service.usage().accounts.first)
        #expect(!spent.allowedNow)
        #expect(spent.exhausted)
        #expect(spent.reason?.rawValue == "credits")
        #expect(spent.eligibleAt == Self.reset)
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.reason?.rawValue == "credits")
        fixture.clock.set(Self.reset)
        await usage.replace([Self.observation(
            balance: 80, measuredAt: Self.reset, resetsAt: Self.reset.addingTimeInterval(18000))])
        let reset = try #require(try await fixture.service.usage().accounts.first)
        #expect(reset.allowedNow)
        #expect(!reset.exhausted)
    }

    @Test(arguments: [100.0, 110.0, nil] as [Double?])
    func `available unchanged increasing or unknown credits do not exhaust quota`(_ balance: Double?) async throws {
        let usage = StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: balance, measuredAt: fixture.clock.now())])
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(row.allowedNow)
        #expect(!row.exhausted)
        #expect(row.reason == nil)
    }

    @Test(arguments: [0.0, 100.0])
    func `fully used plan exhausts with or without credits`(_ balance: Double) async throws {
        let fixture = ServiceFixture(usage: StubUsageSource([Self.observation(balance: balance, remaining: 0)]))
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
    }

    @Test
    func `older and stale balance observations cannot invent spending`() async throws {
        let usage = StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        await usage.replace([Self.observation(balance: 80, measuredAt: Fixtures.now.addingTimeInterval(-1))])
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 100, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
        fixture.clock.advance(by: 1000)
        await usage.replace([Self.observation(balance: 70, measuredAt: Fixtures.now)])
        _ = try await fixture.service.usage()
        await usage.replace([Self.observation(balance: 100, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
    }

    @Test
    func `recommend JSON includes credits reason and readable spending detail`() async throws {
        let usage = StubUsageSource([Self.observation(balance: 100), Fixtures.observation(
            "codex-2", windows: [Fixtures.sample(.session, 70)])])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now()), Fixtures.observation(
            "codex-2", windows: [Fixtures.sample(.session, 70)])])
        let document = try await fixture.service.recommend(current: key("codex-1"))
        #expect(document.recommendedNext.accountKey == key("codex-2"))
        #expect(document.recommendedNext.detail.contains("spending credits"))
        let json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(document))
            as? [String: Any])
        let chain = try #require(json["fallbackChain"] as? [[String: Any]])
        #expect(chain.first?["reason"] as? String == "credits")
    }

    static func observation(
        balance: Double?,
        planLimitReached: Bool? = nil,
        remaining: Double = 80,
        measuredAt: Date = Fixtures.now,
        resetsAt: Date = Self.reset) -> AccountUsageObservation
    {
        let base = Fixtures.observation(
            "codex-1", windows: [Fixtures.sample(.session, remaining, resetsAt: resetsAt)], measuredAt: measuredAt)
        return AccountUsageObservation(
            ref: base.ref,
            canSwitchTo: base.canSwitchTo,
            credentialState: base.credentialState,
            windows: base.windows,
            credits: AccountCredits(balance: balance, planLimitReached: planLimitReached),
            dataConfidence: base.dataConfidence,
            measuredAt: base.measuredAt,
            measuredBy: base.measuredBy)
    }

    static let reset = Fixtures.now.addingTimeInterval(3600)
}

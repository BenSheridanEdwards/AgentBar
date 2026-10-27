import AgentBarKit
import Foundation
import Testing

struct CreditsExhaustionTests {
    @Test
    func `credit spending exhausts Codex even without a percentage floor`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.providers[.codex] = ProviderPolicy(floor: .none, unrestricted: true)
        let usage = try StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(config: config, usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(row.floorPercent == nil)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
        #expect(row.reason?.rawValue == "credits")
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.reason?.rawValue == "credits")
    }

    @Test
    func `explicit provider plan limit exhausts quota and holds cooldown`() async throws {
        let usage = try StubUsageSource([Self.observation(balance: nil, planLimitReached: true)])
        let fixture = ServiceFixture(usage: usage)
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
        #expect(row.eligibleAt == Self.reset)
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: nil, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == false)
    }

    @Test
    func `persisted credit cooldown makes healthy quota exhausted in pure policy`() throws {
        let base = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Self.reset,
            latchedAt: Fixtures.now)
        var json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(base))
            as? [String: Any])
        json["spendingCredits"] = true
        let latch = try AgentBarJSON.decoder().decode(
            FloorLatch.self, from: JSONSerialization.data(withJSONObject: json))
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
        let usage = try StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        let spent = try #require(try await fixture.service.usage().accounts.first)
        #expect(!spent.allowedNow)
        #expect(spent.exhausted)
        #expect(spent.reason?.rawValue == "credits")
        #expect(spent.eligibleAt == Self.reset)
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.reason?.rawValue == "credits")
        fixture.clock.set(Self.reset)
        try await usage.replace([Self.observation(
            balance: 80, measuredAt: Self.reset, resetsAt: Self.reset.addingTimeInterval(18000))])
        let reset = try #require(try await fixture.service.usage().accounts.first)
        #expect(reset.allowedNow)
        #expect(!reset.exhausted)
    }

    @Test(arguments: [100.0, 110.0, nil] as [Double?])
    func `available unchanged increasing or unknown credits do not exhaust quota`(_ balance: Double?) async throws {
        let usage = try StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: balance, measuredAt: fixture.clock.now())])
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(row.allowedNow)
        #expect(!row.exhausted)
        #expect(row.reason == nil)
    }

    @Test(arguments: [0.0, 100.0])
    func `fully used plan exhausts with or without credits`(_ balance: Double) async throws {
        let fixture = try ServiceFixture(usage: StubUsageSource([Self.observation(balance: balance, remaining: 0)]))
        let row = try #require(try await fixture.service.usage().accounts.first)
        #expect(!row.allowedNow)
        #expect(row.exhausted)
    }

    @Test
    func `older and stale balance observations cannot invent spending`() async throws {
        let usage = try StubUsageSource([Self.observation(balance: 100)])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        try await usage.replace([Self.observation(balance: 80, measuredAt: Fixtures.now.addingTimeInterval(-1))])
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 100, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
        fixture.clock.advance(by: 1000)
        try await usage.replace([Self.observation(balance: 70, measuredAt: Fixtures.now)])
        _ = try await fixture.service.usage()
        try await usage.replace([Self.observation(balance: 100, measuredAt: fixture.clock.now())])
        #expect(try await fixture.service.usage().accounts.first?.allowedNow == true)
    }

    @Test
    func `recommend JSON includes credits reason and readable spending detail`() async throws {
        let usage = try StubUsageSource([Self.observation(balance: 100), Fixtures.observation(
            "codex-2", windows: [Fixtures.sample(.session, 70)])])
        let fixture = ServiceFixture(usage: usage)
        _ = try await fixture.service.usage()
        fixture.clock.advance(by: 1)
        try await usage.replace([Self.observation(balance: 90, measuredAt: fixture.clock.now()), Fixtures.observation(
            "codex-2", windows: [Fixtures.sample(.session, 70)])])
        let document = try await fixture.service.recommend(current: key("codex-1"))
        #expect(document.recommendedNext.accountKey == key("codex-2"))
        #expect(document.recommendedNext.detail.contains("spending credits"))
        let json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(document))
            as? [String: Any])
        let chain = try #require(json["fallbackChain"] as? [[String: Any]])
        #expect(chain.first?["reason"] as? String == "credits")
    }

    /// Inject the additive wire field so these behavioural tests run before the model gains it.
    static func observation(
        balance: Double?,
        planLimitReached: Bool? = nil,
        remaining: Double = 80,
        measuredAt: Date = Fixtures.now,
        resetsAt: Date = Self.reset) throws -> AccountUsageObservation
    {
        let base = Fixtures.observation(
            "codex-1", windows: [Fixtures.sample(.session, remaining, resetsAt: resetsAt)], measuredAt: measuredAt)
        var json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(base))
            as? [String: Any])
        var credits: [String: Any] = [:]
        if let balance { credits["balance"] = balance }
        if let planLimitReached { credits["planLimitReached"] = planLimitReached }
        if !credits.isEmpty { json["credits"] = credits }
        return try AgentBarJSON.decoder().decode(
            AccountUsageObservation.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static let reset = Fixtures.now.addingTimeInterval(3600)
}

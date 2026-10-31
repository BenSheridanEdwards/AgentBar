import AgentBarKit
import Foundation
import Testing

struct AccountAnnotationPolicyTests {
    struct Restriction: Sendable {
        let name: String
        let status: AccountStatus?
        let expires: String?
        let expected: String?
    }

    private static let restrictions: [Restriction] = [
        Restriction(name: "disabled", status: .disabled, expires: nil, expected: "account-disabled"),
        Restriction(name: "expired", status: nil, expires: "2026-10-22T00:00:00Z", expected: "account-expired"),
        Restriction(name: "manually exhausted", status: .exhausted, expires: nil, expected: "account-exhausted"),
        Restriction(name: "unannotated", status: nil, expires: nil, expected: nil),
    ]

    @Test(arguments: Self.restrictions)
    func `manual restrictions block fresh quota and missing annotations stay eligible`(
        _ restriction: Restriction) throws
    {
        let evaluation = try self.evaluation(
            "codex-1",
            status: restriction.status,
            expires: restriction.expires,
            remaining: 95)
        #expect(evaluation.reason?.rawValue == restriction.expected, "\(restriction.name)")
        #expect(evaluation.allowedNow == (restriction.expected == nil), "\(restriction.name)")
        #expect(evaluation.isEligible == (restriction.expected == nil), "\(restriction.name)")
        #expect(evaluation.exhausted == false, "\(restriction.name)")
        #expect(evaluation.eligibleAt == nil, "\(restriction.name)")
        #expect(evaluation.view.credentialState == .ok)
        #expect(evaluation.view.isActive == false)
        #expect(evaluation.view.canSwitchTo)
    }

    @Test(arguments: Self.restrictions.filter { $0.expected != nil })
    func `each manual restriction blocks an unrestricted provider`(_ restriction: Restriction) throws {
        let evaluation = try self.evaluation(
            "opencodego",
            status: restriction.status,
            expires: restriction.expires,
            remaining: 95)
        #expect(evaluation.reason?.rawValue == restriction.expected)
        #expect(!evaluation.allowedNow)
        #expect(evaluation.eligibleAt == nil)
        #expect(evaluation.unrestricted)
        #expect(!evaluation.exhausted)
    }

    @Test
    func `an unrestricted provider with no annotation stays eligible without usage`() throws {
        var policy = AccountPolicy.default
        policy.providers[.codex] = ProviderPolicy(floor: .none, unrestricted: true)
        let mapping = try self.mapping("codex-1")
        let view = try #require(self.inventory([mapping], observations: [
            self.observation(mapping, remaining: nil, measuredAt: nil),
        ]).first)
        let evaluation = try #require(self.engine(policy).evaluate(PolicyInput(
            accounts: [view], now: Fixtures.now)).evaluation(for: key("codex-1")))
        #expect(evaluation.allowedNow)
        #expect(evaluation.reason == nil)
        #expect(evaluation.eligibleAt == nil)
    }

    @Test
    func `expiry blocks at the instant and active status does not extend it`() throws {
        let expiry = try AccountExpiry(parsing: "2026-10-23T14:02:01Z")
        let before = try self.evaluation(
            "codex-1",
            expires: "2026-10-23T14:02:01Z",
            now: expiry.instant
                .addingTimeInterval(-1))
        let equal = try self.evaluation("codex-1", expires: "2026-10-23T14:02:01Z", now: expiry.instant)
        let after = try self.evaluation(
            "codex-1",
            status: .active,
            expires: "2026-10-23T14:02:01Z",
            now: expiry.instant.addingTimeInterval(1))
        #expect(before.allowedNow)
        #expect(before.reason == nil)
        #expect(equal.reason?.rawValue == "account-expired")
        #expect(equal.eligibleAt == nil)
        #expect(!equal.allowedNow)
        #expect(after.reason?.rawValue == "account-expired")
        #expect(!after.allowedNow)
    }

    @Test
    func `a date only expiry includes that UTC day and blocks at the next midnight`() throws {
        let expiry = try AccountExpiry(parsing: "2026-10-23")
        #expect(expiry.instant == utc("2026-10-24T00:00:00Z"))
        let duringNow = expiry.instant.addingTimeInterval(-1)
        let during = try self.evaluation(
            "codex-1",
            expires: "2026-10-23",
            measuredAt: duringNow,
            now: duringNow)
        let blocked = try self.evaluation(
            "codex-1",
            expires: "2026-10-23",
            measuredAt: expiry.instant,
            now: expiry.instant)
        #expect(during.allowedNow)
        #expect(during.reason == nil)
        #expect(blocked.reason?.rawValue == "account-expired")
        #expect(blocked.eligibleAt == nil)
    }

    @Test(arguments: [
        Restriction(
            name: "disabled wins",
            status: .disabled,
            expires: "2020-01-01T00:00:00Z",
            expected: "account-disabled"),
        Restriction(
            name: "expiry wins over manual exhaustion",
            status: .exhausted,
            expires: "2020-01-01T00:00:00Z",
            expected: "account-expired"),
    ])
    func `overlapping annotations use disabled then expiry then manual exhaustion`(
        _ restriction: Restriction) throws
    {
        let evaluation = try self.evaluation(
            "codex-1",
            status: restriction.status,
            expires: restriction.expires,
            remaining: 0,
            credential: .expired)
        #expect(evaluation.reason?.rawValue == restriction.expected, "\(restriction.name)")
        #expect(evaluation.eligibleAt == nil, "\(restriction.name)")
        #expect(evaluation.exhausted, "\(restriction.name)")
        #expect(evaluation.view.credentialState == .expired, "\(restriction.name)")
    }

    @Test
    func `manual exhaustion precedes credential and quota failures`() throws {
        let evaluation = try self.evaluation(
            "codex-1",
            status: .exhausted,
            remaining: 0,
            credential: .needsReauth)
        #expect(evaluation.reason?.rawValue == "account-exhausted")
        #expect(evaluation.exhausted)
        #expect(evaluation.eligibleAt == nil)
        #expect(evaluation.view.credentialState == .needsReauth)
    }

    @Test
    func `missing annotations keep measured exhaustion and its reset`() throws {
        let reset = Fixtures.now.addingTimeInterval(3600)
        let evaluation = try self.evaluation(
            "codex-1",
            remaining: 0,
            resetsAt: reset)
        #expect(evaluation.reason?.rawValue == "exhausted")
        #expect(evaluation.exhausted)
        #expect(evaluation.eligibleAt == reset)
        #expect(!evaluation.allowedNow)
    }

    @Test
    func `manual exhaustion survives a usage reset and has no recovery time`() throws {
        let blocked = try self.evaluation("codex-1", status: .exhausted, remaining: 0)
        let replenished = try self.evaluation("codex-1", status: .exhausted, remaining: 95)
        #expect(blocked.reason?.rawValue == "account-exhausted")
        #expect(blocked.exhausted)
        #expect(blocked.eligibleAt == nil)
        #expect(replenished.reason?.rawValue == "account-exhausted")
        #expect(!replenished.exhausted)
        #expect(replenished.eligibleAt == nil)
        #expect(blocked.reason != replenished.reason || blocked.exhausted != replenished.exhausted)
    }

    @Test
    func `a quota reset is not offered for an annotation blocked account`() throws {
        let early = Fixtures.now.addingTimeInterval(60)
        let later = Fixtures.now.addingTimeInterval(3600)
        let manual = try self.mapping("codex-1", status: .exhausted)
        let measured = try self.mapping("codex-2")
        let views = self.inventory([manual, measured], observations: [
            self.observation(manual, remaining: 0, resetsAt: early),
            self.observation(measured, remaining: 0, resetsAt: later),
        ])
        let recommendation = self.engine().recommend(PolicyInput(accounts: views, now: Fixtures.now)).recommendation
        #expect(recommendation.action == .wait)
        #expect(recommendation.accountKey == key("codex-2"))
        #expect(recommendation.waitUntil == later)
        #expect(recommendation.reason.rawValue == "all-exhausted")
        #expect(recommendation.detail == "Wait until 15:02 (Codex 2 session resets)")
        let onlyManual = try self.engine().recommend(PolicyInput(
            accounts: [self.view(manual, remaining: 0, resetsAt: early)],
            now: Fixtures.now)).recommendation
        #expect(onlyManual.action == .wait)
        #expect(onlyManual.accountKey == nil)
        #expect(onlyManual.provider == nil)
        #expect(onlyManual.waitUntil == nil)
        #expect(onlyManual.reason.rawValue == "all-exhausted")
        #expect(onlyManual.detail == "No eligible account until an annotation changes")
    }

    @Test
    func `chains keep blocked accounts with reasons and selection skips them`() throws {
        let codex = try self.mapping("codex-1", status: .disabled, note: "sk-chain-secret")
        let other = try self.mapping("codex-2")
        let grokBlocked = try self.mapping("grok-1", status: .disabled)
        let grokOpen = self.grokTwo()
        var policy = AccountPolicy.default
        policy.excludedProviders = [] // Isolate annotation behavior with Grok explicitly enabled.
        policy.roles[.executor] = RolePolicy(
            chain: .links([
                .account(key("codex-1")),
                .allAccounts(of: .grok),
                .account(key("codex-2")),
            ]),
            onExhausted: .fallback,
            fallbackChain: .some(nil))
        let views = self.inventory([codex, grokBlocked, grokOpen, other], observations: [
            self.observation(codex, remaining: 99),
            self.observation(grokBlocked, remaining: 90),
            self.observation(grokOpen, remaining: 70),
            self.observation(other, remaining: 80),
        ])
        let outcome = self.engine(policy).recommend(PolicyInput(
            accounts: views, current: key("codex-1"), now: Fixtures.now))
        #expect(outcome.evaluation.chain.map(\.accountKey.rawValue) == ["codex-1", "grok-1", "grok-2", "codex-2"])
        #expect(outcome.evaluation.chain.map(\.rank) == [1, 2, 3, 4])
        let reasons = try outcome.evaluation.chain.map { entry in
            try self.object(entry)["reason"] as? String
        }
        #expect(reasons == ["account-disabled", "account-disabled", nil, nil])
        for entry in outcome.evaluation.chain {
            let object = try self.object(entry)
            let allowed = entry.accountKey == key("grok-2") || entry.accountKey == key("codex-2")
            #expect(entry.allowedNow == allowed)
            #expect(object["allowedNow"] as? Bool == allowed)
            if allowed {
                #expect(object["reason"] is NSNull)
            }
            #expect(outcome.evaluation.evaluation(for: entry.accountKey)?.eligibleAt == nil || allowed)
        }
        let recommendation = outcome.recommendation
        #expect(recommendation.action == .switchProvider)
        #expect(recommendation.accountKey == key("grok-2"))
        #expect(recommendation.urgency == .now)
        #expect(recommendation.reason.rawValue == "current-account-disabled")
        #expect(recommendation.detail == "Codex 1 is disabled; switch to Grok 2")
        #expect(!recommendation.detail.contains("sk-chain-secret"))
        let legacyJSON = [
            #"{"rank":1,"accountKey":"codex-1","provider":"codex","tier":"codex","#,
            #""allowedNow":true,"remainingPercentBinding":null}"#,
        ].joined()
        let legacy = Data(legacyJSON.utf8)
        let decoded = try AgentBarJSON.decoder().decode(ChainEntry.self, from: legacy)
        #expect(try self.object(decoded)["reason"] is NSNull)
        #expect(decoded.allowedNow)
    }

    @Test(arguments: Self.restrictions.filter { $0.expected != nil })
    func `a blocked current account is left immediately with its trigger code`(_ restriction: Restriction) throws {
        let current = try self.mapping("codex-1", status: restriction.status, expires: restriction.expires)
        let next = try self.mapping("codex-2")
        let views = self.inventory([current, next], observations: [
            self.observation(current, remaining: 95),
            self.observation(next, remaining: 90),
        ])
        let recommendation = self.engine().recommend(PolicyInput(
            accounts: views, current: key("codex-1"), now: Fixtures.now)).recommendation
        let trigger = "current-" + (restriction.expected ?? "")
        #expect(recommendation.action == .switchAccount)
        #expect(recommendation.accountKey == key("codex-2"))
        #expect(recommendation.urgency == .now)
        #expect(recommendation.reason.rawValue == trigger)
        #expect(recommendation.handoffRequired == false)
        #expect(recommendation.waitUntil == nil)
        let verb = switch restriction.expected {
        case "account-disabled": "is disabled"
        case "account-expired": "is expired"
        default: "is marked exhausted"
        }
        #expect(recommendation.detail == "Codex 1 \(verb); switch to Codex 2")
    }

    @Test
    func `provider fallback keeps the annotation trigger instead of the role fallback code`() throws {
        let first = try self.mapping("claude-1", status: .disabled, note: "sk-fallback-secret")
        let second = try self.mapping("claude-2", status: .disabled)
        let fallback = try self.mapping("opencodego")
        let views = self.inventory([first, second, fallback], observations: [
            self.observation(first, remaining: 95),
            self.observation(second, remaining: 95),
            self.observation(fallback, remaining: 95),
        ])
        let outcome = self.engine().recommend(PolicyInput(
            role: .planner, accounts: views, current: key("claude-1"), now: Fixtures.now))
        let recommendation = outcome.recommendation
        #expect(recommendation.action == .switchProvider)
        #expect(recommendation.provider == .opencodego)
        #expect(recommendation.accountKey == key("opencodego"))
        #expect(recommendation.urgency == .now)
        #expect(recommendation.reason.rawValue == "current-account-disabled")
        #expect(recommendation.handoffRequired)
        #expect(recommendation.waitUntil == nil)
        #expect(recommendation.detail == "Claude 1 is disabled; switch to OpenCode Go")
        #expect(!recommendation.detail.contains("sk-fallback-secret"))
        #expect(outcome.evaluation.evaluation(for: key("claude-1"))?.eligibleAt == nil)
        #expect(outcome.evaluation.chain.map(\.accountKey.rawValue).contains("claude-1"))
    }

    @Test
    func `service usage recommend and chain honour a disabled annotation`() async throws {
        var config = Fixtures.standardConfig
        config.accounts[0].status = .disabled
        // Long enough for the shared identity redactor to treat the note as a token.
        config.accounts[0].note = "sk-policy-secret-token"
        let fixture = ServiceFixture(config: config)
        let usage = try await fixture.service.usage(role: .executor)
        let row = try #require(usage.accounts.first { $0.accountKey == key("codex-1") })
        #expect(row.reason?.rawValue == "account-disabled")
        #expect(row.allowedNow == false)
        #expect(row.eligibleAt == nil)
        #expect(row.exhausted == false)
        #expect(row.atOrBelowFloor)
        #expect(row.credentialState == .ok)
        #expect(row.isActive)
        #expect(row.canSwitchTo)
        let usageText = try #require(String(bytes: AgentBarJSON.encodeRedacted(usage), encoding: .utf8))
        #expect(usageText.contains("sk-policy-secret-token") == false)
        #expect(usageText.contains("[redacted-token]"))
        let recommendation = try await fixture.service.recommend(role: .executor, current: key("codex-1"))
        #expect(recommendation.recommendedNext.reason.rawValue == "current-account-disabled")
        #expect(recommendation.recommendedNext.urgency == .now)
        #expect(recommendation.recommendedNext.accountKey == key("codex-2"))
        #expect(recommendation.recommendedNext.detail.contains("sk-policy-secret-token") == false)
        let chain = try await fixture.service.chain(role: .executor)
        let entries = try #require(chain.fallbackChain)
        #expect(entries.map(\.accountKey.rawValue).contains("codex-1"))
        let blocked = try #require(entries.first { $0.accountKey == key("codex-1") })
        #expect(blocked.allowedNow == false)
        #expect(try self.object(blocked)["reason"] as? String == "account-disabled")
    }

    private func evaluation(
        _ account: String,
        status: AccountStatus? = nil,
        expires: String? = nil,
        remaining: Double? = 95,
        credential: CredentialState = .ok,
        measuredAt: Date? = Fixtures.now,
        resetsAt: Date? = nil,
        now: Date = Fixtures.now) throws -> AccountEvaluation
    {
        let mapping = try self.mapping(account, status: status, expires: expires)
        let view = try self.view(
            mapping,
            remaining: remaining,
            credential: credential,
            measuredAt: measuredAt,
            resetsAt: resetsAt)
        return try #require(self.engine().evaluate(PolicyInput(accounts: [view], now: now)).evaluation(for: mapping
                .accountKey))
    }

    private func mapping(
        _ account: String,
        status: AccountStatus? = nil,
        expires: String? = nil,
        note: String? = nil) throws -> AccountMapping
    {
        var mapping = try #require(Fixtures.standardConfig.accounts.first { $0.accountKey == key(account) })
        mapping.status = status
        mapping.expiresAt = try expires.map(AccountExpiry.init(parsing:))
        mapping.note = note
        return mapping
    }

    private func view(
        _ mapping: AccountMapping,
        remaining: Double?,
        credential: CredentialState = .ok,
        measuredAt: Date? = Fixtures.now,
        resetsAt: Date? = nil) throws -> AccountUsageView
    {
        try #require(self.inventory([mapping], observations: [
            self.observation(
                mapping,
                remaining: remaining,
                credential: credential,
                measuredAt: measuredAt,
                resetsAt: resetsAt),
        ]).first)
    }

    private func inventory(
        _ mappings: [AccountMapping],
        observations: [AccountUsageObservation]) -> [AccountUsageView]
    {
        AccountInventoryBuilder.build(mappings: mappings, observations: observations)
    }

    private func observation(
        _ mapping: AccountMapping,
        remaining: Double?,
        credential: CredentialState = .ok,
        measuredAt: Date? = Fixtures.now,
        resetsAt: Date? = nil) -> AccountUsageObservation
    {
        let kind: QuotaWindowKind = mapping.provider == .grok ? .credits : .session
        let windows = remaining.map { [Fixtures.sample(
            kind,
            $0,
            resetsAt: resetsAt ?? Fixtures.sample(kind, $0).resetsAt)] } ?? []
        return AccountUsageObservation(
            ref: mapping.ref,
            canSwitchTo: true,
            credentialState: credential,
            windows: windows,
            dataConfidence: .exact,
            measuredAt: measuredAt,
            measuredBy: Fixtures.mini)
    }

    private func grokTwo() -> AccountMapping {
        AccountMapping(
            accountKey: key("grok-2"),
            provider: .grok,
            label: "Grok 2",
            source: AccountSourceRef(kind: .grokManaged, id: "6F0C2A1E-0000-4000-8000-000000000022"))
    }

    private func engine(_ policy: AccountPolicy = .default) -> AccountPolicyEngine {
        AccountPolicyEngine(policy: policy, options: .init(timeZone: TimeZone(secondsFromGMT: 0)!))
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(value)) as? [String: Any])
    }
}

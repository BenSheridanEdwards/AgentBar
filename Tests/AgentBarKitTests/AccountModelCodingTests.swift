import Foundation
import Testing
@testable import AgentBarKit

struct AccountModelCodingTests {
    static let windowCases: [(Double?, Bool, Double?)] = [
        (22, false, 78), (130, false, 0), (-5, false, 100), (0, false, 100), (100, false, 0),
        (.nan, false, nil), (.infinity, false, nil), (-.infinity, false, nil),
        (22, true, nil), (nil, false, nil), (nil, true, nil),
    ]

    @Test(arguments: Self.windowCases)
    func `remaining usage clamps finite samples and rejects unknown samples`(
        used: Double?, synthetic: Bool, expected: Double?)
    {
        let sample = WindowSample(
            kind: .weekly,
            usedPercent: used,
            resetsAt: Fixtures.now,
            windowMinutes: 10080,
            isSyntheticPlaceholder: synthetic)
        let view = AccountWindowView(sample: sample)
        #expect(view.remainingPercent == expected)
        #expect(view.kind == .weekly)
        #expect(view.resetsAt == Fixtures.now)
        #expect(view.windowMinutes == 10080)
    }

    @Test(arguments: AccountSourceKind.allCases, AccountProvider.allCases)
    func `sources support only their provider except generic token accounts`(
        source: AccountSourceKind, provider: AccountProvider)
    {
        let providers: [AccountSourceKind: Set<AccountProvider>] = [
            .codexManaged: [.codex], .codexSystem: [.codex], .claudeSwap: [.claude], .claudeCode: [.claude],
            .grokManaged: [.grok], .grokSystem: [.grok], .opencodegoAmbient: [.opencodego],
            .tokenAccount: Set(AccountProvider.allCases),
        ]
        #expect(source.supports(provider) == providers[source]?.contains(provider))
    }

    @Test(arguments: AccountProvider.allCases)
    func `provider names tiers and Codable raw values are stable`(_ provider: AccountProvider) throws {
        let names: [AccountProvider: String] = [
            .claude: "Claude", .codex: "Codex", .grok: "Grok", .opencodego: "OpenCode Go",
        ]
        #expect(provider.displayName == names[provider])
        #expect(Tier(provider: provider).rawValue == provider.rawValue)
        let data = try AgentBarJSON.encoder().encode(provider)
        #expect(String(bytes: data, encoding: .utf8) == "\"\(provider.rawValue)\"")
        #expect(try AgentBarJSON.decoder().decode(AccountProvider.self, from: data) == provider)
    }

    @Test
    func `wire enum values match the model contract`() {
        #expect(AccountProvider.allCases.map(\.rawValue) == ["claude", "codex", "grok", "opencodego"])
        #expect(AgentRole.allCases.map(\.rawValue) == [
            "planner", "reviewer", "executor", "subagent", "verify", "experiment",
        ])
        #expect(Tier.allCases.map(\.rawValue) == ["codex", "grok", "opencodego", "claude", "off-chain"])
        #expect(QuotaWindowKind.allCases.map(\.rawValue) == ["session", "weekly", "monthly", "credits"])
        #expect(CredentialState.allCases.map(\.rawValue) == ["ok", "expired", "needsReauth", "unknown"])
        #expect(UsageConfidence.allCases.map(\.rawValue) == ["exact", "estimated", "percentOnly", "unknown"])
        #expect(AccountSourceKind.allCases.map(\.rawValue) == [
            "codex-managed", "codex-system", "claude-code", "claude-swap", "token-account", "grok-managed",
            "grok-system",
            "opencodego-ambient",
        ])
        #expect(AgentBarKit.schemaVersion == 1)
    }

    @Test
    func `enum dictionaries encode as JSON objects`() throws {
        let encoder = AgentBarJSON.encoder()
        let decoder = AgentBarJSON.decoder()
        let provider = try encoder.encode([AccountProvider.codex: 1])
        let role = try encoder.encode([AgentRole.executor: 2])
        let window = try encoder.encode([QuotaWindowKind.weekly: 3])
        #expect(String(bytes: provider, encoding: .utf8) == #"{"codex":1}"#)
        #expect(String(bytes: role, encoding: .utf8) == #"{"executor":2}"#)
        #expect(String(bytes: window, encoding: .utf8) == #"{"weekly":3}"#)
        #expect(try decoder.decode([AccountProvider: Int].self, from: provider) == [.codex: 1])
        #expect(try decoder.decode([AgentRole: Int].self, from: role) == [.executor: 2])
        #expect(try decoder.decode([QuotaWindowKind: Int].self, from: window) == [.weekly: 3])
    }

    @Test
    func `account references retain the opaque identifier`() throws {
        let ref = AccountRef(provider: .codex, source: .codexManaged, opaqueID: "6F0C…")
        #expect(ref.accountId == "codex-managed:6F0C…")
        #expect(try AgentBarJSON.decoder().decode(
            AccountRef.self, from: AgentBarJSON.encoder().encode(ref)) == ref)
    }

    @Test
    func `sample and view round trip every field`() throws {
        let sample = WindowSample(
            kind: .session,
            usedPercent: 22,
            resetsAt: Fixtures.now,
            windowMinutes: 300,
            isSyntheticPlaceholder: true)
        let view = AccountWindowView(sample: sample)
        #expect(try AgentBarJSON.decoder().decode(
            WindowSample.self, from: AgentBarJSON.encoder().encode(sample)) == sample)
        #expect(try AgentBarJSON.decoder().decode(
            AccountWindowView.self, from: AgentBarJSON.encoder().encode(view)) == view)
        #expect(!WindowSample(
            kind: .credits, usedPercent: nil, resetsAt: nil, windowMinutes: nil).isSyntheticPlaceholder)
    }

    @Test
    func `observation and account view round trip metadata and nullable fields`() throws {
        let observation = Fixtures.observation(
            "codex-1",
            isActive: true,
            isDisplaySelected: true,
            canSwitchTo: true,
            credentialState: .needsReauth,
            windows: [Fixtures.sample(.session, 78)],
            dataConfidence: .percentOnly,
            error: "fixture-error")
        let data = try AgentBarJSON.encoder().encode(observation)
        let decoded = try AgentBarJSON.decoder().decode(AccountUsageObservation.self, from: data)
        #expect(try AgentBarJSON.encoder().encode(decoded) == data)
        let view = try #require(AccountInventoryBuilder.build(
            mappings: Fixtures.standardConfig.accounts, observations: [observation]).first)
        #expect(view.isActive && view.isDisplaySelected && view.canSwitchTo)
        #expect(view.credentialState == .needsReauth)
        #expect(view.dataConfidence == .percentOnly)
        #expect(view.measuredAt == Fixtures.now)
        #expect(view.measuredBy == Fixtures.mini)
        #expect(view.error == "fixture-error")
        #expect(view.provider == .codex)
        #expect(view.window(.session)?.remainingPercent == 78)
        #expect(view.window(.monthly) == nil)
        let viewData = try AgentBarJSON.encoder().encode(view)
        let decodedView = try AgentBarJSON.decoder().decode(AccountUsageView.self, from: viewData)
        #expect(try AgentBarJSON.encoder().encode(decodedView) == viewData)
        let empty = AccountUsageObservation(ref: observation.ref)
        #expect(!empty.isActive && !empty.isDisplaySelected && !empty.canSwitchTo)
        #expect(empty.credentialState == .unknown)
        #expect(empty.windows.isEmpty && empty.error == nil && empty.measuredAt == nil)
        #expect(empty.measuredBy == nil && empty.dataConfidence == nil)
    }

    @Test
    func `JSON encoding is deterministic with whole UTC seconds and unescaped slashes`() throws {
        struct Document: Codable {
            let z: String
            let a: Date
        }
        let document = Document(z: "https://example.invalid/avatar", a: utc("2026-10-23T14:01:55Z"))
        let first = try AgentBarJSON.encoder().encode(document)
        #expect(try AgentBarJSON.encoder().encode(document) == first)
        #expect(String(bytes: first, encoding: .utf8) ==
            #"{"a":"2026-10-23T14:01:55Z","z":"https://example.invalid/avatar"}"#)
    }

    @Test(arguments: ["2026-10-23T14:01:55Z", "2026-10-23T14:01:55.123Z"])
    func `JSON dates accept whole and fractional seconds`(_ raw: String) throws {
        let value = try AgentBarJSON.decoder().decode(Date.self, from: Data("\"\(raw)\"".utf8))
        let expected = utc("2026-10-23T14:01:55Z").addingTimeInterval(raw.contains(".123") ? 0.123 : 0)
        #expect(abs(value.timeIntervalSince(expected)) < 0.001)
    }

    @Test
    func `JSON date errors and explicit null helper preserve the wire contract`() throws {
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(Date.self, from: Data(#""not-a-date""#.utf8))
        }
        struct Nullable: Encodable {
            enum CodingKeys: String, CodingKey { case empty, populated }
            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encodeNullable(nil as String?, forKey: .empty)
                try container.encodeNullable("value", forKey: .populated)
            }
        }
        #expect(try String(bytes: AgentBarJSON.encoder().encode(Nullable()), encoding: .utf8) ==
            #"{"empty":null,"populated":"value"}"#)
    }

    @Test
    func `manual clock advances independently of wall time`() {
        let clock = ManualClock()
        #expect(clock.now() == Fixtures.now)
        clock.advance(by: 600)
        #expect(clock.now() == Fixtures.now.addingTimeInterval(600))
        clock.set(Fixtures.now)
        #expect(clock.now() == Fixtures.now)
    }
}

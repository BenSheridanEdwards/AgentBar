import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

struct AccountObservationMapperTests {
    @Test(arguments: [Double?.none, 0, 5, 20])
    func `Codex personal credits reach account observations`(_ balance: Double?) throws {
        let cost = ProviderCostSnapshot(
            used: 0,
            limit: 0,
            currencyCode: "Credits",
            updatedAt: Self.now,
            codexAccountCreditBalance: balance)
        let snapshot = UsageSnapshot(primary: nil, secondary: nil, updatedAt: Self.now).with(providerCost: cost)
        let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: snapshot))
        #expect(observation.creditBalance == balance)
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let accountID = "11111111-2222-4333-8444-555555555555"

    @Test(arguments: [AccountSourceKind.codexManaged, .grokManaged, .tokenAccount])
    func `UUID references match uppercase configuration and lowercase upstream identities`(
        source: AccountSourceKind) throws
    {
        let uppercaseID = "6F0C2A1E-0000-4000-8000-000000000001"
        let provider: AccountProvider = source == .grokManaged ? .grok : .codex
        let ref = AccountRef(provider: provider, source: source, opaqueID: uppercaseID)
        let decoded = try JSONDecoder().decode(AccountRef.self, from: JSONSerialization.data(withJSONObject: [
            "provider": provider.rawValue, "source": source.rawValue, "opaqueID": uppercaseID,
        ]))
        #expect(ref.opaqueID == uppercaseID.lowercased())
        #expect(decoded == ref)
        let mapping = try AccountMapping(
            accountKey: #require(AccountKey(rawValue: "fixture-1")),
            provider: provider,
            label: "Fixture",
            source: .init(kind: source, id: uppercaseID))
        let observation = AccountUsageObservation(
            ref: .init(provider: provider, source: source, opaqueID: uppercaseID.lowercased()),
            credentialState: .ok)
        let inventory = AccountInventoryBuilder.build(mappings: [mapping], observations: [observation])
        #expect(inventory.count == 1)
        #expect(inventory.first?.credentialState == .ok)
        #expect(mapping.ref == observation.ref)
    }

    @Test
    func `canonicalizing UUID references preserves opaque non UUID source identifiers`() throws {
        let fictitious = AccountRef(provider: .codex, source: .codexManaged, opaqueID: "FixtureAccount")
        #expect(fictitious.opaqueID == "FixtureAccount")
        let slot = AccountRef(provider: .claude, source: .claudeSwap, opaqueID: "2")
        #expect(slot.opaqueID == "2")
        let decoded = try JSONDecoder().decode(AccountRef.self, from: JSONEncoder().encode(fictitious))
        #expect(decoded == fictitious)
    }

    @Test
    func `managed Codex maps quota lanes and keeps display selection separate from live identity`() throws {
        let snapshot = Self.snapshot(primary: 78, secondary: 39)
        let observation = try #require(AccountObservationMapper.map(
            provider: .codex,
            identity: .init(source: "codex-managed", opaqueID: Self.accountID),
            snapshot: snapshot,
            isDisplaySelected: true,
            canSwitchTo: true,
            measuredBy: MachineID(rawValue: "test-machine")))
        #expect(observation.ref.accountId == "codex-managed:\(Self.accountID)")
        #expect(observation.windows.map(\.kind) == [.session, .weekly])
        #expect(observation.windows.map { AccountWindowView(sample: $0).remainingPercent } == [22, 61])
        #expect(observation.windows.first?.windowMinutes == 300)
        #expect(observation.windows.first?.resetsAt == Self.now.addingTimeInterval(3600))
        #expect(observation.credentialState == .ok)
        #expect(observation.canSwitchTo)
        #expect(!observation.isActive)
        #expect(observation.isDisplaySelected)
        #expect(observation.measuredAt == Self.now)
        #expect(observation.measuredBy?.rawValue == "test-machine")
        #expect(observation.dataConfidence == .exact)
    }

    @Test
    func `managed Codex requires the callers readable auth result for switching`() throws {
        let observation = try #require(AccountObservationMapper.map(
            provider: .codex,
            identity: .init(source: "codex-managed", opaqueID: Self.accountID),
            snapshot: Self.snapshot()))
        #expect(!observation.canSwitchTo)
    }

    @Test
    func `unmatched Codex system identity becomes a stable live reference`() throws {
        let observation = try #require(AccountObservationMapper.map(
            provider: .codex,
            identity: .init(source: "codex", opaqueID: "synthetic-dashboard-digest"),
            snapshot: Self.snapshot()))
        #expect(observation.ref.accountId == "codex-system:live")
        #expect(observation.isActive)
        #expect(observation.canSwitchTo)
        #expect(observation.credentialState == .ok)
        #expect(!observation.isDisplaySelected)
    }

    @Test(arguments: [false, true])
    func `Claude projection retains slot identity and activation capability`(active: Bool) throws {
        let row = ClaudeSwapAccountRow(
            number: 2,
            email: "private-fixture@example.com",
            isActive: active,
            usageStatus: .ok,
            fiveHour: .init(usedPercent: 28, resetsAt: Self.now.addingTimeInterval(3600)),
            sevenDay: .init(usedPercent: 49, resetsAt: nil),
            usageFetchedAt: Self.now)
        let projected = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(activeAccountNumber: active ? 2 : nil, accounts: [row]), now: Self.now).first)
        let observation = try #require(AccountObservationMapper.map(projected))
        #expect(observation.ref.accountId == "claude-swap:2")
        #expect(observation.isActive == active)
        #expect(observation.canSwitchTo == !active)
        #expect(observation.credentialState == .ok)
        #expect(observation.windows.map { AccountWindowView(sample: $0).remainingPercent } == [72, 51])
        let encoded = try #require(String(data: JSONEncoder().encode(observation), encoding: .utf8))
        #expect(!encoded.contains("private-fixture"))
    }

    @Test
    func `retired Claude expiry stays neutral and last known windows cannot imply eligibility`() throws {
        let measuredAt = Self.now.addingTimeInterval(-90)
        let row = ClaudeSwapAccountRow(
            number: 2,
            email: "private-fixture@example.com",
            isActive: false,
            usageStatus: .tokenExpired,
            fiveHour: .init(usedPercent: 1, resetsAt: nil),
            sevenDay: nil,
            lastGoodUsage: .init(
                measurement: .init(fiveHour: .init(usedPercent: 44, resetsAt: nil), sevenDay: nil),
                fetchedAt: measuredAt))
        let projected = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(activeAccountNumber: nil, accounts: [row]), now: Self.now).first)
        #expect(projected.usesLastKnownUsage)
        let observation = try #require(AccountObservationMapper.map(projected))
        #expect(observation.ref.accountId == "claude-swap:2")
        #expect(observation.credentialState == .unknown)
        #expect(!observation.canSwitchTo)
        #expect(observation.windows.first?.usedPercent == 44)
        #expect(observation.measuredAt == measuredAt)
        #expect(observation.error == "usage-unavailable")
        #expect(try Self.evaluation(observation).reason == .credential)
    }

    struct Sentinel: Sendable {
        let error: String
        let state: CredentialState
    }

    @Test(arguments: [
        Sentinel(error: "token_expired", state: .expired),
        Sentinel(error: "relogin_required", state: .needsReauth),
        Sentinel(error: "foreign_credential", state: .needsReauth),
        Sentinel(error: "foreign-credential", state: .needsReauth),
        Sentinel(error: "re-authenticate", state: .needsReauth),
        Sentinel(error: "no_credentials", state: .needsReauth),
        Sentinel(error: "keychain_unavailable", state: .unknown),
        Sentinel(error: "unrecognized future status", state: .unknown),
    ])
    func `credential sentinels fail closed without forwarding raw errors`(sentinel: Sentinel) throws {
        let observation = try #require(AccountObservationMapper.map(
            provider: .claude,
            identity: .init(source: "claude-swap", opaqueID: "2"),
            snapshot: Self.snapshot(),
            error: sentinel.error + " private-fixture@example.com /Users/fixture/auth.json sk-fixture"))
        #expect(observation.credentialState == sentinel.state)
        #expect(try !Self.evaluation(observation).allowedNow)
        let encoded = try #require(String(data: JSONEncoder().encode(observation), encoding: .utf8))
        for privateValue in ["@", "/Users/", "sk-fixture"] {
            #expect(!encoded.contains(privateValue))
        }
    }

    @Test
    func `last known usage keeps measurement age and cannot silently become current`() throws {
        let account = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Private fixture",
            isActive: false,
            canActivate: true,
            usesLastKnownUsage: true,
            snapshot: Self.snapshot(),
            error: nil,
            sourceLabel: "claude-swap")
        let observation = try #require(AccountObservationMapper.map(account))
        #expect(observation.measuredAt == Self.now)
        #expect(observation.windows.count == 2)
        #expect(observation.error == "usage-unavailable")
        #expect(try !Self.evaluation(observation).allowedNow)
    }

    @Test
    func `selected token account retains its opaque identity`() throws {
        let observation = try #require(AccountObservationMapper.map(
            provider: .opencodego,
            identity: .init(source: "token", opaqueID: Self.accountID),
            snapshot: Self.snapshot(),
            isActive: true))
        #expect(observation.ref.source == .tokenAccount)
        #expect(observation.ref.accountId == "token-account:\(Self.accountID)")
        #expect(observation.isActive)
        #expect(observation.canSwitchTo)
    }

    @Test
    func `ambient OpenCode Go maps monthly estimated usage and remains unrestricted`() throws {
        let snapshot = UsageSnapshot(
            primary: Self.window(used: 12, minutes: 300),
            secondary: Self.window(used: 23, minutes: 10080),
            tertiary: Self.window(used: 34, minutes: 43200),
            updatedAt: Self.now,
            dataConfidence: .estimated)
        let observation = try #require(AccountObservationMapper.map(
            provider: .opencodego, snapshot: snapshot, isActive: true))
        #expect(observation.ref.accountId == "opencodego-ambient:default")
        #expect(observation.windows.map(\.kind) == [.session, .weekly, .monthly])
        #expect(observation.windows.map { AccountWindowView(sample: $0).remainingPercent } == [88, 77, 66])
        #expect(observation.dataConfidence == .estimated)
        #expect(observation.credentialState == .ok)
        #expect(observation.isActive)
        #expect(observation.canSwitchTo)
        #expect(try Self.evaluation(observation).allowedNow)
    }

    @Test
    func `Grok system and managed homes map the primary pool as credits`() throws {
        for (id, expected, active) in [
            ("system", "grok-system:live", true),
            (Self.accountID, "grok-managed:\(Self.accountID)", false),
        ] {
            let observation = try #require(AccountObservationMapper.map(
                provider: .grok,
                identity: .init(source: "grok-home", opaqueID: id),
                snapshot: UsageSnapshot(
                    primary: Self.window(used: 37, minutes: 10080),
                    secondary: nil,
                    updatedAt: Self.now)))
            #expect(observation.ref.accountId == expected)
            #expect(observation.windows.map(\.kind) == [.credits])
            #expect(observation.windows.map { AccountWindowView(sample: $0).remainingPercent } == [63])
            #expect(observation.canSwitchTo)
            #expect(observation.isActive == active)
        }
    }

    @Test
    func `synthetic placeholder has unknown remaining and warns with healthy credentials`() throws {
        let snapshot = UsageSnapshot(
            primary: .init(
                usedPercent: 0,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil,
                isSyntheticPlaceholder: true),
            secondary: nil,
            updatedAt: Self.now)
        let observation = try #require(AccountObservationMapper.map(provider: .codex, snapshot: snapshot))
        let window = try #require(observation.windows.first)
        #expect(window.isSyntheticPlaceholder)
        #expect(AccountWindowView(sample: window).remainingPercent == nil)
        #expect(try Self.evaluation(observation).allowedNow)
        #expect(try Self.evaluation(observation).warnings.contains(.usageUnknown))
    }

    @Test
    func `unsupported sources and cross provider identities cannot produce observations`() {
        #expect(AccountObservationMapper.map(provider: .claude, snapshot: Self.snapshot()) == nil)
        #expect(AccountObservationMapper.map(
            provider: .claude,
            identity: .init(source: "codex-managed", opaqueID: Self.accountID),
            snapshot: Self.snapshot()) == nil)
        #expect(AccountObservationMapper.map(
            provider: .codex,
            identity: .init(source: "future-source", opaqueID: Self.accountID),
            snapshot: Self.snapshot()) == nil)
    }

    @Test
    func `explicit credential failures override a successful old snapshot`() throws {
        let observation = try #require(AccountObservationMapper.map(
            provider: .codex, snapshot: Self.snapshot(), credentialState: .needsReauth))
        #expect(observation.credentialState == .needsReauth)
        #expect(observation.error == "credential-needs-reauth")
        #expect(try Self.evaluation(observation).reason == .credential)
    }

    @Test(arguments: [UsageProvider.codex, .claude], [false, true])
    func `default confidence quota blocks only while the measurement is fresh`(
        provider: UsageProvider, stale: Bool) throws
    {
        let snapshot = UsageSnapshot(
            primary: Self.window(used: 100, minutes: 300),
            secondary: nil,
            updatedAt: stale ? Self.now.addingTimeInterval(-601) : Self.now)
        #expect(snapshot.dataConfidence == .unknown)
        let observation = try #require(AccountObservationMapper.map(
            provider: provider,
            identity: provider == .claude ? .init(source: "claude-swap", opaqueID: "1") : nil,
            snapshot: snapshot,
            localLoginState: provider == .claude ? .signedIn : nil))
        let result = try Self.evaluation(observation)
        #expect(result.exhausted == !stale)
        #expect(result.atOrBelowFloor == !stale)
        #expect(result.allowedNow == stale)
        #expect(result.reason == (stale ? nil : .exhausted))
        #expect(result.warnings.contains(.usageUnknown) == stale)
    }

    private static func window(used: Double, minutes: Int) -> RateWindow {
        RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: self.now.addingTimeInterval(3600),
            resetDescription: nil)
    }

    private static func snapshot(primary: Double = 20, secondary: Double = 30) -> UsageSnapshot {
        UsageSnapshot(
            primary: self.window(used: primary, minutes: 300),
            secondary: self.window(used: secondary, minutes: 10080),
            updatedAt: self.now,
            dataConfidence: .exact)
    }

    private static func evaluation(_ observation: AccountUsageObservation) throws -> AccountEvaluation {
        let views = AccountInventoryBuilder.build(mappings: [], observations: [observation])
        return try #require(AccountPolicyEngine(policy: .default)
            .evaluate(.init(accounts: views, now: Self.now)).accounts.first)
    }
}

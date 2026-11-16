import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeSavedTokenStaleTests {
    @Test func `failed saved token keeps dated usage unknown and eligible across projections`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let measuredAt = ClaudeTokenFileUsageTests.now
        let now = measuredAt.addingTimeInterval(86400)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let calls = ClaudeNativeFixtureBox(0)
        _ = await ClaudeTokenFileUsageService(
            store: store, transport: ClaudeTokenFileUsageTests.transport(calls: calls)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: measuredAt)
        let failed = ClaudeTokenFileUsageService(
            store: store, transport: ClaudeTokenFileUsageTests.transport(calls: calls, headers: [:]))
        let result = await failed.refresh(accountKey: "claude-2", fileURL: fixture.token, now: now)
        #expect(result.issue == .usageUnavailable)
        #expect(result.usage?.updatedAt == measuredAt)
        let mapping = try AccountMapping(
            accountKey: #require(AccountKey(rawValue: "claude-2")),
            provider: .claude,
            label: "Claude fixture",
            source: .init(kind: .claudeSwap, id: "2"),
            email: "fixture@gmail.com",
            tokenFile: fixture.token.path)
        let collector = ClaudeNativeAccountCollector(
            mappings: [mapping],
            environment: ["HOME": fixture.root.path],
            store: store,
            reader: ClaudeNativeUsageServiceTests.reader,
            now: { now })
        let row = try #require(collector.cachedAccounts().first)
        #expect(row.usesLastKnownUsage)
        #expect(row.snapshot?.updatedAt == measuredAt)
        let observation = try #require(AccountObservationMapper.map(row))
        #expect(observation.error == "usage-unavailable")
        #expect(observation.measuredAt == measuredAt)
        let inventory = AccountInventoryBuilder.build(mappings: [mapping], observations: [observation])
        let engine = AccountPolicyEngine(policy: .default)
        let evaluation = try #require(engine.evaluate(.init(accounts: inventory, now: now)).accounts.first)
        #expect(evaluation.allowedNow)
        #expect(!evaluation.atOrBelowFloor)
        #expect(!evaluation.exhausted)
        #expect(evaluation.remainingPercentBinding == nil)
        #expect(evaluation.warnings.contains(.usageUnknown))
        let recommended = engine.recommend(.init(role: .planner, accounts: inventory, now: now))
        #expect(recommended.recommendation.accountKey == mapping.accountKey)
        #expect(recommended.warnings.contains(.usageUnknown))
        let json = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AccountUsageDTO(evaluation: evaluation))) as? [String: Any])
        #expect(json["usageFresh"] as? Bool == false)
        #expect(json["remainingPercentBinding"] is NSNull)
        let status = CodexBarCLI.nativeAccountStatusText(
            state: .signedIn, measuredAt: measuredAt, retryAt: nil, now: now)
        #expect(status.lowercased().contains("stale"))
        #expect(status.contains(CLIUsagePresentation.asOf(measuredAt)))
        let values = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(argv: ["usage", "--no-color", "--json"]).parsedValues
        var command = try CLIUsageFetchSetup(
            values: values,
            providers: [.claude],
            output: CLIOutputPreferences.from(values: values, allowsToon: true)).command
        command.now = { now }
        let accounts: @Sendable (CodexBarConfig) async -> [ProviderAccountUsageSnapshot] = { _ in [row] }
        let output = await CodexBarCLI.$nativeClaudeAccountsOverride.withValue(accounts, operation: {
            await CodexBarCLI.fetchNativeClaudeUsage(
                config: .init(providers: [.init(id: .claude, enabled: true)]),
                status: nil,
                command: command,
                allAccounts: true)
        })
        let payload = try #require(output.payload.first)
        #expect(payload.source == "Saved token")
        #expect(payload.usageFreshness == .stale)
        #expect(payload.usage?.updatedAt == measuredAt)
    }
}

extension ClaudeSavedTokenStaleTests {
    @Test func `fresh exhaustion blocks and its latch survives stale usage until reset`() throws {
        let now = ClaudeTokenFileUsageTests.now
        let reset = now.addingTimeInterval(172_800)
        let key = try #require(AccountKey(rawValue: "claude-2"))
        func view(at measuredAt: Date) -> AccountUsageView {
            .init(
                ref: .init(provider: .claude, source: .claudeSwap, opaqueID: "2"),
                accountKey: key,
                label: "Claude fixture",
                isActive: true,
                credentialState: .ok,
                windows: [.init(kind: .weekly, remainingPercent: 0, resetsAt: reset, windowMinutes: 10080)],
                dataConfidence: .unknown,
                measuredAt: measuredAt,
                localLoginState: .signedIn)
        }
        let engine = AccountPolicyEngine(policy: .default)
        let fresh = view(at: now)
        let exhausted = try #require(engine.evaluate(.init(accounts: [fresh], now: now)).accounts.first)
        #expect(exhausted.exhausted)
        #expect(exhausted.atOrBelowFloor)
        #expect(!exhausted.allowedNow)
        let latches = engine.updatedLatches(previous: [:], accounts: [fresh], now: now)
        #expect(latches[key]?.releaseAt == reset)
        let later = now.addingTimeInterval(86400)
        let held = engine.updatedLatches(previous: latches, accounts: [fresh], now: later)
        #expect(held == latches)
        let stale = try #require(engine.evaluate(.init(accounts: [fresh], latches: held, now: later)).accounts.first)
        #expect(!stale.atOrBelowFloor)
        #expect(!stale.allowedNow)
        #expect(stale.reason == .hysteresis)
        let released = engine.updatedLatches(previous: held, accounts: [fresh], now: reset)
        #expect(released.isEmpty)
        let afterReset = try #require(engine.evaluate(.init(accounts: [fresh], latches: released, now: reset)).accounts
            .first)
        #expect(afterReset.allowedNow)
        #expect(afterReset.warnings.contains(.usageUnknown))
    }
}

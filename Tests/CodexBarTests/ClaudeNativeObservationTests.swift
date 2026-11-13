import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeObservationTests {
    @Test func `native states bypass error string credential inference and forbid activation`() throws {
        let snapshot = UsageSnapshot(
            primary: .init(
                usedPercent: 20,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_900_000_000))
        let account = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Claude (Gmail)",
            isActive: true,
            canActivate: true,
            snapshot: snapshot,
            error: "token expired; re-login required",
            sourceLabel: nil,
            localLoginState: .signedIn)
        let observation = try #require(AccountObservationMapper.map(account))
        #expect(observation.credentialState == .ok)
        #expect(observation.localLoginState == .signedIn)
        #expect(!observation.canSwitchTo)
    }

    @Test func `non live local state cannot be overridden by remote or cached quota`() throws {
        let account = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "1"),
            provider: .claude,
            displayLabel: "Claude (CodeWalnut)",
            isActive: false,
            snapshot: nil,
            error: nil,
            sourceLabel: nil,
            localLoginState: .notSignedInHere)
        let observation = try #require(AccountObservationMapper.map(account))
        #expect(observation.credentialState == .unknown)
        #expect(observation.localLoginState == .notSignedInHere)
        #expect(!observation.isActive)
    }

    @Test(arguments: [ClaudeNativeReadError.missing, .denied, .timedOut, .usageUnavailable])
    func `collector credential failures remain distinct from missing usage`(
        _ issue: ClaudeNativeReadError) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { .init(identity: .init(email: "fixture@gmail.com"), state: .signedIn, issue: issue) })
        let rows = await collector.refresh(manual: true, probeSavedTokens: false)
        let row = try #require(rows.first { $0.isActive })
        let observation = try #require(AccountObservationMapper.map(row))
        #expect(observation.credentialState == (issue == .missing || issue == .denied ? .needsReauth : .ok))
    }

    @Test func `other provider observations retain their existing behavior`() throws {
        for (provider, source, id) in [
            (UsageProvider.codex, "codex", "live"),
            (.grok, "grok-home", "system"),
            (.opencodego, "opencodego-ambient", "default"),
        ] {
            let observation = try #require(AccountObservationMapper.map(
                provider: provider,
                identity: .init(source: source, opaqueID: id),
                snapshot: nil,
                error: "token expired"))
            #expect(observation.localLoginState == nil)
            #expect(observation.credentialState == .expired)
        }
    }
}

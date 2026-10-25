import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ServeClaudeUsageBackoffTests {
    @Test
    func `blocked list collection retains cached windows for CLI and serve`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let measuredAt = Date(timeIntervalSince1970: 1_792_842_000)
        let retryAt = measuredAt.addingTimeInterval(2975)
        let account = ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Fixture",
            isActive: true,
            snapshot: UsageSnapshot(
                primary: RateWindow(usedPercent: 39, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                tertiary: nil,
                updatedAt: measuredAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: "fixture@example.test",
                    accountOrganization: nil,
                    loginMethod: "claude-swap")),
            error: nil,
            sourceLabel: "claude-swap")
        ClaudeSwapRetainedUsageStore.save(
            [account], fileURL: root.appendingPathComponent("claude-swap-retained-usage.json"))
        var provider = ProviderConfig(id: .claude, enabled: true)
        provider.claudeSwapEnabled = true
        provider.claudeSwapExecutablePath = root.appendingPathComponent("must-not-run").path
        var config = try CodexBarConfig.decode(from: Data(#"""
        {"version":1,"providers":[],
         "accounts":[{"accountKey":"claude-1","provider":"claude","label":"Missing",
         "source":{"kind":"claude-swap","id":"1"}}]}
        """#.utf8))
        config.setProviderConfig(provider)
        let source = CLIAgentBarUsageSource(
            config: config,
            paths: AgentBarStatePaths(root: root),
            homes: AgentBarHomes(baseEnvironment: ["HOME": root.path], userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: false,
            collectLive: { _ in throw ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt) })
        let observations = try await source.observations()
        let retained = try #require(observations.first)
        #expect(retained.windows.first?.usedPercent == 39)
        #expect(retained.measuredAt == measuredAt)
        #expect(retained.error == "usage-unavailable")
        let missing = try #require(observations.first { $0.ref.opaqueID == "1" })
        #expect(missing.windows.isEmpty)
        #expect(missing.usageRetryAt == retryAt)
        let encoded = try AgentBarJSON.encoder().encode(retained)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["usageRetryAt"] as? String == "2026-10-24T12:29:35Z")
    }

    @Test
    func `blocked accounts without cached usage still publish the deadline`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try CodexBarConfig.decode(from: Data(#"""
        {"version":1,"providers":[{"id":"claude","enabled":true}],
         "accounts":[{"accountKey":"claude-1","provider":"claude","label":"Fixture",
         "source":{"kind":"claude-swap","id":"1"}}]}
        """#.utf8))
        let source = CLIAgentBarUsageSource(
            config: config,
            paths: AgentBarStatePaths(root: root),
            homes: AgentBarHomes(baseEnvironment: ["HOME": root.path], userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: false,
            collectLive: { _ in
                throw ClaudeOAuthFetchError.rateLimited(retryAfter: Date(timeIntervalSince1970: 1_792_844_975))
            })
        let observations = try await source.observations()
        let empty = try #require(observations.first)
        #expect(empty.windows.isEmpty)
        let json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(empty)) as? [String: Any])
        #expect(json["usageRetryAt"] as? String == "2026-10-24T12:29:35Z")
    }

    @Test
    func `direct token failures preserve retry metadata for serve without credential or network reads`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = ProviderTokenAccount(
            id: UUID(), label: "Fixture", token: "synthetic-fixture", addedAt: 0, lastUsed: nil)
        let provider = ProviderConfig(
            id: .claude,
            enabled: true,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))
        let deadline = Date(timeIntervalSince1970: 1_792_844_975)
        let source = CLIAgentBarUsageSource(
            config: CodexBarConfig(providers: [provider]),
            paths: AgentBarStatePaths(root: root),
            homes: AgentBarHomes(baseEnvironment: ["HOME": root.path, "PATH": root.path], userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: false,
            fetchUsage: { _, _ in
                ProviderFetchOutcome(
                    result: .failure(ClaudeOAuthFetchError.rateLimited(retryAfter: deadline)), attempts: [])
            })
        let observations = try await CodexCredentialFileAccess.withFixtureScope(.init(roots: [root])) {
            try await source.observations()
        }
        #expect(observations.count == 1)
        #expect(observations.first?.usageRetryAt == deadline)
        #expect(observations.first?.windows.isEmpty == true)
        #expect(observations.first?.ref.opaqueID == account.id.uuidString.lowercased())
    }
}

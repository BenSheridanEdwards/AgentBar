import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ServeClaudeUsageBackoffTests {
    @Test(arguments: [false, true])
    func `native CLI and serve retain original age and deadline with or without usage`(hasUsage: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_792_844_000)
        let measuredAt = now.addingTimeInterval(-60)
        let deadline = Date(timeIntervalSince1970: 1_792_844_975)
        let store = ClaudeNativeUsageStore(root: root)
        if hasUsage {
            try store.save(
                email: "fixture@gmail.com",
                usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: measuredAt),
                accountKey: "claude-2")
        }
        try ClaudeUsageBackoffStore(root: root).record(
            accountID: "email:fixture@gmail.com", retryAt: deadline, now: now)
        var config = CodexBarConfig(providers: [.init(id: .claude, enabled: true)])
        var mappings = ClaudeNativeAccountBindingTests.mappings
        mappings[1] = AccountMapping(
            accountKey: mappings[1].accountKey,
            provider: .claude,
            label: "Claude (Gmail)",
            source: mappings[1].source,
            email: "fixture@gmail.com")
        try config.setOpaqueSection("accounts", data: JSONEncoder().encode(mappings))
        let source = CLIAgentBarUsageSource(
            config: config,
            paths: .init(root: root),
            homes: .init(baseEnvironment: ["HOME": root.path], userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: false,
            fetchUsage: { _, _ in Issue.record("Native login cannot use the legacy token fetcher"); return .init(
                result: .failure(ClaudeNativeReadError.disabled), attempts: []) },
            claudeReader: ClaudeNativeUsageServiceTests.reader,
            nativeClaudeRefresh: {
                Issue.record("Stored backoff must gate credentials and HTTP even with fresh cached usage")
                return .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    retryAt: deadline,
                    issue: .denied)
            },
            now: { now })
        let observations = try await source.observations()
        let live = try #require(observations.first { $0.ref.opaqueID == "2" })
        #expect(live.isActive)
        #expect(live.localLoginState == .signedIn)
        #expect(live.measuredAt == (hasUsage ? measuredAt : nil))
        #expect(live.windows.isEmpty == !hasUsage)
        #expect(live.usageRetryAt == deadline)
        #expect(observations.first { $0.ref.opaqueID == "1" }?.windows.isEmpty == true)
        let json = try #require(JSONSerialization.jsonObject(
            with: AgentBarJSON.encoder().encode(live)) as? [String: Any])
        #expect(json["usageRetryAt"] as? String == "2026-10-24T12:29:35Z")
    }
}

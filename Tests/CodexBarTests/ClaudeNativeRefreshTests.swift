import AgentBarBridge
import AgentBarKit
import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeNativeRefreshTests {
    private func store(root: URL, legacyMode: String = "disabled") throws -> UsageStore {
        var provider = ProviderConfig(id: .claude, enabled: true)
        provider.claudeSwapEnabled = legacyMode != "disabled"
        provider.claudeSwapExecutablePath = "/fixture/never-execute"
        provider.claudeSwapSource = legacyMode == "tcr" ? "tcr" : "claude-swap"
        var config = CodexBarConfig(providers: [provider])
        try config.setOpaqueSection("accounts", data: JSONEncoder().encode(ClaudeNativeAccountBindingTests.mappings))
        let settings = testSettingsStore(
            suiteName: "ClaudeNativeRefreshTests",
            userDefaults: InMemoryUserDefaults(),
            config: config)
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.costUsageEnabled = false
        let store = UsageStore(
            fetcher: .init(environment: ["HOME": root.path]),
            browserDetection: .init(homeDirectory: root.path),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": root.path])
        store._test_widgetSnapshotSaveOverride = { _ in }
        return store
    }

    @Test(arguments: ["enabled", "disabled", "tcr"])
    func `app refresh publishes terminal login regardless of legacy adapter settings`(legacyMode: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root, legacyMode: legacyMode)
        let now = ClaudeNativeUsageServiceTests.now
        let reader = ClaudeNativeUsageServiceTests.reader
        store.claudeNativeCollectorOverride = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
                attested: true) },
            now: { now })
        await store.refreshClaudeSwapAccounts()
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.displayLabel == "Claude (Gmail)")
        #expect(store.snapshot(for: .claude)?.identity?.accountEmail == "fixture@gmail.com")
        #expect(store.snapshot(for: .claude)?.updatedAt == now)
        #expect(store.claudeSwapAccountSnapshots.allSatisfy { !$0.canActivate })
        #expect(NSApplication.shared.activationPolicy() != .regular)
    }

    @Test func `app manual refresh discovers identity during backoff and retains the measured age`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try self.store(root: root)
        let now = ClaudeNativeUsageServiceTests.now
        let nativeStore = ClaudeNativeUsageStore(root: root)
        try nativeStore.bind(
            accountKey: "claude-2",
            binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try nativeStore.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        let deadline = now.addingTimeInterval(300)
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: nativeStore,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                retryAt: deadline) },
            now: { now.addingTimeInterval(60) })
        await store.refreshClaudeSwapAccounts()
        let live = store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(live?.displayLabel == "Claude (Gmail)")
        #expect(live?.snapshot?.updatedAt == now)
        #expect(live?.usesLastKnownUsage == true)
        #expect(live?.usageRetryAt == deadline)
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) == nil)
    }
}

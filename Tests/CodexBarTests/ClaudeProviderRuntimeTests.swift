import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct ClaudeProviderRuntimeTests {
    @Test
    func `disabling adapter immediately clears retained accounts`() {
        let (settings, store) = self.makeStore()
        store.claudeSwapAccountSnapshots = [self.accountSnapshot()]
        store.claudeSwapLastRefreshAt = Date()
        store.claudeSwapLastError = "stale"
        store.claudeSwapDetectedVersion = "0.25.0"
        store.claudeSwapTransientState.versionProbedPath = "/stale/cswap"
        let runtime = ClaudeProviderRuntime()

        runtime.settingsDidChange(context: ProviderRuntimeContext(provider: .claude, settings: settings, store: store))

        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapLastRefreshAt == nil)
        #expect(store.claudeSwapLastError == nil)
        #expect(store.claudeSwapDetectedVersion == nil)
        #expect(store.claudeSwapTransientState.versionProbedPath == nil)
    }

    @Test
    func `disabled Claude provider does not restart adapter`() {
        let (settings, store) = self.makeStore()
        settings.claudeSwapExecutablePath = "/path/to/cswap"
        settings.claudeSwapEnabled = true
        let runtime = ClaudeProviderRuntime()
        let context = ProviderRuntimeContext(provider: .claude, settings: settings, store: store)

        runtime.stop(context: context)
        runtime.settingsDidChange(context: context)

        #expect(!store.isEnabled(.claude))
        #expect(store.claudeSwapRefreshTask == nil)
    }

    @Test
    func `late adapter result is rejected after executable path changes`() async throws {
        let (settings, store) = self.makeStore()
        let executable = try self.makeFakeExecutable()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = executable
        settings.claudeSwapEnabled = true

        let refresh = Task { @MainActor in
            await store.refreshClaudeSwapAccounts()
        }
        try await Task.sleep(for: .milliseconds(100))
        settings.claudeSwapExecutablePath = "/new/path/to/cswap"
        await refresh.value

        #expect(store.claudeSwapAccountSnapshots.isEmpty)
        #expect(store.claudeSwapLastRefreshAt == nil)
    }

    @Test
    func `account activation gives manual login guidance without starting a task`() {
        let (_, store) = self.makeStore()
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        var progressUpdates = 0
        store.switchClaudeSwapAccount(accountID, progressDidChange: { progressUpdates += 1 })
        #expect(store.claudeSwapTransientState.task == nil)
        #expect(store.claudeSwapTransientState.switchingAccountID == nil)
        #expect(store.claudeSwapTransientState.lastError == L(ClaudeNativePresentation.manualLoginRequired))
        #expect(store.claudeSwapTransientState.lastErrorAccountID == accountID)
        #expect(progressUpdates == 1)
    }

    @Test
    func `non actionable account cannot start credential transaction`() throws {
        let (settings, store) = self.makeStore()
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        settings.claudeSwapExecutablePath = "/path/to/cswap"
        settings.claudeSwapEnabled = true
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        store.claudeSwapAccountSnapshots = [ProviderAccountUsageSnapshot(
            id: accountID,
            provider: .claude,
            displayLabel: "expired@example.com",
            isActive: false,
            canActivate: false,
            snapshot: nil,
            error: "Token expired",
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)]

        store.switchClaudeSwapAccount(accountID)

        #expect(store.claudeSwapTransientState.task == nil)
    }

    @Test
    func `manual login guidance stays scoped to the requested account`() {
        let (_, store) = self.makeStore()
        let accountID = ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "2")
        var progressUpdates = 0
        store.switchClaudeSwapAccount(accountID, progressDidChange: { progressUpdates += 1 })
        #expect(store.claudeSwapTransientState.task == nil)
        #expect(store.claudeSwapTransientState.switchingAccountID == nil)
        #expect(store.claudeSwapTransientState.lastError == L(ClaudeNativePresentation.manualLoginRequired))
        #expect(store.claudeSwapTransientState.lastErrorAccountID == accountID)
        #expect(progressUpdates == 1)
    }

    private func makeStore() -> (SettingsStore, UsageStore) {
        let settings = testSettingsStore(
            suiteName: "ClaudeProviderRuntimeTests-\(UUID().uuidString)",
            userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        return (settings, store)
    }

    private func accountSnapshot() -> ProviderAccountUsageSnapshot {
        ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: ClaudeSwapAccountProjection.sourceName, opaqueID: "1"),
            provider: .claude,
            displayLabel: "account@example.com",
            isActive: false,
            snapshot: nil,
            error: "Token expired",
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)
    }

    private func makeFakeExecutable() throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("cswap")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo 'cswap 0.16.0'
          exit 0
        fi
        sleep 0.3
        cat <<'EOF'
        {"schemaVersion":1,"activeAccountNumber":1,"accounts":[
          {"number":1,"email":"a@b.c","active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":12.5}}}
        ]}
        EOF
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }
}

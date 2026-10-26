import Testing

@MainActor
struct ClaudeSwapSwitchReconciliationTests {
    @Test(arguments: ["enabled", "disabled", "tcr"])
    func `native observation replaces activation and reconciliation`(mode: String) async throws {
        try await ClaudeNativeRefreshTests()
            .`app refresh publishes terminal login regardless of legacy adapter settings`(legacyMode: mode)
    }
}

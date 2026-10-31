import Testing
@testable import CodexBarCore

/// Saved OAuth/CLI modes now select native read-only login instead of imported token or owner-CLI recovery.
struct ClaudeOAuthUpgradeCompatibilityTests {
    @Test(arguments: [ProviderSourceMode.auto, .oauth, .cli])
    func `persisted auto OAuth and CLI source modes route to native Claude Code login`(mode: ProviderSourceMode) async {
        await ClaudeNativeRoutingTests()
            .expectRoute(runtime: .cli, mode: mode, selectedAccount: false)
    }

    @Test func `expiry remains terminal owned and rejected generations remain inert`() async throws {
        try await ClaudeNativeUsageServiceTests().`expired and missing expiry cause zero HTTP requests`()
        try await ClaudeNativeUsageServiceTests()
            .`a rejected generation waits without more HTTP until Claude Code replaces its access token`()
    }
}

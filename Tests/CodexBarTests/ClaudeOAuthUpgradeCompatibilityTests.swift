import Testing
@testable import CodexBarCore

/// Saved OAuth/CLI modes now select native read-only login instead of imported token or owner-CLI recovery.
struct ClaudeOAuthUpgradeCompatibilityTests {
    @Test(arguments: [ProviderSourceMode.auto, .oauth, .cli])
    func `persisted source modes cannot reach rotating credentials or owner CLI`(mode: ProviderSourceMode) async {
        await ClaudeNativeRoutingTests()
            .`ambient automatic OAuth CLI and recovery routes select only native observation`(mode)
    }

    @Test func `expiry remains terminal owned and rejected generations remain inert`() async throws {
        try await ClaudeNativeUsageServiceTests().`expired and missing expiry cause zero HTTP requests`()
        try await ClaudeNativeUsageServiceTests()
            .`a rejected generation waits without more HTTP until Claude Code replaces its access token`()
    }
}

import Testing

@MainActor
struct ClaudeSwapSwitchErrorTimingTests {
    @Test
    func `native observation replaces activation and reconciliation`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }
}

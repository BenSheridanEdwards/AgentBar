import Testing

/// Successful credential activation was replaced by terminal-owned login.
struct ClaudeSwapSwitcherTests {
    @Test(arguments: 0..<16)
    func `legacy machine and agent targets refuse before any transaction`(mode: Int) async throws {
        try await ClaudeNativeSwitchTests()
            .`explicit recommended dry run applied and forced Claude switches refuse before side effects`(mode: mode)
    }

    @Test func `direct legacy adapter cannot activate credentials`() async throws {
        try await ClaudeNativeSwitchTests().`direct adapter refuses even when legacy settings enable switching`()
    }
}

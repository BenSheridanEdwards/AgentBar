import Testing

struct CLIUsageClaudeSwapTests {
    @Test func `legacy usage integration consumes native inventory without fallback`() async {
        await ClaudeNativeCLIUsageTests().`cards use native inventory without an external adapter or ambient fallback`()
    }

    @Test func `usage keeps terminal refresh state and original measurement age`() {
        ClaudeNativeCLIUsageTests().`native card text keeps login state separate from retained age and retry deadline`()
    }
}

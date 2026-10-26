import Testing
@testable import CodexBar

@MainActor
struct ClaudeSwapSettingsPlacementTests {
    @Test func `Claude settings expose terminal guidance without activation or adapter controls`() throws {
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ClaudeNative-settings")
        let context = fixture.settingsContext(provider: .claude)
        let implementation = ClaudeProviderImplementation()
        #expect(!implementation.supportsLoginFlow)
        #expect(implementation.settingsToggles(context: context).isEmpty)
        #expect(implementation.settingsFields(context: context).isEmpty)
        #expect(implementation.settingsPickers(context: context).isEmpty)
        let guidance = try #require(implementation.settingsActions(context: context).first)
        #expect(guidance.actions.isEmpty)
        #expect(guidance.subtitle.contains("claude /login") == true)
        for retired in ["cswap", "claude-swap", "CodexBar"] {
            #expect(guidance.title.contains(retired) == false)
            #expect(guidance.subtitle.contains(retired) != true)
        }
    }
}

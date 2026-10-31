import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension ProviderSettingsDescriptorTests {
    @Test
    func `Claude desktop cookie source defaults off and persists independently of credentials`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-claude-desktop")
        let context = fixture.settingsContext(provider: .claude)
        #expect(ClaudeProviderImplementation().settingsToggles(context: context).isEmpty)
        #expect(ClaudeProviderImplementation().settingsPickers(context: context).isEmpty)
        #expect(!fixture.settings.claudeDesktopCookiesEnabled)
        fixture.settings.claudeDesktopCookiesEnabled = true
        #expect(fixture.settings.configSnapshot.providerConfig(for: .claude)?.claudeDesktopCookiesEnabled == true)
        #expect(fixture.settings.claudeSettingsSnapshot(tokenOverride: nil).desktopCookiesEnabled)
        let config = try #require(fixture.settings.configSnapshot.providerConfig(for: .claude))
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.claudeDesktopCookiesEnabled == true)
        let contribution = try #require(ClaudeProviderDescriptor.descriptor.settingsSection.credentialContribution(
            context: ProviderCredentialSettingsContext(config: config, account: nil)))
        #expect(ProviderSettingsSnapshot(contributions: [contribution]).claude?.desktopCookiesEnabled == true)
    }

    @Test
    func `Claude native login instructions are localized and have no app login action`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-native-login")
        let descriptors = CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hant") {
            ClaudeProviderImplementation().settingsActions(context: fixture.settingsContext(provider: .claude))
        }
        let descriptor = try #require(descriptors.first)
        #expect(descriptor.id == "claude-native-login")
        #expect(descriptor.subtitle == CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hant") {
            L("Log in with claude /login in Terminal. Agent Bar observes that login automatically.")
        })
        #expect(descriptor.actions.isEmpty)
        #expect(!ClaudeProviderImplementation().supportsLoginFlow)
    }
}

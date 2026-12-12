import Testing
@testable import CodexBar

@MainActor
struct LegacyCredentialRefreshRecoveryTests {
    @Test
    func `Agent Bar disables legacy credential recovery`() {
        #expect(CodexBarConfigMigrator.legacySecretSources(stores: nil).isEmpty)
    }
}

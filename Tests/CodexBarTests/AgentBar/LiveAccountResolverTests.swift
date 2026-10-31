import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct LiveAccountResolverTests {
    @Test(arguments: [false, true])
    func `Codex resolves the managed runtime identity or unmatched system home`(managed: Bool) async throws {
        let fixture = try ResolverFixture()
        defer { fixture.container.tearDown() }
        _ = try fixture.container.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "acct-live")
        let target = try fixture.container.createManagedAccount(
            persistedEmail: "stale@example.com", authEmail: "live@example.com", authAccountID: "acct-live")
        try fixture.container.persistAccounts(managed ? [target] : [])
        let mappings = [
            fixture.mapping("codex-1", .codex, .codexManaged, target.id.uuidString),
            fixture.mapping("codex-2", .codex, .codexSystem, "live"),
        ]

        let result = await fixture.resolver().liveAccounts(mappings: mappings)

        #expect(result == [.codex: AccountKey(rawValue: managed ? "codex-1" : "codex-2")!])
    }

    @Test(arguments: [false, true])
    func `missing or malformed Codex live auth does not invent an active account`(malformed: Bool) async throws {
        let fixture = try ResolverFixture()
        defer { fixture.container.tearDown() }
        if malformed {
            try Data("{}".utf8).write(to: fixture.container.liveHomeURL.appendingPathComponent("auth.json"))
        }
        let result = await fixture.resolver().liveAccounts(mappings: [
            fixture.mapping("codex-1", .codex, .codexSystem, "live"),
        ])

        #expect(result.isEmpty)
    }

    @Test
    func `Claude resolves native identity through its matching binding without invoking the adapter`() async throws {
        let fixture = try ResolverFixture()
        defer { fixture.container.tearDown() }
        let config = try fixture.claudeConfig()
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@example.com"}}"#.utf8)
            .write(to: fixture.container.rootURL.appendingPathComponent(".claude.json"))
        let nativeStore = ClaudeNativeUsageStore(root: fixture.container.rootURL.appendingPathComponent("native"))
        try nativeStore.bind(
            accountKey: "claude-2", binding: .init(email: "fixture@example.com", source: "claude-swap:2"))
        let result = await fixture.resolver(claude: config, nativeStore: nativeStore).liveAccounts(mappings: [
            fixture.mapping("claude-1", .claude, .claudeSwap, "1"),
            fixture.mapping("claude-2", .claude, .claudeSwap, "2"),
        ])
        #expect(try result == [.claude: #require(AccountKey(rawValue: "claude-2"))])
        #expect(!FileManager.default.fileExists(atPath: fixture.container.rootURL.appendingPathComponent("argv").path))
    }

    @Test
    func `unmapped and unknown native Claude identities never invoke the adapter`() async throws {
        let fixture = try ResolverFixture()
        defer { fixture.container.tearDown() }
        let config = try fixture.claudeConfig()
        try Data(#"{"oauthAccount":{"emailAddress":"unknown@example.com"}}"#.utf8)
            .write(to: fixture.container.rootURL.appendingPathComponent(".claude.json"))
        #expect(await fixture.resolver(claude: config).liveAccounts(mappings: []).isEmpty)
        let mapping = fixture.mapping("claude-1", .claude, .claudeSwap, "1")
        #expect(await fixture.resolver(claude: config).liveAccounts(mappings: [mapping]).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.container.rootURL.appendingPathComponent("argv").path))
    }

    @Test
    func `Grok resolves its injected system home without borrowing another provider identity`() async throws {
        let fixture = try ResolverFixture()
        defer { fixture.container.tearDown() }
        let home = fixture.container.rootURL.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let auth = #"{"https://auth.x.ai::fixture":{"key":"synthetic-token","user_id":"grok-owner"}}"#
        try Data(auth.utf8).write(to: home.appendingPathComponent("auth.json"))
        let result = await fixture.resolver().liveAccounts(mappings: [
            fixture.mapping("grok-1", .grok, .grokSystem, "live"),
            fixture.mapping("codex-1", .codex, .codexSystem, "live"),
            fixture.mapping("opencodego", .opencodego, .opencodegoAmbient, "default"),
        ])

        #expect(try result == [.grok: #require(AccountKey(rawValue: "grok-1"))])
    }
}

@MainActor
private struct ResolverFixture {
    let container: CodexAccountPromotionTestContainer

    init() throws {
        self.container = try CodexAccountPromotionTestContainer(
            suiteName: "live-resolver-\(UUID().uuidString)",
            liveHomeName: ".codex")
    }

    func mapping(
        _ key: String, _ provider: AccountProvider, _ source: AccountSourceKind, _ id: String) -> AccountMapping
    {
        AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: provider,
            label: key,
            source: AccountSourceRef(kind: source, id: id))
    }

    func resolver(
        claude: ProviderConfig? = nil,
        nativeStore: ClaudeNativeUsageStore? = nil) -> LiveAccountResolver
    {
        LiveAccountResolver(
            codexStore: self.container.fileStore,
            grokStore: FileManagedGrokAccountStore(
                fileURL: self.container.rootURL.appendingPathComponent("managed-grok-accounts.json")),
            claudeConfig: claude,
            homes: AgentBarHomes(
                baseEnvironment: ["HOME": self.container.rootURL.path, "CODEX_HOME": self.container.liveHomeURL.path],
                userHome: self.container.rootURL),
            claudeNativeStore: nativeStore)
    }

    func claudeConfig() throws -> ProviderConfig {
        let executable = self.container.rootURL.appendingPathComponent("fake-cswap")
        let script = #"""
        #!/bin/sh
        printf '%s\n' "$@" > "$HOME/argv"
        [ "$#" = 2 ] && [ "$1" = --list ] && [ "$2" = --json ] || exit 2
        printf '%s\n' '{"schemaVersion":1,"activeAccountNumber":2,"accounts":[
          {"number":2,"email":"fixture@example.com","active":true,"usageStatus":"ok","usage":{}}
        ]}'
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var config = ProviderConfig(id: .claude)
        config.claudeSwapEnabled = true
        config.claudeSwapExecutablePath = "~/fake-cswap"
        return config
    }
}

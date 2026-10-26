import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeDebugDiagnosticsTests {
    @Test
    func `debug log reports native source and Terminal login guidance`() async {
        let text = await Self.log(environment: [:])
        #expect(text.contains("source=Claude Code"))
        #expect(text.contains("Log in with claude /login in Terminal"))
        #expect(!text.contains("planner_"))
    }

    @Test
    func `debug log reports undetermined login without a native home`() async {
        let text = await Self.log(environment: [:])
        #expect(text.contains("loginDetermined=false"))
        #expect(!text.contains("planner_selected="))
    }

    @Test
    func `debug Claude dump returns recorded parse dumps`() async {
        await ClaudeStatusProbe._replaceDumpsForTesting([
            "dump one",
            "dump two",
        ])

        let store = await MainActor.run {
            UsageStore(
                fetcher: UsageFetcher(),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: SettingsStore(
                    userDefaults: UserDefaults(),
                    configStore: testConfigStore(suiteName: "ClaudeDebugDiagnosticsTests-\(UUID().uuidString)"),
                    zaiTokenStore: NoopZaiTokenStore()))
        }
        let text = await store.debugClaudeDump()

        #expect(text.contains("dump one"))
        #expect(text.contains("dump two"))
        #expect(!text.contains("planner_order="))
        await ClaudeStatusProbe._replaceDumpsForTesting([])
    }

    @Test
    func `debug log never invokes the CLI usage probe`() async {
        let text = await ClaudeStatusProbe.withFetchOverrideForTesting { _, _, _ in
            Issue.record("Diagnostics must not invoke the CLI usage probe")
            throw ClaudeStatusProbeError.timedOut
        } operation: {
            await Self.log(environment: [:])
        }
        #expect(text.contains("source=Claude Code"))
    }

    @Test
    func `debug log does not request credentials for a user initiated action`() async {
        let text = await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await Self.log(environment: [:])
        }
        #expect(text.contains("loginDetermined=false"))
        #expect(!text.contains("hasOAuthCredentials="))
        #expect(!text.contains("oauthCredentialSource="))
    }

    @Test
    func `debug log follows native identity file changes`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = ["HOME": root.path, "CLAUDE_CONFIG_DIR": root.path]
        #expect(await Self.log(environment: environment).contains("loginDetermined=false"))
        let config = root.appendingPathComponent(".claude.json")
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@example.com"}}"#.utf8).write(to: config)
        #expect(await Self.log(environment: environment).contains("loginDetermined=true"))
        try FileManager.default.removeItem(at: config)
        #expect(await Self.log(environment: environment).contains("loginDetermined=false"))
    }

    private static func log(environment: [String: String]) async -> String {
        await UsageStore.debugClaudeLog(
            browserDetection: BrowserDetection(cacheTTL: 0),
            configuration: .init(
                runtime: .app,
                sourceMode: .auto,
                environment: environment,
                webExtrasEnabled: false,
                usageDataSource: .auto,
                cookieSource: .off,
                cookieHeader: "",
                keepCLISessionsAlive: false))
    }
}

import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeNativeCLIAccountsTests {
    @Test(arguments: [false, true])
    func `CLI live and cached SSH accounts use app usage matched to the live email`(_ cached: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AgentBarStatePaths(root: root.appendingPathComponent("state"))
        let store = ClaudeNativeUsageStore(root: paths.root)
        let now = ClaudeNativeUsageServiceTests.now
        try store.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try store.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        var provider = ProviderConfig(id: .claude, enabled: true)
        provider.claudeSwapEnabled = true
        provider.claudeSwapExecutablePath = "/fixture/never-execute"
        var config = CodexBarConfig(providers: [provider])
        try config.setOpaqueSection("accounts", data: JSONEncoder().encode(ClaudeNativeAccountBindingTests.mappings))
        let source = CLIAgentBarUsageSource(
            config: config,
            paths: paths,
            homes: .init(
                baseEnvironment: ["HOME": root.path, "SSH_CONNECTION": "fixture"],
                userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: cached,
            claudeReader: .init(readFile: { _ in
                Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
            }),
            nativeClaudeRefresh: { .init(
                identity: .init(email: "fixture@gmail.com"),
                state: .signedIn,
                issue: .denied) },
            now: { now })
        let rows = try await source.observations()
        let gmail = try #require(rows.first { $0.ref.opaqueID == "2" })
        #expect(gmail.localLoginState == .signedIn)
        #expect(gmail.credentialState == .ok)
        #expect(gmail.windows.first?.usedPercent == 25)
        #expect(gmail.measuredAt == now)
        #expect(rows.first { $0.ref.opaqueID == "1" }?.localLoginState == .notSignedInHere)
        let clock = ClaudeNativeSwitchClock()
        let registry = try InMemoryAgentRegistryStore(
            machine: #require(.init(rawValue: "fixture")),
            policy: .init(),
            clock: clock)
        let service = AgentBarService(
            config: .init(accounts: ClaudeNativeAccountBindingTests.mappings),
            dependencies: .init(usage: source, registry: registry, clock: clock))
        let list = try await service.accounts()
        #expect(list.accounts.first { $0.accountKey?.rawValue == "claude-2" }?.isActive == true)
        let status = try await service.usage()
        #expect(status.accounts.first { $0.accountKey?.rawValue == "claude-2" }?.allowedNow == true)
        let recommend = try await service.recommend(role: .planner)
        let encoded = try #require(String(bytes: JSONEncoder().encode(recommend), encoding: .utf8))
        #expect(encoded.contains("claude-2"))
        #expect(!encoded.contains("credential-needs-reauth"))
    }
}

extension ClaudeNativeCLIAccountsTests {
    @Test func `CLI scoping preserves the absence of the Claude config directory`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = CLIAgentBarUsageSource(
            config: .init(providers: []),
            paths: .init(root: root),
            homes: .init(baseEnvironment: ["HOME": root.path], userHome: root),
            configURL: root.appendingPathComponent("config.json"),
            cached: true)
        #expect(source.scopedEnvironment()["CLAUDE_CONFIG_DIR"] == nil)
    }
}

extension ClaudeNativeCLIAccountsTests {
    @Test @MainActor
    func `live resolver identifies the native login over SSH without a keychain or adapter`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
            .write(to: root.appendingPathComponent(".claude.json"))
        let store = ClaudeNativeUsageStore(root: root.appendingPathComponent("state"))
        try store.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        let resolver = LiveAccountResolver(
            codexStore: .init(fileURL: root.appendingPathComponent("codex.json")),
            grokStore: FileManagedGrokAccountStore(fileURL: root.appendingPathComponent("grok.json")),
            homes: .init(baseEnvironment: ["HOME": root.path, "SSH_CONNECTION": "fixture"], userHome: root),
            claudeNativeStore: store)
        #expect(await resolver.liveAccounts(mappings: ClaudeNativeAccountBindingTests.mappings)[.claude]?
            .rawValue == "claude-2")
    }
}

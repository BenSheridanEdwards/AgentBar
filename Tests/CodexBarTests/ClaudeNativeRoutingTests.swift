import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRoutingTests {
    @Test(arguments: [ProviderSourceMode.auto, .oauth, .cli])
    func `ambient automatic OAuth CLI and recovery routes select only native observation`(
        _ mode: ProviderSourceMode) async
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let environment = ["HOME": root.path, "PATH": "/fixture", "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"]
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: mode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: .make(claude: .init(
                usageDataSource: .auto,
                webExtrasEnabled: false,
                cookieSource: .off,
                manualCookieHeader: nil)),
            fetcher: .init(environment: environment),
            claudeFetcher: ClaudeNativeNeverLaunchFetcher(),
            browserDetection: .init(homeDirectory: root.path),
            tokenAccountTokenUpdater: { _, _, _ in
                Issue.record("Native observation must not update credentials")
            },
            claudeOwnerCLIRecoveryOnly: mode == .cli)
        let strategies = await ClaudeProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.native-login"])
    }
}

private struct ClaudeNativeNeverLaunchFetcher: ClaudeUsageFetching {
    func loadLatestUsage(model: String) async throws -> ClaudeUsageSnapshot {
        Issue.record("Native observation must never launch Claude")
        throw ClaudeNativeReadError.disabled
    }

    func debugRawProbe(model: String) async -> String { Issue.record("No probe"); return "" }
    func detectVersion() -> String? { Issue.record("No version probe"); return nil }
}

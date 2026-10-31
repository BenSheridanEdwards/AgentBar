import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRoutingTests {
    @Test(arguments: [ProviderRuntime.app, .cli], [ProviderSourceMode.auto, .oauth, .web, .cli, .api])
    func `source selects native login except explicit admin API`(
        runtime: ProviderRuntime,
        mode: ProviderSourceMode) async
    {
        await self.expectRoute(runtime: runtime, mode: mode, selectedAccount: false)
    }

    @Test(arguments: [ProviderRuntime.app, .cli], [ProviderSourceMode.auto, .oauth, .web, .cli, .api])
    func `selected token account decides routing and malformed credentials fail closed`(
        runtime: ProviderRuntime,
        mode: ProviderSourceMode) async
    {
        for credential in ["admin", "oauth", "web", "malformed"] {
            await self.expectRoute(runtime: runtime, mode: mode, selectedAccount: true, credential: credential)
        }
    }

    func expectRoute(
        runtime: ProviderRuntime,
        mode: ProviderSourceMode,
        selectedAccount: Bool,
        credential: String = "oauth") async
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var environment = [
            "HOME": root.path,
            "PATH": "/fixture",
            "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1",
            ClaudeOAuthCredentialsStore.environmentTokenKey: "sk-ant-oat-fixture",
        ]
        if selectedAccount {
            environment.removeValue(forKey: ClaudeOAuthCredentialsStore.environmentTokenKey)
            if credential == "oauth" {
                environment[ClaudeOAuthCredentialsStore.environmentTokenKey] = "sk-ant-oat-selected"
            } else if credential == "admin" {
                environment[ClaudeAdminAPISettingsReader.adminAPIKeyEnvironmentKey] = "sk-ant-admin-selected"
            }
        }
        let context = ProviderFetchContext(
            runtime: runtime,
            sourceMode: mode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: .make(claude: .init(
                usageDataSource: selectedAccount && credential == "web" ? .web : .oauth,
                webExtrasEnabled: false,
                cookieSource: selectedAccount && credential == "web" ? .manual : .off,
                manualCookieHeader: selectedAccount && credential == "web" ? "sessionKey=sk-ant-selected" : nil)),
            fetcher: .init(environment: environment),
            claudeFetcher: ClaudeNativeNeverLaunchFetcher(),
            browserDetection: .init(homeDirectory: root.path),
            selectedTokenAccountID: selectedAccount ? UUID() : nil,
            tokenAccountTokenUpdater: { _, _, _ in
                Issue.record("Native observation must not update credentials")
            })
        let strategies = await ClaudeProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        if selectedAccount {
            let expected: [String] = switch credential {
            case "admin": ["claude.admin-api"]
            case "oauth": ["claude.oauth"]
            case "web": ["claude.web"]
            default: []
            }
            #expect(strategies.map(\.id) == expected)
            if credential == "malformed" {
                let outcome = await ClaudeProviderDescriptor.descriptor.fetchOutcome(context: context)
                #expect(outcome.attempts.isEmpty)
                guard case let .failure(error as ProviderFetchError) = outcome.result,
                      case .noAvailableStrategy(.claude) = error
                else {
                    Issue.record("Expected unreadable selected credentials to fail closed")
                    return
                }
            }
        } else {
            #expect(strategies.map(\.id) == [mode == .api ? "claude.admin-api" : "claude.native-login"])
        }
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

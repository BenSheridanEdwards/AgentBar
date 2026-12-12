import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct DashboardClaudeSwapCollectionTests {
    @Test(arguments: [false, true], [false, true])
    func `serve uses native rows and live selection regardless of retired adapter flags`(
        adapterEnabled: Bool, expanded: Bool) async throws
    {
        var provider = ProviderConfig(id: .claude, enabled: true)
        provider.claudeSwapEnabled = adapterEnabled
        let config = CodexBarConfig(providers: [provider])
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let rows = [false, true].enumerated().map { index, active in
            ProviderAccountUsageSnapshot(
                id: .init(source: "claude-swap", opaqueID: String(index + 1)),
                provider: .claude,
                displayLabel: index == 0 ? "Claude (CodeWalnut)" : "Claude (Gmail)",
                isActive: active,
                snapshot: active ? UsageSnapshot(
                    primary: .init(
                        usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                    secondary: nil,
                    updatedAt: now) : nil,
                error: nil,
                sourceLabel: "Claude Code",
                localLoginState: active ? .signedIn : .notSignedInHere)
        }
        let operations = CLIServeOperationCoordinator<UsageCommandOutput>()
        let context = ServeUsageContext(
            config: config,
            configFingerprint: "native-fixture-\(adapterEnabled)-\(expanded)",
            refreshInterval: 0,
            // Account selection is independent of elapsed time; CLIServeTimeoutTests covers deadlines.
            providerTimeout: nil,
            providerDeadline: nil,
            providerOperations: operations,
            includeAllCodexAccounts: expanded,
            includeAllAccounts: expanded,
            persistCLISessions: false)
        let factory: @Sendable (CodexBarConfig) async -> [ProviderAccountUsageSnapshot] = { _ in rows }
        let output = try await CodexBarCLI.serveUsageOutput(
            selection: .custom([.claude]),
            context: context,
            fetchUsage: { provider, tokenContext, command, publish in
                await CodexBarCLI.$nativeClaudeAccountsOverride.withValue(factory) {
                    await CodexBarCLI.fetchUsageOutputs(
                        provider: provider,
                        status: nil,
                        tokenContext: tokenContext,
                        command: command,
                        publishPartial: publish)
                }
            })
        #expect(output.payload.count == (expanded ? 2 : 1))
        #expect(output.payload.last?.dashboardAccount?.active == true)
        #expect(output.payload.last?.usage?.updatedAt == now)
        #expect(output.payload.allSatisfy { $0.source == "Claude Code" })
        #expect(output.payload.last?.localLoginState == .signedIn)
        #expect(await operations.snapshot().operationCount == 0)
    }
}

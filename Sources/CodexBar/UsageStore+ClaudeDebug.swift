import CodexBarCore
import Foundation
import SweetCookieKit

@MainActor
extension UsageStore {
    func debugClaudeDump() async -> String {
        await ClaudeStatusProbe.latestDumps()
    }
}

extension UsageStore {
    struct ClaudeDebugLogConfiguration {
        let runtime: CodexBarCore.ProviderRuntime
        let sourceMode: ProviderSourceMode
        @ProcessEnvironment private(set) var environment: [String: String]
        let webExtrasEnabled: Bool
        let usageDataSource: ClaudeUsageDataSource
        let cookieSource: ProviderCookieSource
        let cookieHeader: String
        let keepCLISessionsAlive: Bool
    }

    static func debugClaudeLog(
        browserDetection _: BrowserDetection,
        configuration: ClaudeDebugLogConfiguration) async -> String
    {
        let identity = try? ClaudeNativeLoginReader().readIdentity(environment: configuration.environment)
        return "source=Claude Code\nloginDetermined=\(identity != nil)\n"
            + "Log in with claude /login in Terminal"
    }
}

import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLICardsClaudeSwapTests {
    @Test
    func `CLI retry deadline has a stable UTC date and time`() throws {
        let deadline = try #require(ISO8601DateFormatter().date(from: "2026-07-26T12:34:00Z"))
        #expect(CLIClaudeUsageBackoff.retryDescription(deadline, hasUsage: true) ==
            "Stale · retrying at 2026-07-26 12:34 UTC")
        #expect(CLIClaudeUsageBackoff.retryDescription(deadline, hasUsage: false) ==
            "Rate limited · retrying at 2026-07-26 12:34 UTC")
    }

    private actor InvocationCounter {
        private(set) var value = 0

        func increment() {
            self.value += 1
        }
    }

    private struct AdapterError: LocalizedError, Sendable {
        let text: String
        var errorDescription: String? {
            self.text
        }
    }

    private func ambientOutput(failed: Bool = false) -> UsageCommandOutput {
        var output = UsageCommandOutput()
        output.cards = [CLICardModel(
            provider: .claude,
            title: "Ambient Claude",
            sourceLabel: "oauth",
            planBadge: "Max",
            accountLine: "ambient@example.com",
            infoLines: [],
            metrics: [CLICardMetric(label: "Session", remainingPercent: 50, resetText: nil)],
            extraLines: [],
            statusLine: nil)]
        if failed {
            output.cardFailures = [CLICardFailure(provider: .claude, accountLabel: nil, message: "ambient failed")]
            output.exitCode = .failure
        }
        return output
    }

    private func renderOptions(status: ProviderStatusPayload? = nil) -> CLIClaudeSwapCardsRenderOptions {
        CLIClaudeSwapCardsRenderOptions(
            status: status,
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func row(
        number: Int,
        active: Bool = false,
        status: ClaudeSwapUsageStatus = .ok,
        email: String? = nil,
        hasUsage: Bool = true) -> ClaudeSwapAccountRow
    {
        ClaudeSwapAccountRow(
            number: number,
            email: email ?? "account-\(number)@example.com",
            isActive: active,
            usageStatus: status,
            fiveHour: hasUsage ? ClaudeSwapUsageWindow(usedPercent: Double(number * 10), resetsAt: nil) : nil,
            sevenDay: nil)
    }

    @Test
    func `configured executable path strips surrounding quotes`() {
        for rawPath in ["  \"/tmp/cswap\"  ", "  '/tmp/cswap'  "] {
            var config = ProviderConfig(id: .claude)
            config.claudeSwapExecutablePath = rawPath
            #expect(CLIClaudeSwapCards.executablePath(from: config) == "/tmp/cswap")
        }
        #expect(CLIClaudeSwapCards.executablePath(from: nil).isEmpty)
    }

    @Test
    func `single account config is backward compatible and round trips opt in`() throws {
        let legacyData = Data(#"{"id":"claude"}"#.utf8)
        let legacy = try JSONDecoder().decode(ProviderConfig.self, from: legacyData)
        #expect(legacy.claudeSwapShowSingleAccount != true)

        var enabled = ProviderConfig(id: .claude)
        enabled.claudeSwapShowSingleAccount = true
        let encoded = try JSONEncoder().encode(enabled)
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: encoded)
        #expect(decoded.claudeSwapShowSingleAccount == true)
    }

    @Test(arguments: [ProviderSourceMode.auto, .web, .cli, .oauth])
    func `native cards ignore obsolete integration and account selection flags`(mode: ProviderSourceMode) {
        for enabled in [false, true] {
            for selected in [false, true] {
                #expect(CLIClaudeSwapCards.isEligible(
                    provider: .claude,
                    integrationEnabled: enabled,
                    hasExplicitAccountSelection: selected,
                    sourceModeOverride: mode))
            }
        }
        #expect(!CLIClaudeSwapCards.isEligible(
            provider: .claude,
            integrationEnabled: true,
            hasExplicitAccountSelection: false,
            sourceModeOverride: .api))
        #expect(!CLIClaudeSwapCards.isEligible(
            provider: .codex,
            integrationEnabled: true,
            hasExplicitAccountSelection: false,
            sourceModeOverride: nil))
    }
}

import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeNativeCLIUsageTests {
    @Test func `cards use native inventory without an external adapter or ambient fallback`() async {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Claude (Gmail)",
            accountEmail: "fixture@gmail.com",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let factory: @Sendable (CodexBarConfig) async -> [ProviderAccountUsageSnapshot] = { _ in [row] }
        let output = await CodexBarCLI.$nativeClaudeAccountsOverride.withValue(factory) {
            await CLIClaudeSwapCards.fetch(
                eligible: true,
                executablePath: "/fixture/never-execute",
                showSingleAccount: true,
                renderOptions: .init(
                    status: nil,
                    useColor: false,
                    resetStyle: .countdown,
                    weeklyWorkDays: nil,
                    now: now),
                ambientFetch: { Issue.record("Native Claude cards cannot fall back to ambient loading"); return .init()
                },
                accountListReader: { _ in
                    Issue.record("Native Claude cards cannot run an adapter"); throw ClaudeNativeReadError.disabled
                },
                config: .init(providers: [.init(id: .claude, enabled: true)]))
        }
        #expect(output.cards.count == 1)
        #expect(output.cards.first?.accountLine == "Claude (Gmail)")
        #expect(output.cards.first?.sourceLabel == "Claude Code")
    }

    @Test func `native card text keeps login state separate from retained age and retry deadline`() {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Claude (Gmail)",
            isActive: true,
            usesLastKnownUsage: true,
            usageRetryAt: now.addingTimeInterval(180),
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now.addingTimeInterval(-60)),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedInAwaitingRefresh)
        let card = CLICardsRenderer.makeClaudeSwapCard(
            account: row,
            renderOptions: .init(
                status: nil,
                useColor: false,
                resetStyle: .countdown,
                weeklyWorkDays: nil,
                now: now))
        let text = card.infoLines.joined(separator: " ") + " " + card.extraLines.joined(separator: " ")
        #expect(text.contains("Signed in · usage updates after Claude Code refreshes its login"))
        #expect(text.contains("retrying at"))
    }
}

extension ClaudeNativeCLIUsageTests {
    @Test func `native card without a measurement shows neutral retry and separate signed in state`() {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "Claude (Gmail)",
            isActive: true,
            usageRetryAt: now.addingTimeInterval(180),
            snapshot: nil,
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let card = CLICardsRenderer.makeClaudeSwapCard(
            account: row,
            renderOptions: .init(
                status: nil,
                useColor: false,
                resetStyle: .countdown,
                weeklyWorkDays: nil,
                now: now))
        let text = card.infoLines.joined(separator: " ")
        #expect(text.contains("Signed in on this Mac"))
        #expect(text.contains("Usage unavailable · retrying at"))
    }
}

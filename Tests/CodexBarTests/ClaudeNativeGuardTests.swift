import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeNativeGuardTests {
    @Test func `guard accepts fresh live native usage and rejects waiting stale or backed off measurements`() {
        let now = ClaudeNativeUsageServiceTests.now
        for mode in 0..<5 {
            let row = ProviderAccountUsageSnapshot(
                id: .init(source: "claude-swap", opaqueID: "2"),
                provider: .claude,
                displayLabel: "Claude (Gmail)",
                isActive: mode != 4,
                usesLastKnownUsage: mode == 2,
                usageRetryAt: mode == 3 ? now.addingTimeInterval(300) : nil,
                snapshot: ClaudeNativePresentationTests.usage(
                    email: "fixture@gmail.com",
                    now: now),
                error: nil,
                sourceLabel: "Claude Code",
                localLoginState: mode == 1 ? .signedInAwaitingRefresh : mode == 4 ?
                    .notSignedInHere : .signedIn)
            let outcome = CodexBarCLI.nativeClaudeGuardOutcome(row, window: .session, now: now)
            let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 10, failOpen: false)
            #expect(result.decision == (mode == 0 ? .ok : .unknown))
            #expect(result.exitCode == (mode == 0 ? 0 : 69))
        }
    }

    @Test func `guard rejects an aged measurement even if a caller marks it live`() {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-code", opaqueID: "live"),
            provider: .claude,
            displayLabel: "Claude",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now.addingTimeInterval(-601)),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let result = CodexBarCLI.evaluateGuard(
            outcome: CodexBarCLI.nativeClaudeGuardOutcome(row, window: .weekly, now: now),
            minimumRemainingPercent: 10,
            failOpen: false)
        #expect(result.decision == .unknown)
        #expect(result.exitCode == 69)
    }
}

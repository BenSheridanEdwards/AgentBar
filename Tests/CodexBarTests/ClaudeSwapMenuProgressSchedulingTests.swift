import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ClaudeSwapMenuProgressSchedulingTests {
    @Test(arguments: MultiAccountMenuLayout.allCases)
    func `native rows inspect details and never schedule activation`(layout: MultiAccountMenuLayout) {
        let rows = [false, true].enumerated().map { index, active in
            ProviderAccountUsageSnapshot(
                id: .init(source: "claude-swap", opaqueID: String(index + 1)),
                provider: .claude,
                displayLabel: index == 0 ? "Claude (CodeWalnut)" : "Claude (Gmail)",
                isActive: active,
                snapshot: nil,
                error: nil,
                sourceLabel: "Claude Code",
                localLoginState: active ? .signedIn : .notSignedInHere)
        }
        let display = ClaudeSwapAccountMenuDisplay(
            accounts: rows, layout: layout, switchingAccountID: nil, errorAccountID: nil)
        #expect(display.displayedAccount?.displayLabel == "Claude (Gmail)")
        #expect(rows.allSatisfy { !ClaudeSwapAccountMenuDisplay.activatesAccount($0) })
        #expect(ClaudeSwapAccountMenuDisplay.chipHelp(for: rows[0], hidePersonalInfo: false)
            == "Log in with claude /login in Terminal")
        #expect(ClaudeSwapAccountMenuDisplay.actionLabel(
            for: rows[0], switchingAccountID: nil, switchInFlight: false, switchPhase: nil) == nil)
    }
}

import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarStatusIconTests {
    @Test
    func `fresh mapped Claude usage keeps the status icon healthy despite an ambient OAuth error`() {
        AgentBarReviewFixesTests().withStore { store in
            enableTestProviders([.claude], settings: store.settings)
            store.settings.agentBarAccountLabels = .init(accounts: [
                AgentBarReviewFixesTests().mapping(.claude, .claudeSwap, "1", "Claude (Work)"),
            ])
            store.claudeSwapAccountSnapshots = [.init(
                id: .init(source: "claude-swap", opaqueID: "1"),
                provider: .claude,
                displayLabel: "owner@example.com",
                isActive: true,
                snapshot: AgentBarAccountMenuTests().usage(percent: 25),
                error: nil,
                sourceLabel: "fixture")]
            store.errors[.claude] = "Ambient OAuth token expired"
            #expect(store.isStale(provider: .claude))
            #expect(store.needsUsageRefreshRetry(for: .claude))
            #expect(store.menuBarSnapshot(for: .claude)?.primary?.usedPercent == 25)
            withStatusItemControllerForTesting(
                store: store,
                settings: store.settings,
                fetcher: UsageFetcher(environment: [:]),
                account: AccountInfo(email: nil, plan: nil))
            { controller in
                #expect(!controller.menuBarIsStale(for: .claude))
                #expect(!controller.shouldAnimate(provider: .claude, mergeIcons: true))
                store.claudeSwapLastError = "Adapter unavailable"
                #expect(store.menuBarSnapshot(for: .claude) == nil)
                #expect(controller.menuBarIsStale(for: .claude))
                store.claudeSwapLastError = nil
                store.settings.claudeSwapEnabled = false
                #expect(store.menuBarSnapshot(for: .claude) == nil)
                #expect(controller.menuBarIsStale(for: .claude))
                store.settings.claudeSwapEnabled = true
                store.claudeSwapAccountSnapshots = []
                #expect(controller.menuBarIsStale(for: .claude))
            }
        }
    }
}

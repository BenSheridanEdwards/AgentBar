import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarMappedAccountPrivacyTests {
    @Test(arguments: ["Private owner <owner@example.com>", "Private Person · Private Org"])
    func `mapped labels are hidden on cards and overview rows`(label: String) {
        AgentBarReviewFixesTests().withStore { store in
            store.settings.agentBarAccountLabels = .init(accounts: [
                AgentBarReviewFixesTests().mapping(.grok, .grokManaged, UUID().uuidString, label),
                AgentBarReviewFixesTests().mapping(.grok, .grokSystem, "live", label),
                AgentBarReviewFixesTests().mapping(.opencodego, .opencodegoAmbient, "ambient", label),
                AgentBarReviewFixesTests().mapping(.claude, .claudeSwap, "1", label),
            ])
            for hidden in [false, true, false] {
                store.settings.hidePersonalInfo = hidden
                for provider in [UsageProvider.grok, .opencodego, .claude] {
                    let rows = provider == .claude
                        ? store.mergedOverviewRows(for: [.claude])
                        : store.mappedAccountMenuRows(for: provider)
                    #expect(!rows.isEmpty)
                    for row in rows {
                        #expect(row.model?.email == (hidden ? (provider == .claude ? "Account 1" : "") : label))
                    }
                    let overview = store.mergedOverviewRows(for: [provider.instanceID])
                    #expect(overview.compactMap(\.model?.email) == rows.compactMap(\.model?.email))
                }
            }
        }
    }

    @Test
    func `mapped token label is redacted in stacked and selected cards`() throws {
        try AgentBarReviewFixesTests().withStore { store in
            let label = "Private owner <owner@example.com>"
            store.settings.addTokenAccount(provider: .grok, label: "Saved", token: "fixture")
            let account = try #require(store.settings.selectedTokenAccount(for: .grok))
            store.settings.agentBarAccountLabels = .init(accounts: [
                AgentBarReviewFixesTests().mapping(.grok, .tokenAccount, account.id.uuidString, label),
            ])
            for hidden in [false, true, false] {
                store.settings.hidePersonalInfo = hidden
                let expected = hidden ? "" : label
                #expect(store.mappedAccountMenuRows(for: .grok).first?.model?.email == expected)
                #expect(store.mergedOverviewRows(for: [.grok]).first?.model?.email == expected)
                #expect(store.menuCardModel(for: .grok).email == expected)
            }
        }
    }
}

@MainActor
extension CodexAccountScopedRefreshTests {
    @Test
    func `mapped Codex cards and pills share privacy ordinals`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: 3) { store, _, accounts in
            store.settings.agentBarAccountLabels = .init(accounts: accounts.enumerated().map { index, account in
                AgentBarReviewFixesTests().mapping(
                    .codex,
                    .codexManaged,
                    account.storedAccountID!.uuidString,
                    "Private owner \(index) <owner-\(index)@example.com>")
            })
            for hidden in [false, true, false] {
                store.settings.hidePersonalInfo = hidden
                let pills = CodexAccountSwitcherLabeling.labels(
                    for: accounts,
                    hidePersonalInfo: hidden,
                    accountLabels: store.settings.agentBarAccountLabels)
                let mappedRows = store.mappedAccountMenuRows(for: .codex)
                let overview = store.mergedOverviewRows(for: [.codex])
                for (index, account) in accounts.enumerated() {
                    let record = store.codexAccountSnapshots.first { $0.id == account.id }
                    let card = store.codexAccountMenuCardModel(for: account, accountSnapshot: record)
                    #expect(card?.email == pills[account.id])
                    #expect(mappedRows[index].model?.email == pills[account.id])
                    #expect(overview[index].model?.email == pills[account.id])
                    if hidden {
                        #expect(card?.email.hasPrefix("Account ") == true)
                        #expect(card?.email.contains("Private") == false)
                        #expect(card?.email.contains("@") == false)
                    }
                }
            }
        }
    }
}

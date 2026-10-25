import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarAccountLabelsTests {
    private let managedID = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!

    private func labels() throws -> AgentBarAccountLabels {
        let config = try AgentBarConfigLoader.decode(Data("""
        {"accounts":[
          {"accountKey":"claude-1","provider":"claude","label":"Claude (CodeWalnut)",
           "source":{"kind":"claude-swap","id":"1"}},
          {"accountKey":"claude-2","provider":"claude","label":"Claude (Gmail)",
           "source":{"kind":"claude-swap","id":"2"}},
          {"accountKey":"codex-1","provider":"codex","label":"Codex (CodeWalnut)",
           "source":{"kind":"codex-managed","id":"\(self.managedID.uuidString.lowercased())"}},
          {"accountKey":"codex-2","provider":"codex","label":"Codex (Gmail)",
           "source":{"kind":"codex-system","id":"live"}},
          {"accountKey":"grok-1","provider":"grok","label":"Grok (Proton)",
           "source":{"kind":"grok-managed","id":"\(self.managedID)"}},
          {"accountKey":"go-1","provider":"opencodego","label":"OpenCode Go (Gmail)",
           "source":{"kind":"token-account","id":"\(self.managedID)"}}
        ]}
        """.utf8)).config
        return AgentBarAccountLabels(accounts: config.accounts)
    }

    @Test
    func `Claude config labels replace aliases in pills and cards with separate usage`() throws {
        let labels = try self.labels()
        let list = ClaudeSwapAccountList(activeAccountNumber: 1, accounts: (1...2).map { slot in
            ClaudeSwapAccountRow(
                number: slot,
                email: "account\(slot)@example.com",
                alias: "work",
                isActive: slot == 1,
                usageStatus: .ok,
                fiveHour: .init(usedPercent: Double(slot * 10), resetsAt: nil),
                sevenDay: .init(usedPercent: Double(slot * 30), resetsAt: nil))
        })
        let accounts = labels.claudeSwapAccounts(ClaudeSwapAccountProjection.accountSnapshots(from: list))
        let expected = ["Claude (CodeWalnut)", "Claude (Gmail)"]
        for (index, account) in accounts.enumerated() {
            let pill = ClaudeSwapAccountMenuDisplay.label(for: account, hidePersonalInfo: false)
            let card = ClaudeSwapAccountMenuDisplay.cardContext(
                for: account, planLabel: nil, adapterError: nil, switchError: nil)
            #expect(pill == expected[index])
            #expect(card.account?.info?.email == expected[index])
            #expect(!pill.contains("@"))
            #expect(!pill.contains("work"))
            #expect(account.snapshot?.primary?.usedPercent == Double((index + 1) * 10))
            #expect(account.snapshot?.secondary?.usedPercent == Double((index + 1) * 30))
        }
    }

    @Test
    func `Codex managed identity wins over system mapping when managed account becomes live`() throws {
        let labels = try self.labels()
        for managed in [true, false] {
            let account = CodexVisibleAccount(
                id: "live",
                email: "account@example.com",
                storedAccountID: managed ? self.managedID : nil,
                selectionSource: .liveSystem,
                isActive: true,
                isLive: true,
                canReauthenticate: true,
                canRemove: false)
            #expect(CodexAccountSwitcherLabeling.label(
                for: account, ordinal: 1, hidePersonalInfo: false, accountLabels: labels)
                == (managed ? "Codex (CodeWalnut)" : "Codex (Gmail)"))
        }
        #expect(labels.label(provider: .grok, source: .grokManaged, id: self.managedID.uuidString.lowercased())
            == "Grok (Proton)")
        #expect(labels.label(provider: .opencodego, source: .tokenAccount, id: self.managedID.uuidString)
            == "OpenCode Go (Gmail)")
        #expect(labels.label(provider: .codex, source: .tokenAccount, id: self.managedID.uuidString) == nil)
    }

    @Test
    func `Codex pill button titles prefer the mapped labels`() throws {
        let labels = try self.labels()
        let accounts = [true, false].map { managed in
            CodexVisibleAccount(
                id: managed ? "managed" : "live",
                email: "legacy@example.com",
                storedAccountID: managed ? self.managedID : nil,
                selectionSource: .liveSystem,
                isActive: managed,
                isLive: !managed,
                canReauthenticate: false,
                canRemove: false)
        }
        let view = CodexAccountSwitcherView(
            accounts: accounts,
            selectedAccountID: nil,
            width: 600,
            accountLabels: labels,
            onSelect: { _ in })
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { child in
                (child as? NSButton).map { [$0] } ?? buttons(in: child)
            }
        }
        #expect(buttons(in: view).map(\.title) == ["Codex (CodeWalnut)", "Codex (Gmail) · Live"])
    }

    @Test
    func `config override resolves metadata without touching default config`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("override.json")
        try Data("""
        {"accounts":[{"accountKey":"claude-1","provider":"claude","label":"Fixture",
          "source":{"kind":"claude-swap","id":"1"}}]}
        """.utf8).write(to: url)
        let labels = AgentBarAccountLabels.load(environment: ["AGENTBAR_CONFIG": url.path])
        #expect(labels.label(provider: .claude, source: .claudeSwap, id: "1") == "Fixture")
    }
}

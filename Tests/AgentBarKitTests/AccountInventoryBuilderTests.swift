import AgentBarKit
import Foundation
import Testing

struct AccountInventoryBuilderTests {
    @Test
    func `matching observations preserve mapping order and configured labels`() {
        let mappings = Fixtures.standardConfig.accounts
        let views = AccountInventoryBuilder.build(
            mappings: mappings, observations: Array(Fixtures.observations.reversed()))
        #expect(views.count == 6)
        #expect(views.compactMap(\.accountKey) == mappings.map(\.accountKey))
        #expect(views.map(\.label) == mappings.map(\.label))
        #expect(views.map(\.ref) == mappings.map(\.ref))
        #expect(views.allSatisfy { $0.credentialState == .ok && $0.canSwitchTo && $0.error == nil })
        #expect(views.first?.window(.session)?.remainingPercent == 22)
    }

    @Test
    func `missing observations produce unavailable rows without inventing usage`() {
        let views = AccountInventoryBuilder.build(mappings: Fixtures.standardConfig.accounts, observations: [])
        #expect(views.count == 6)
        for view in views {
            #expect(view.credentialState == .unknown)
            #expect(view.windows.isEmpty)
            #expect(view.error == "usage-unavailable")
            #expect(!view.canSwitchTo && !view.isActive && !view.isDisplaySelected)
            #expect(view.dataConfidence == nil && view.measuredAt == nil && view.measuredBy == nil)
        }
    }

    @Test
    func `unmapped third Codex follows mapped rows with an ordinal label`() throws {
        let extra = AccountUsageObservation(
            ref: AccountRef(provider: .codex, source: .codexManaged, opaqueID: "third"),
            isActive: true,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [Fixtures.sample(.session, 50)],
            measuredAt: Fixtures.now)
        let views = AccountInventoryBuilder.build(
            mappings: Fixtures.standardConfig.accounts, observations: Fixtures.observations + [extra])
        #expect(views.count == 7)
        let third = try #require(views.last)
        #expect(third.accountKey == nil)
        #expect(third.ref == extra.ref)
        #expect(third.label == "Codex 3")
        #expect(third.isActive && third.canSwitchTo)
        #expect(third.window(.session)?.remainingPercent == 50)
    }

    @Test(arguments: [false, true])
    func `first duplicate observation wins for mapped and unmapped rows`(_ mapped: Bool) throws {
        let first = Fixtures.observation("codex-1", windows: [Fixtures.sample(.session, 80)])
        let second = Fixtures.observation("codex-1", credentialState: .expired, windows: [])
        let views = AccountInventoryBuilder.build(
            mappings: mapped ? [Fixtures.standardConfig.accounts[0]] : [], observations: [first, second])
        #expect(views.count == 1)
        let view = try #require(views.first)
        #expect(view.credentialState == .ok)
        #expect(view.window(.session)?.remainingPercent == 80)
    }

    @Test
    func `unmapped observations sort by provider then complete account identifier`() {
        let refs = [
            AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live"),
            AccountRef(provider: .codex, source: .codexManaged, opaqueID: "b"),
            AccountRef(provider: .claude, source: .claudeSwap, opaqueID: "2"),
            AccountRef(provider: .codex, source: .codexManaged, opaqueID: "a"),
            AccountRef(provider: .codex, source: .codexSystem, opaqueID: "0"),
        ]
        let views = AccountInventoryBuilder.build(
            mappings: [], observations: refs.map { AccountUsageObservation(ref: $0) })
        #expect(views.map(\.ref) == [refs[2], refs[3], refs[1], refs[4], refs[0]])
        #expect(views.map(\.label) == ["Claude 1", "Codex 1", "Codex 2", "Codex 3", "Grok 1"])
        #expect(views.allSatisfy { $0.accountKey == nil })
    }

    @Test
    func `an observation matches the complete ref including provider`() {
        let mapping = Fixtures.standardConfig.accounts[0]
        let otherProvider = AccountRef(provider: .claude, source: mapping.ref.source, opaqueID: mapping.ref.opaqueID)
        let views = AccountInventoryBuilder.build(
            mappings: [mapping], observations: [AccountUsageObservation(ref: otherProvider)])
        #expect(views.count == 2)
        #expect(views[0].error == "usage-unavailable")
        #expect(views[1].accountKey == nil && views[1].provider == .claude)
    }

    @Test
    func `empty inputs produce no inventory`() {
        #expect(AccountInventoryBuilder.build(mappings: [], observations: []).isEmpty)
    }
}

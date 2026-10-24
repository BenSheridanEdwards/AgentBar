import AgentBarKit
import Foundation
import Testing

struct AccountSwitchStateTests {
    @Test
    func `state follows applying and applied events`() throws {
        let result = try self.result()
        let applying = SwitchEvent(at: Fixtures.now, phase: .applying, result: result)
        let applied = SwitchEvent(at: Fixtures.now.addingTimeInterval(1), phase: .applied, result: result)
        var state = AccountSwitchState()
        #expect(state.last == nil)
        #expect(state.revertedAccounts.isEmpty)
        state.apply(applying)
        #expect(state.last == applying)
        #expect(state.last?.accountKey == key("codex-2"))
        state.apply(applied)
        #expect(state.last == applied)
        #expect(state.revertedAccounts.isEmpty)
    }

    @Test
    func `post check events retain affected accounts without a switch result`() {
        var state = AccountSwitchState()
        let reverted = SwitchEvent(at: Fixtures.now, phase: .reverted, accountKey: key("codex-2"))
        let diverged = SwitchEvent(at: Fixtures.now, phase: .diverged, accountKey: key("grok-1"))
        state.apply(reverted)
        state.apply(diverged)
        #expect(state.last == diverged)
        #expect(state.last?.result == nil)
        #expect(state.revertedAccounts == [key("codex-2"), key("grok-1")])
        state.apply(SwitchEvent(at: Fixtures.now, phase: .applied, accountKey: key("codex-2")))
        #expect(state.revertedAccounts == [key("grok-1")])
    }

    @Test(arguments: [SwitchPhase.planned, .applying, .refused(.atFloor)])
    func `only a completed switch clears a post check warning`(_ phase: SwitchPhase) {
        var state = AccountSwitchState()
        state.apply(SwitchEvent(at: Fixtures.now, phase: .reverted, accountKey: key("codex-2")))
        let event = SwitchEvent(at: Fixtures.now, phase: phase, accountKey: key("codex-2"))
        state.apply(event)
        #expect(state.last == event)
        #expect(state.revertedAccounts == [key("codex-2")])
    }

    @Test
    func `events without target metadata update last without changing warnings`() {
        var state = AccountSwitchState()
        state.apply(SwitchEvent(at: Fixtures.now, phase: .reverted, accountKey: key("codex-2")))
        let event = SwitchEvent(at: Fixtures.now, phase: .refused(.noRecommendation))
        state.apply(event)
        #expect(state.last == event)
        #expect(state.revertedAccounts == [key("codex-2")])
    }

    private func result() throws -> SwitchResult {
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: Fixtures.workedInventory,
            current: key("codex-1"),
            now: Fixtures.now))
        let plan = try SwitchPlanner.plan(
            SwitchIntent(agentID: AgentID(rawValue: "caller")!, from: key("codex-1")),
            outcome: outcome,
            policy: .default).get()
        return SwitchResult(plan: plan, applied: true)
    }
}

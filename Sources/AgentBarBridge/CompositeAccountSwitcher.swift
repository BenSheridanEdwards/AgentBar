import AgentBarKit

public struct CompositeAccountSwitcher: AccountSwitcher {
    private let codex: any AccountSwitcher

    public init(codex: any AccountSwitcher) {
        self.codex = codex
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        // Provider-specific by design: dispatch each plan to its credential mechanism or the paid handoff stub.
        switch plan.provider {
        case .codex:
            return try await self.codex.perform(plan)
        case .opencodego:
            return SwitchOutcome()
        case .claude, .grok:
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "No Agent Bar adapter is available for this provider")
        }
    }
}

import AgentBarKit

/// OpenCode Go uses the receiving agent's existing setup; a handoff never mutates credentials.
public struct OpenCodeGoHandoff: AccountSwitcher {
    public init() {}

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        guard plan.provider == .opencodego, plan.targetRef.provider == .opencodego else {
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "No Agent Bar adapter is available for this account")
        }
        return SwitchOutcome()
    }
}

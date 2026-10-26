import AgentBarKit
import CodexBarCore

/// Compatibility adapter. Claude Code exclusively owns login, including machine and handoff requests.
public struct ClaudeSwapSwitcher: AccountSwitcher {
    public init(config _: ProviderConfig, homes _: AgentBarHomes) {}
    public var isAvailable: Bool {
        false
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        guard plan.provider == .claude, plan.targetRef.provider == .claude else {
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "No Agent Bar adapter is available for this account")
        }
        throw .claudeManualLoginRequired
    }
}

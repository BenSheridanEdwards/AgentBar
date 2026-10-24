import Foundation

/// Local, live inputs only: the caller filters expired records and leases, remote machines, and process ancestry.
public struct InUseInputs: Sendable {
    public let liveAccount: [AccountProvider: AccountKey]
    public let agents: [AgentRecord]
    public let leases: [Lease]
    public let unclaimedProcesses: [AccountProvider: Int]

    public init(
        liveAccount: [AccountProvider: AccountKey] = [:],
        agents: [AgentRecord] = [],
        leases: [Lease] = [],
        unclaimedProcesses: [AccountProvider: Int] = [:])
    {
        self.liveAccount = liveAccount
        self.agents = agents
        self.leases = leases
        self.unclaimedProcesses = unclaimedProcesses
    }
}

public struct InUseVerdict: Hashable, Sendable {
    public let blocking: Bool
    /// Stable codes only; never process arguments, account labels, or user-supplied text.
    public let reasons: [String]

    public init(blocking: Bool, reasons: [String] = []) {
        self.blocking = blocking
        self.reasons = reasons
    }
}

public enum AccountInUseDetector {
    public static func verdict(plan: SwitchPlan, caller: AgentID, inputs: InUseInputs) -> InUseVerdict {
        guard plan.scope == .machine, !plan.handoffRequired else {
            return InUseVerdict(blocking: false)
        }
        var reasons: [String] = []
        let targetHasAgentLease = inputs.leases.contains { $0.accountKey == plan.to && $0.scope == .agent }
        if targetHasAgentLease { reasons.append("target-agent-lease") }
        let live = inputs.liveAccount[plan.provider]
        // Registered PIDs are excluded from process counts. Missing live identity must not hide their activity.
        if inputs.agents.contains(where: {
            $0.id != caller && $0.current?.provider == plan.provider &&
                (live == nil || $0.current?.accountKey == live)
        }) {
            reasons.append("live-account-in-use")
        }
        if inputs.unclaimedProcesses[plan.provider, default: 0] > 0 {
            reasons.append("unclaimed-provider-process")
        }
        return InUseVerdict(
            blocking: targetHasAgentLease || (!plan.allowInUse && !reasons.isEmpty),
            reasons: reasons)
    }
}

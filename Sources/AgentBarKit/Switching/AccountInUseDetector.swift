import Foundation

/// Local, live inputs only: the caller filters expired records and leases, remote machines, and process ancestry.
public struct InUseInputs: Sendable {
    public let liveAccount: [AccountProvider: AccountKey]
    /// Resolves lease providers when the live account is unknown; account keys are opaque.
    public let accountProviders: [AccountKey: AccountProvider]
    public let agents: [AgentRecord]
    public let leases: [Lease]
    public let unclaimedProcesses: [AccountProvider: Int]

    public init(
        liveAccount: [AccountProvider: AccountKey] = [:],
        accountProviders: [AccountKey: AccountProvider] = [:],
        agents: [AgentRecord] = [],
        leases: [Lease] = [],
        unclaimedProcesses: [AccountProvider: Int] = [:])
    {
        self.liveAccount = liveAccount
        self.accountProviders = accountProviders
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
        if inputs.leases.contains(where: {
            $0.agentId != caller && ($0.accountKey == live ||
                (live == nil && inputs.accountProviders[$0.accountKey] == plan.provider))
        }) {
            reasons.append("live-account-leased")
        }
        // Registered PIDs are excluded from process counts. Missing live identity must not hide their activity.
        if inputs.agents.contains(where: { record in
            record.id != caller && record.accountUses.contains { use in
                use.provider == plan.provider && (live == nil || use.accountKey == live)
            }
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

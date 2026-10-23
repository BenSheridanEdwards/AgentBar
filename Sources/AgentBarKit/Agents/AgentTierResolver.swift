import Foundation

public enum AgentTierResolver {
    /// Account-key links need inventory evidence, or the matching current account when no inventory is available.
    /// Missing evidence leaves the executor off-chain; account names never imply a provider.
    public static func resolve(
        record: AgentRecord,
        policy: AccountPolicy,
        evaluation: PolicyEvaluation?) -> (tier: Tier, plannerTier: Tier?, preferenceRank: Int?)
    {
        let plannerTier = record.planner.map { Tier(provider: $0.provider) }
        guard let executor = record.executor else { return (.offChain, plannerTier, nil) }

        let resolved = policy.resolvedRole(record.role)
        let fallbackReachable = resolved.onExhausted == .fallback || resolved.maxWaitMinutes != nil
        let links = resolved.links + (fallbackReachable ? resolved.fallbackLinks : [])
        let inChain = links.contains { link in
            switch link {
            case let .allAccounts(provider):
                return provider == executor.provider
            case let .account(key):
                if let evaluation {
                    return evaluation.evaluation(for: key)?.provider == executor.provider
                }
                return record.current?.accountKey == key && record.current?.provider == executor.provider
            }
        }
        guard inChain else { return (.offChain, plannerTier, nil) }

        let rank: Int? = if let evaluation, evaluation.role == record.role,
                            let current = record.current, current.provider == executor.provider,
                            let key = current.accountKey,
                            let entry = evaluation.chain
                                .first(where: { $0.accountKey == key && $0.provider == current.provider })
        {
            entry.rank
        } else {
            nil
        }
        return (Tier(provider: executor.provider), plannerTier, rank)
    }
}

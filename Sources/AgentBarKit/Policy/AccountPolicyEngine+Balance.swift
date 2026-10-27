import Foundation

extension AccountPolicyEngine {
    func score(_ account: AccountEvaluation) -> Double? {
        guard account.isEligible, let remaining = account.remainingPercentBinding else { return nil }
        return remaining - (account.floorPercent ?? 0) -
            self.policy.balance.leasePenaltyPercent * Double(account.claimsOthers)
    }

    /// Tiers are consecutive provider runs, including skipped accounts; never group across another provider.
    func firstEligibleTier(in candidates: [AccountEvaluation]) -> [AccountEvaluation] {
        guard let first = candidates.firstIndex(where: \.isEligible) else { return [] }
        let provider = candidates[first].provider
        var start = first
        while start > 0, candidates[start - 1].provider == provider {
            start -= 1
        }
        let end = candidates[first...].firstIndex { $0.provider != provider } ?? candidates.endIndex
        return Array(candidates[start..<end])
    }

    func bestBalancedAccount(in tier: [AccountEvaluation]) -> AccountEvaluation? {
        let scored = tier.compactMap { account -> (account: AccountEvaluation, score: Double)? in
            guard let score = self.score(account) else { return nil }
            return (account, score)
        }
        return scored.dropFirst().reduce(scored.first) { best, candidate in
            guard let best else { return candidate }
            if candidate.score != best.score { return candidate.score > best.score ? candidate : best }
            let candidateReset = self.bindingReset(candidate.account) ?? .distantFuture
            let bestReset = self.bindingReset(best.account) ?? .distantFuture
            return candidateReset < bestReset ? candidate : best
        }?.account
    }

    func balanceDetail(
        best: AccountEvaluation, current: AccountEvaluation?, tier: [AccountEvaluation]) -> String?
    {
        let comparison = current.flatMap { current in
            tier.first { $0.accountKey == current.accountKey && $0.isEligible && $0.accountKey != best.accountKey }
        } ?? self.bestBalancedAccount(in: tier.filter { $0.accountKey != best.accountKey })
        guard let bestKey = best.accountKey, let bestScore = self.score(best) else { return nil }
        let prefix = "balanced: \(bestKey.rawValue) \(Self.percentText(bestScore))"
        guard let comparison, let otherKey = comparison.accountKey, let otherScore = self.score(comparison) else {
            return prefix + " (first eligible tier)"
        }
        let relation = bestScore > otherScore ? ">" : "="
        var detail = prefix + " \(relation) \(otherKey.rawValue) \(Self.percentText(otherScore))"
        if let current, current.accountKey != best.accountKey,
           tier.contains(where: { $0.accountKey == current.accountKey }),
           let currentScore = self.score(current)
        {
            let position = bestScore - currentScore <= self.policy.balance.stayMarginPercent ? "within" : "beyond"
            detail += " (\(position) +\(Self.percentText(self.policy.balance.stayMarginPercent)) margin)"
        }
        return detail
    }

    private func bindingReset(_ account: AccountEvaluation) -> Date? {
        account.bindingWindow.flatMap { account.view.window($0)?.resetsAt }
    }

    private static func percentText(_ value: Double) -> String {
        String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

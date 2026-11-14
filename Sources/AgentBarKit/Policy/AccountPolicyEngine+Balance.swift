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
        tier.filter(\.isEligible).reduce(nil) { best, candidate in
            guard let best else { return candidate }
            let candidateScore = self.score(candidate) ?? -.infinity
            let bestScore = self.score(best) ?? -.infinity
            if candidateScore != bestScore { return candidateScore > bestScore ? candidate : best }
            let candidateReset = self.bindingReset(candidate) ?? .distantFuture
            let bestReset = self.bindingReset(best) ?? .distantFuture
            return candidateReset < bestReset ? candidate : best
        }
    }

    private func bindingReset(_ account: AccountEvaluation) -> Date? {
        account.bindingWindow.flatMap { account.view.window($0)?.resetsAt }
    }
}

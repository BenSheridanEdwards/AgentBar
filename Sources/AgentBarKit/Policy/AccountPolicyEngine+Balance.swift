import Foundation

extension AccountPolicyEngine {
    func score(_ account: AccountEvaluation) -> Double? {
        guard account.isEligible, let remaining = account.remainingPercentBinding else { return nil }
        return remaining - (account.floorPercent ?? 0) -
            self.policy.balance.leasePenaltyPercent * Double(account.claimsOthers)
    }

    /// Tiers are consecutive provider runs, including skipped accounts; never group across another provider.
    func firstEligibleTier(in candidates: [AccountEvaluation]) -> [AccountEvaluation] {
        var start = candidates.startIndex
        while start < candidates.endIndex {
            let provider = candidates[start].provider
            let end = candidates[start...].firstIndex { $0.provider != provider } ?? candidates.endIndex
            let tier = Array(candidates[start..<end])
            if self.bestBalancedAccount(in: tier) != nil { return tier }
            start = end
        }
        return []
    }

    func bestBalancedAccount(in tier: [AccountEvaluation]) -> AccountEvaluation? {
        let hasReading = tier.contains { $0.isEligible && $0.remainingPercentBinding != nil }
        return tier.filter { $0.isEligible && (!hasReading || $0.remainingPercentBinding != nil) }
            .reduce(nil) { best, candidate in
                guard let best else { return candidate }
                let candidateScore = self.score(candidate) ?? -.infinity
                let bestScore = self.score(best) ?? -.infinity
                if candidateScore != bestScore { return candidateScore > bestScore ? candidate : best }
                let candidateReset = self.bindingReset(candidate) ?? .distantFuture
                let bestReset = self.bindingReset(best) ?? .distantFuture
                return candidateReset < bestReset ? candidate : best
            }
    }

    /// New machine-scoped jobs avoid a login when the signed-in account is close enough.
    func machineIncumbent(in tier: [AccountEvaluation], best: AccountEvaluation) -> AccountEvaluation? {
        guard self.policy.defaultScope(for: best.provider) == .machine,
              let bestScore = self.score(best)
        else { return nil }
        // Claude has one signed-in slot per Mac, so the first signed-in account is the incumbent.
        return tier.first { candidate in
            guard candidate.view.isActive, let score = self.score(candidate) else { return false }
            return bestScore - score <= self.policy.balance.stayMarginPercent
        }
    }

    private func bindingReset(_ account: AccountEvaluation) -> Date? {
        account.bindingWindow.flatMap { account.view.window($0)?.resetsAt }
    }
}

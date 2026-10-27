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
            let candidateScore = self.score(candidate)!
            let bestScore = self.score(best)!
            if candidateScore != bestScore { return candidateScore > bestScore ? candidate : best }
            let candidateReset = self.bindingReset(candidate) ?? .distantFuture
            let bestReset = self.bindingReset(best) ?? .distantFuture
            return candidateReset < bestReset ? candidate : best
        }
    }

    func balanceDetail(
        best: AccountEvaluation, current: AccountEvaluation?, tier: [AccountEvaluation]) -> String?
    {
        let comparison = current.flatMap { current in
            tier.first { $0.accountKey == current.accountKey && $0.isEligible && $0.accountKey != best.accountKey }
        } ?? self.bestBalancedAccount(in: tier.filter { $0.accountKey != best.accountKey })
        guard let comparison, let bestScore = self.score(best), let otherScore = self.score(comparison) else {
            return nil
        }
        let relation = bestScore > otherScore ? ">" : "="
        return "balanced: \(best.accountKey!.rawValue) \(Self.percentText(bestScore)) \(relation) " +
            "\(comparison.accountKey!.rawValue) \(Self.percentText(otherScore)) " +
            "(+\(Self.percentText(self.policy.balance.stayMarginPercent)) margin)"
    }

    private func bindingReset(_ account: AccountEvaluation) -> Date? {
        account.bindingWindow.flatMap { account.view.window($0)?.resetsAt }
    }

    private static func percentText(_ value: Double) -> String {
        String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

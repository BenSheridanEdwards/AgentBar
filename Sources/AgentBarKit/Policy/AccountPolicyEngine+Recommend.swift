import Foundation

extension AccountPolicyEngine {
    public func recommend(_ input: PolicyInput) -> RecommendationOutcome {
        let evaluation = self.evaluate(input)
        let current = input.current.flatMap { evaluation.evaluation(for: $0) }
        let recommendation = self.selectRecommendation(input, evaluation: evaluation, current: current)
        let target = recommendation.accountKey.flatMap { evaluation.evaluation(for: $0) }
        var warnings = (current?.warnings.filter { $0 != .usageUnknown } ?? []) + (target?.warnings ?? [])
        if input.current != nil, current == nil {
            warnings.append(PolicyWarning(rawValue: "unknown-current"))
        }
        var seen: Set<PolicyWarning> = []
        warnings = warnings.filter { seen.insert($0).inserted }
        return RecommendationOutcome(
            evaluation: evaluation,
            recommendation: recommendation,
            current: current,
            target: target,
            warnings: warnings)
    }

    private func selectRecommendation(
        _ input: PolicyInput,
        evaluation: PolicyEvaluation,
        current: AccountEvaluation?) -> Recommendation
    {
        let role = self.policy.resolvedRole(evaluation.role)
        let chain = evaluation.chain.compactMap { evaluation.evaluation(for: $0.accountKey) }
        let primary = Array(chain.prefix(evaluation.primaryCount))
        let primaryReset = RecommendationContext.nextReset(in: primary)?.eligibleAt
        var context = RecommendationContext(
            role: evaluation.role,
            policy: self.policy,
            primaryProvider: primary.first?.provider,
            current: current,
            detail: RecommendationDetail(now: input.now, timeZone: self.options.timeZone))
        var candidates = primary
        if !primary.contains(where: \.isEligible) {
            let hasFallback = chain.count > evaluation.primaryCount
            switch role.onExhausted {
            case .fallback:
                if hasFallback {
                    candidates = chain
                    context.isFallback = true
                }
            case .wait:
                let tooFar = role.maxWaitMinutes.map { minutes in
                    primaryReset.map { $0.timeIntervalSince(input.now) > Double(minutes) * 60 } ?? true
                } ?? false
                if tooFar, hasFallback {
                    candidates = chain
                    context.isFallback = true
                } else {
                    return context.wait(for: primary, reason: .wait(evaluation.role))
                }
            }
        }
        context.informationalWait = context.isFallback ? primaryReset : nil
        let tier = self.policy.selection == .balanced ? self.firstEligibleTier(in: candidates) : []
        let selected = self.policy.selection == .balanced
            ? self.bestBalancedAccount(in: tier) : candidates.first(where: \.isEligible)
        if var best = selected {
            if self.policy.selection == .balanced, input.current == nil,
               let incumbent = self.machineIncumbent(in: tier, best: best)
            {
                best = incumbent
            }
            if best.remainingPercentBinding == nil,
               let index = candidates.firstIndex(where: { $0.accountKey == best.accountKey }),
               let known = candidates[index...].prefix(while: { $0.provider == best.provider })
                   .first(where: { $0.isEligible && $0.remainingPercentBinding != nil })
            {
                best = known
            }
            if let current, current.isEligible,
               candidates.contains(where: { $0.accountKey == current.accountKey })
            {
                let withinMargin = self.policy.selection == .balanced &&
                    tier.contains(where: { $0.accountKey == current.accountKey }) &&
                    self.score(best).flatMap { bestScore in
                        self.score(current).map { bestScore - $0 <= self.policy.balance.stayMarginPercent }
                    } == true
                if best.accountKey == current.accountKey || withinMargin {
                    return context.stay(on: current, reason: context.reason(.currentPreferred))
                }
                return context.move(to: best, urgency: .atNextBoundary, reason: context.reason(.chainPreferred))
            }
            if let current, let trigger = annotationTrigger(current.reason) {
                return context.move(to: best, urgency: .now, reason: trigger, keepReason: true)
            }
            if let current, current.atOrBelowFloor || current.exhausted || current.reason == .credential ||
                current.reason == .notSignedInHere || current.reason == .loginStateUnavailable ||
                (current.reason == .usageUnknown && current.view.localLoginState != nil)
            {
                let reason: ReasonCode = if current.exhausted {
                    .currentExhausted
                } else if current.atOrBelowFloor {
                    .currentAtFloor
                } else {
                    .currentUnavailable
                }
                return context.move(to: best, urgency: .now, reason: context.reason(reason))
            }
            return context.move(
                to: best,
                urgency: current == nil ? .now : .atNextBoundary,
                reason: context.reason(current == nil ? .chainPreferred : .currentUnavailable))
        }
        if let current, current.isEligible {
            // An explicit off-chain choice remains usable even when the preferred chain is unavailable.
            context.informationalWait = RecommendationContext.nextReset(in: candidates)?.eligibleAt
            return context.stay(on: current, reason: .currentPreferred)
        }
        return context.wait(for: candidates, reason: context.reason(.allExhausted))
    }
}

private struct RecommendationContext {
    let role: AgentRole
    let policy: AccountPolicy
    let primaryProvider: AccountProvider?
    let current: AccountEvaluation?
    let detail: RecommendationDetail
    var isFallback = false
    var informationalWait: Date?

    func reason(_ code: ReasonCode) -> ReasonCode {
        self.isFallback ? .fallback(self.role) : code
    }

    func stay(on target: AccountEvaluation, reason: ReasonCode) -> Recommendation {
        Recommendation(
            action: .stay,
            provider: target.provider,
            accountKey: target.accountKey,
            preferenceRank: target.preferenceRank,
            urgency: .none,
            reason: reason,
            detail: "Stay on \(target.view.label)",
            waitUntil: self.informationalWait,
            handoffRequired: false)
    }

    func move(
        to target: AccountEvaluation,
        urgency: Urgency,
        reason: ReasonCode,
        keepReason: Bool = false) -> Recommendation
    {
        let referenceProvider = self.current?.provider ?? (self.isFallback ? self.primaryProvider : nil)
        let handoff = referenceProvider.map { $0 != target.provider } ?? false
        let text = self.isFallback && !keepReason
            ? self.detail.fallback(
                role: self.role, provider: self.primaryProvider, until: self.informationalWait, target: target)
            : self.detail.move(from: self.current, to: target)
        return Recommendation(
            action: handoff ? .switchProvider : .switchAccount,
            provider: target.provider,
            accountKey: target.accountKey,
            preferenceRank: target.preferenceRank,
            urgency: urgency,
            reason: reason,
            detail: text,
            waitUntil: keepReason ? nil : self.informationalWait,
            handoffRequired: handoff)
    }

    func wait(for candidates: [AccountEvaluation], reason: ReasonCode) -> Recommendation {
        let target = Self.nextReset(in: candidates)
        let annotationOnly = !candidates.isEmpty && candidates.allSatisfy { annotationTrigger($0.reason) != nil }
        let detail: String = if annotationOnly, target == nil {
            candidates.contains { $0.reason == .excludedProvider }
                ? "No eligible account until provider exclusions or annotations change"
                : "No eligible account until an annotation changes"
        } else {
            self.detail.wait(
                until: target?.eligibleAt,
                target: target,
                bindingWindows: target.map { self.policy.bindingWindows(for: $0.provider) } ?? [])
        }
        return Recommendation(
            action: .wait,
            provider: target?.provider,
            accountKey: target?.accountKey,
            preferenceRank: target?.preferenceRank,
            urgency: .now,
            reason: reason,
            detail: detail,
            waitUntil: target?.eligibleAt,
            handoffRequired: false)
    }

    /// Candidate order is rank order, so equal reset times retain the preferred account.
    static func nextReset(in candidates: [AccountEvaluation]) -> AccountEvaluation? {
        var first: AccountEvaluation?
        for candidate in candidates {
            guard let reset = candidate.eligibleAt else { continue }
            if let earliest = first?.eligibleAt, earliest <= reset { continue }
            first = candidate
        }
        return first
    }
}

private func annotationTrigger(_ reason: IneligibilityReason?) -> ReasonCode? {
    switch reason {
    case .accountDisabled: .currentAccountDisabled
    case .accountExpired: .currentAccountExpired
    case .accountExhausted: .currentAccountExhausted
    case .excludedProvider: .currentProviderExcluded
    case .notSignedInHere, .loginStateUnavailable, .atFloor, .usageUnknown, .claimed, .credential, .exhausted,
         .hysteresis, nil: nil
    }
}

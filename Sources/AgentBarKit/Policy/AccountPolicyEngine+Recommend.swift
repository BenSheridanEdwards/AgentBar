import Foundation

extension AccountPolicyEngine {
    public func recommend(_ input: PolicyInput) -> RecommendationOutcome {
        let evaluation = self.evaluate(input)
        let current = input.current.flatMap { evaluation.evaluation(for: $0) }
        let recommendation = self.selectRecommendation(input, evaluation: evaluation, current: current)
        let target = recommendation.accountKey.flatMap { evaluation.evaluation(for: $0) }
        var warnings = (current?.warnings ?? []) + (target?.warnings ?? [])
        if evaluation.accounts.contains(where: {
            $0.preferenceRank != nil && $0.warnings.contains(.cooldownResetUnknown)
        }) {
            warnings.append(.cooldownResetUnknown)
        }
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
        let balanced = self.policy.selection == .balanced
        let tier = balanced ? self.firstEligibleTier(in: candidates) : candidates
        let best = balanced ? self.bestBalancedAccount(in: tier) : candidates.first(where: \.isEligible)
        if let best {
            if balanced, annotationTrigger(current?.reason) == nil {
                context.balanceDetail = self.balanceDetail(best: best, current: current, tier: tier)
            }
            if let current, current.isEligible,
               candidates.contains(where: { $0.accountKey == current.accountKey })
            {
                let withinMargin: Bool = if balanced,
                                            tier.contains(where: { $0.accountKey == current.accountKey }),
                                            let bestScore = self.score(best), let currentScore = self.score(current)
                {
                    bestScore - currentScore <= self.policy.balance.stayMarginPercent
                } else {
                    false
                }
                if best.accountKey == current.accountKey || withinMargin {
                    return context.stay(on: current, reason: context.reason(.currentPreferred))
                }
                return context.move(to: best, urgency: .atNextBoundary, reason: context.reason(.chainPreferred))
            }
            if let current, let trigger = annotationTrigger(current.reason) {
                return context.move(to: best, urgency: .now, reason: trigger, keepReason: true)
            }
            if let current, current.atOrBelowFloor || current.exhausted || current.reason == .credential {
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
    var balanceDetail: String?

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
            detail: self.explained("Stay on \(target.view.label)"),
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
            detail: self.explained(text),
            waitUntil: keepReason ? nil : self.informationalWait,
            handoffRequired: handoff)
    }

    private func explained(_ text: String) -> String {
        self.balanceDetail.map { text + "; " + $0 } ?? text
    }

    func wait(for candidates: [AccountEvaluation], reason: ReasonCode) -> Recommendation {
        let target = Self.nextReset(in: candidates)
        let annotationOnly = !candidates.isEmpty && candidates.allSatisfy { annotationTrigger($0.reason) != nil }
        let detail = annotationOnly && target == nil
            ? "No eligible account until an annotation changes"
            : self.detail.wait(
                until: target?.eligibleAt,
                target: target,
                bindingWindows: target.map { self.policy.bindingWindows(for: $0.provider) } ?? [])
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
    case .atFloor, .usageUnknown, .claimed, .credential, .exhausted, .credits, .hysteresis, nil: nil
    }
}

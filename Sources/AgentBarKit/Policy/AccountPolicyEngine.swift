import Foundation

public struct AccountPolicyEngine: Sendable {
    /// Informational warning threshold in personal Codex credits; never used for routing.
    public static let lowCreditThreshold: Double = 10

    public struct Options: Sendable {
        public var timeZone: TimeZone

        public init(timeZone: TimeZone = .current) {
            self.timeZone = timeZone
        }
    }

    let policy: AccountPolicy
    let options: Options

    public init(policy: AccountPolicy, options: Options = .init()) {
        self.policy = policy
        self.options = options
    }

    public func evaluate(_ input: PolicyInput) -> PolicyEvaluation {
        let role = input.role ?? self.policy.defaultRole
        let resolved = self.policy.resolvedRole(role)
        let unranked = input.accounts.map { self.evaluate($0, input: input) }
        let primary = self.expandChain(resolved.links, accounts: unranked)
        let fallbackReachable = !resolved.fallbackLinks.isEmpty &&
            (resolved.onExhausted == .fallback || resolved.maxWaitMinutes != nil)
        let fallback = fallbackReachable
            ? self.expandChain(resolved.fallbackLinks, accounts: unranked, excluding: Set(primary)) : []
        let keys = primary + fallback
        let ranks = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset + 1) })
        let accounts = unranked.map { $0.ranked($0.accountKey.flatMap { ranks[$0] }) }
        let chain = keys.compactMap { key -> ChainEntry? in
            guard let account = accounts.first(where: { $0.accountKey == key }), let rank = ranks[key]
            else { return nil }
            return ChainEntry(
                rank: rank,
                accountKey: key,
                provider: account.provider,
                tier: account.tier,
                allowedNow: account.allowedNow,
                remainingPercentBinding: account.remainingPercentBinding,
                reason: account.reason,
                score: self.score(account))
        }
        return PolicyEvaluation(
            selection: self.policy.selection,
            role: role,
            roleDefaulted: input.role == nil,
            accounts: accounts,
            chain: chain,
            primaryCount: primary.count)
    }

    func expandChain(
        _ links: [ChainLink],
        accounts: [AccountEvaluation],
        excluding: Set<AccountKey> = []) -> [AccountKey]
    {
        var seen = excluding
        var keys: [AccountKey] = []
        for link in links {
            let selected: [AccountEvaluation] = switch link {
            case let .account(key):
                accounts.first(where: { $0.accountKey == key }).map { [$0] } ?? []
            case let .allAccounts(provider):
                accounts.filter { $0.provider == provider && $0.accountKey != nil }.sorted { lhs, rhs in
                    let left = lhs.remainingPercentBinding ?? -1
                    let right = rhs.remainingPercentBinding ?? -1
                    if left != right { return left > right }
                    return lhs.accountKey!.rawValue < rhs.accountKey!.rawValue
                }
            }
            for account in selected {
                if let key = account.accountKey, seen.insert(key).inserted { keys.append(key) }
            }
        }
        return keys
    }

    private func evaluate(_ view: AccountUsageView, input: PolicyInput) -> AccountEvaluation {
        let provider = self.policy.providerPolicy(view.provider)
        let floor = self.policy.floorPercent(for: view.provider)
        let binding = self.binding(for: view, now: input.now)
        let fresh = self.usageFresh(view, now: input.now)
        let knownLow = floor.map { threshold in
            self.policy.bindingWindows(for: view.provider).contains { kind in
                guard let window = view.window(kind), let reset = window.resetsAt, reset > input.now,
                      let value = self.effectiveRemaining(window, for: view, now: input.now) else { return false }
                return value <= threshold
            }
        } ?? false
        let remaining = self.quotaMeasurementFresh(view, now: input.now) || knownLow ? binding?.remaining : nil
        let atFloor = floor.flatMap { floor in remaining.map { $0 <= floor } } ?? false
        let exhausted = remaining.map { $0 <= 0 } ?? false
        let latch = view.accountKey.flatMap { input.latches[$0] }
        let latched = floor != nil && latch != nil && !atFloor
        let claims = max(0, view.accountKey.flatMap { input.claims.counts[$0] } ?? 0)
        let callerHolds = view.accountKey.map { input.claims.heldByCaller.contains($0) } ?? false
        let claimsOthers = max(0, claims - (callerHolds ? 1 : 0))
        let quotaEligibleAt: Date? = if atFloor, let floor {
            self.eligibleAt(for: view, threshold: floor, now: input.now)
        } else if exhausted {
            self.eligibleAt(for: view, threshold: 0, now: input.now)
        } else if latched {
            latch?.releaseAt
        } else {
            nil
        }
        // Manual restrictions have no predicted recovery. Measured exhaustion stays on `exhausted`.
        let excluded: IneligibilityReason? = self.policy.excludedProviders.contains(view.provider)
            ? .excludedProvider : nil
        let annotation = self.annotationReason(for: view, now: input.now)
        let nativeReason = Self.nativeAvailability(view, remaining: remaining)
        let eligibleAt = excluded == nil && annotation == nil && nativeReason == nil ? quotaEligibleAt : nil
        let reason = excluded ?? nativeReason ?? annotation ?? self.ineligibilityReason(
            view: view,
            remaining: remaining,
            atFloor: atFloor,
            latched: latched,
            now: input.now)
        var warnings: [PolicyWarning] = []
        if let balance = view.creditBalance, balance < Self.lowCreditThreshold { warnings.append(.creditsLow) }
        if remaining == nil,
           Self.canUseUnknownUsage(view) { warnings.append(.usageUnknown) }
        if let warn = provider.warnPercent {
            if let remaining, remaining <= warn { warnings.append(.low(view.provider)) }
            if exhausted { warnings.append(.exhausted(view.provider)) }
        }
        return AccountEvaluation(
            view: view,
            tier: Tier(provider: view.provider),
            bindingWindow: binding?.kind,
            remainingPercentBinding: remaining,
            floorPercent: floor,
            atOrBelowFloor: atFloor,
            exhausted: exhausted,
            eligibleAt: eligibleAt,
            preferenceRank: nil,
            allowedNow: reason == nil,
            reason: reason,
            unrestricted: provider.unrestricted,
            requiresApproval: provider.requiresApproval,
            claims: claims,
            claimsOthers: claimsOthers,
            usageFresh: fresh,
            warnings: warnings)
    }

    /// Disabled, then expiry at the snapshot instant, then a manual exhausted mark.
    private func annotationReason(for view: AccountUsageView, now: Date) -> IneligibilityReason? {
        if view.status == .disabled { return .accountDisabled }
        if let expiry = view.expiresAt, now >= expiry.instant { return .accountExpired }
        if view.status == .exhausted { return .accountExhausted }
        return nil
    }

    private static func nativeAvailability(_ view: AccountUsageView, remaining: Double?) -> IneligibilityReason? {
        // Provider-specific by design: Native Claude login state determines whether a Claude account is eligible for
        // use.
        guard view.provider == .claude, let state = view.localLoginState else { return nil }
        switch state {
        case .notSignedInHere: return .notSignedInHere
        case .unavailable: return .loginStateUnavailable
        case .signedInAwaitingRefresh: return .usageUnknown
        case .signedIn: return nil
        }
    }

    private static func canUseUnknownUsage(_ view: AccountUsageView) -> Bool {
        view.provider == .claude
            ? view.localLoginState == .signedIn
            : view.localLoginState == nil && view.credentialState == .ok
    }

    private func ineligibilityReason(
        view: AccountUsageView,
        remaining: Double?,
        atFloor: Bool,
        latched: Bool,
        now: Date) -> IneligibilityReason?
    {
        let unrestricted = self.policy.providerPolicy(view.provider).unrestricted
        let exhausted = remaining.map { $0 <= 0 } ?? false
        if view.credentialState == .expired || view.credentialState == .needsReauth { return .credential }
        if !unrestricted {
            if remaining == nil, let retryAt = view.usageRetryAt, retryAt > now { return .usageUnknown }
            if view.credentialState != .ok { return .credential }
            if remaining == nil, !Self.canUseUnknownUsage(view) { return .usageUnknown }
        }
        if exhausted { return .exhausted }
        if atFloor { return .atFloor }
        if latched { return .hysteresis }
        return nil
    }
}

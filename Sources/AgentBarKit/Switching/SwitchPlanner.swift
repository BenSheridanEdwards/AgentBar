import Foundation

public enum SwitchRefusalCode: String, Codable, CaseIterable, Sendable {
    case excludedProvider = "excluded-provider"
    case manualLoginRequired = "manual-login-required"
    case atFloor = "at-floor"
    case usageUnknown = "usage-unknown"
    case leaseConflict = "lease-conflict"
    case guiSessionRequired = "gui-session-required"
    case adapterFailed = "adapter-failed"
    case leaseCap = "lease-cap"
    case lockBusy = "lock-busy"
    case liveAccountInUse = "live-account-in-use"
    case handoffTargetNotLive = "handoff-target-not-live"
    case scopeUnsupported = "scope-unsupported"
    case unknownTarget = "unknown-target"
    case noRecommendation = "no-recommendation"
    case approvalRequired = "approval-required"
    case overrideReasonRequired = "override-reason-required"
    case credential
    case switcherUnavailable = "switcher-unavailable"
    case accountDisabled = "account-disabled"
    case accountExpired = "account-expired"
    case accountExhausted = "account-exhausted"

    public var exitCode: Int32 {
        switch self {
        case .leaseCap, .leaseConflict, .lockBusy, .liveAccountInUse, .handoffTargetNotLive: 75
        case .manualLoginRequired, .switcherUnavailable, .adapterFailed: 69
        case .unknownTarget: 64
        case .atFloor, .usageUnknown, .guiSessionRequired, .scopeUnsupported, .noRecommendation,
             .approvalRequired, .overrideReasonRequired, .credential, .accountDisabled, .accountExpired,
             .accountExhausted, .excludedProvider: 1
        }
    }

    public var httpStatus: Int {
        switch self {
        case .leaseCap, .leaseConflict, .lockBusy, .liveAccountInUse, .handoffTargetNotLive: 409
        case .switcherUnavailable, .adapterFailed: 503
        case .manualLoginRequired, .atFloor, .usageUnknown, .guiSessionRequired, .scopeUnsupported, .unknownTarget,
             .noRecommendation,
             .approvalRequired, .overrideReasonRequired, .credential, .accountDisabled, .accountExpired,
             .accountExhausted, .excludedProvider: 422
        }
    }

    /// Whether an HTTP adapter should suggest a short retry after temporary contention.
    public var retryable: Bool {
        self == .lockBusy
    }
}

public struct SwitchRefusal: Error, Hashable, Codable, Sendable {
    public let code: SwitchRefusalCode
    public let detail: String

    public init(code: SwitchRefusalCode, detail: String) {
        self.code = code
        self.detail = detail
    }
}

extension SwitchRefusal {
    public static var claudeManualLoginRequired: Self {
        Self(
            code: .manualLoginRequired,
            detail: "Agent Bar does not switch Claude logins. Log in with claude /login in Terminal, then refresh.")
    }
}

public enum SwitchTarget: Hashable, Sendable {
    case recommended
    case account(AccountKey)
}

/// Validated request metadata. Resolve the optional apply flag against the same policy used for planning.
public struct SwitchIntent: Sendable {
    public let agentID: AgentID
    public let target: SwitchTarget
    public let role: AgentRole?
    public let scope: SwitchScope?
    public let apply: Bool
    public let overrideFloor: Bool
    public let reason: String?
    public let allowInUse: Bool
    public let from: AccountKey?

    public init(
        agentID: AgentID,
        target: SwitchTarget = .recommended,
        role: AgentRole? = nil,
        scope: SwitchScope? = nil,
        apply: Bool? = nil,
        overrideFloor: Bool = false,
        reason: String? = nil,
        allowInUse: Bool = false,
        from: AccountKey? = nil,
        switching: SwitchingPolicy = .init())
    {
        self.agentID = agentID
        self.target = target
        self.role = role
        self.scope = scope
        self.apply = apply ?? !switching.dryRunByDefault
        self.overrideFloor = overrideFloor
        self.reason = reason
        self.allowInUse = allowInUse
        self.from = from
    }
}

public struct SwitchPlan: Hashable, Sendable {
    public let agentID: AgentID
    public let from: AccountKey?
    public let to: AccountKey
    public let provider: AccountProvider
    public let targetRef: AccountRef
    public let scope: SwitchScope
    public let scopeSource: ScopeSource
    public let handoffRequired: Bool
    public let allowInUse: Bool
    public let overrideFloor: Bool
    public let reason: String?
    public let targetRemainingBinding: Double?
    public let floorPercent: Double?
    public let warnings: [PolicyWarning]

    /// A service can return this plan without invoking a switcher when the caller is already on the target.
    public var isNoOp: Bool {
        self.from == self.to
    }
}

public enum SwitchPlanner {
    /// Pure policy planning over one evaluation snapshot. No adapters, clocks or external state are consulted.
    public static func plan(
        _ intent: SwitchIntent,
        outcome: RecommendationOutcome,
        policy: AccountPolicy,
        capabilities: SwitchCapabilities = .current) -> Result<SwitchPlan, SwitchRefusal>
    {
        do throws(SwitchRefusal) {
            let target = try Self.target(for: intent, outcome: outcome)
            // Provider-specific by design: Claude switching is refused with manual-login guidance.
            if target.provider == .claude { throw SwitchRefusal.claudeManualLoginRequired }
            var warnings = try Self.policyWarnings(for: target, intent: intent, policy: policy)
            let from = intent.from ?? outcome.current?.accountKey
            let current = from.flatMap { outcome.evaluation.evaluation(for: $0) }
            if from != nil, current == nil { warnings.append(PolicyWarning("unknown-current")) }
            if intent.from == nil, outcome.warnings.contains(PolicyWarning("unknown-current")) {
                warnings.append(PolicyWarning("unknown-current"))
            }
            if from == target.accountKey { warnings.append(PolicyWarning("already-on-target")) }
            // A role fallback can recommend a provider handoff even before a current account is registered.
            let fromProvider = current?.provider ?? (
                intent.target == .recommended && outcome.recommendation.action == .switchProvider
                    ? outcome.evaluation.chain.first?.provider : nil)
            let decision = SwitchScopeResolver.resolve(
                requested: intent.scope,
                from: fromProvider,
                to: target.provider,
                policy: policy.switching,
                capabilities: capabilities)
            return try .success(Self.makePlan(
                intent,
                target: target,
                from: from,
                decision: decision,
                warnings: warnings))
        } catch {
            return .failure(error)
        }
    }

    private static func target(
        for intent: SwitchIntent,
        outcome: RecommendationOutcome) throws(SwitchRefusal) -> AccountEvaluation
    {
        let key: AccountKey
        switch intent.target {
        case let .account(requested):
            key = requested
        case .recommended:
            guard outcome.recommendation.action != .wait,
                  let recommended = outcome.recommendation.accountKey
            else {
                throw SwitchRefusal(code: .noRecommendation, detail: "No account switch is currently recommended")
            }
            key = recommended
        }
        guard let target = outcome.evaluation.evaluation(for: key) else {
            throw SwitchRefusal(code: .unknownTarget, detail: "Unknown target account: \(key.rawValue)")
        }
        return target
    }

    private static func policyWarnings(
        for target: AccountEvaluation,
        intent: SwitchIntent,
        policy: AccountPolicy) throws(SwitchRefusal) -> [PolicyWarning]
    {
        // A provider exclusion is a work prohibition, independent of floors, credentials or no-op targets.
        if policy.excludedProviders.contains(target.provider) {
            throw SwitchRefusal(
                code: .excludedProvider,
                detail: "Target provider \(target.provider.rawValue) "
                    + "is excluded from work by policy.excludedProviders")
        }
        if let refusal = annotationRefusal(target.reason) {
            throw refusal
        }
        var warnings = target.warnings
        let credentials = target.view.credentialState
        if credentials == .expired || credentials == .needsReauth || (!target.unrestricted && credentials != .ok) {
            throw SwitchRefusal(code: .credential, detail: "Target account credentials are unavailable")
        }
        if target.unrestricted {
            if target.exhausted { warnings.append(.exhausted(target.provider)) }
            if target.atOrBelowFloor { warnings.append(PolicyWarning("floor-override")) }
        } else {
            guard target.remainingPercentBinding != nil else {
                throw SwitchRefusal(code: .usageUnknown, detail: "Target account usage is unknown")
            }
            if target.atOrBelowFloor || target.exhausted {
                guard intent.overrideFloor else {
                    throw SwitchRefusal(code: .atFloor, detail: "Target account is at or below its usage floor")
                }
                guard let reason = intent.reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SwitchRefusal(code: .overrideReasonRequired, detail: "A floor override requires a reason")
                }
                warnings.append(PolicyWarning("floor-override"))
            }
            guard target.claimsOthers < policy.leases.maxClaimsPerAccount else {
                throw SwitchRefusal(code: .leaseCap, detail: "Target account has reached its claim limit")
            }
        }
        if target.reason == .hysteresis { warnings.append(PolicyWarning("hysteresis")) }
        if intent.apply, target.requiresApproval {
            throw SwitchRefusal(code: .approvalRequired, detail: "Applying this switch requires approval")
        }
        return warnings
    }

    private static func annotationRefusal(_ reason: IneligibilityReason?) -> SwitchRefusal? {
        switch reason {
        case .excludedProvider:
            SwitchRefusal(
                code: .excludedProvider,
                detail: "Target provider is excluded from work by policy.excludedProviders")
        case .accountDisabled:
            SwitchRefusal(code: .accountDisabled, detail: "Target account is disabled")
        case .accountExpired:
            SwitchRefusal(code: .accountExpired, detail: "Target account is expired")
        case .accountExhausted:
            SwitchRefusal(code: .accountExhausted, detail: "Target account is marked exhausted")
        case .notSignedInHere, .loginStateUnavailable, .atFloor, .usageUnknown, .claimed, .credential, .exhausted,
             .hysteresis, nil:
            nil
        }
    }

    private static func makePlan(
        _ intent: SwitchIntent,
        target: AccountEvaluation,
        from: AccountKey?,
        decision: ScopeDecision,
        warnings: [PolicyWarning]) throws(SwitchRefusal) -> SwitchPlan
    {
        let scope: SwitchScope
        let source: ScopeSource
        let handoff: Bool
        var warnings = warnings
        switch decision {
        case let .credentialSwitch(resolvedScope, resolvedSource):
            scope = resolvedScope
            source = resolvedSource
            handoff = false
        case let .handoff(resolvedSource, scopeWarnings):
            scope = .agent
            source = resolvedSource
            handoff = true
            warnings.append(contentsOf: scopeWarnings)
        case let .refused(code, detail):
            throw SwitchRefusal(code: code, detail: detail)
        }
        guard let key = target.accountKey else {
            throw SwitchRefusal(code: .unknownTarget, detail: "Target account has no account key")
        }
        var seen: Set<PolicyWarning> = []
        return SwitchPlan(
            agentID: intent.agentID,
            from: from,
            to: key,
            provider: target.provider,
            targetRef: target.view.ref,
            scope: scope,
            scopeSource: source,
            handoffRequired: handoff,
            allowInUse: intent.allowInUse,
            overrideFloor: intent.overrideFloor,
            reason: intent.reason,
            targetRemainingBinding: target.remainingPercentBinding,
            floorPercent: target.floorPercent,
            warnings: warnings.filter { seen.insert($0).inserted })
    }
}

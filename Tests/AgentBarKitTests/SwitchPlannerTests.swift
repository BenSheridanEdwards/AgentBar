import AgentBarKit
import Foundation
import Testing

struct SwitchPlannerTests {
    private static let agentID = AgentID(rawValue: "exec-auth-refactor")!

    @Test
    func `recommended switch preserves target and caller metadata`() throws {
        let intent = SwitchIntent(
            agentID: Self.agentID,
            role: .executor,
            allowInUse: true,
            from: key("codex-1"))
        let outcome = self.outcome(current: "codex-1")
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy).get()
        let target = try #require(outcome.evaluation.evaluation(for: key("codex-2")))
        #expect(plan.agentID == Self.agentID)
        #expect(plan.from == key("codex-1"))
        #expect(plan.to == key("codex-2"))
        #expect(plan.provider == .codex)
        #expect(plan.targetRef == target.view.ref)
        #expect(plan.scope == .agent)
        #expect(plan.scopeSource == .default)
        #expect(!plan.handoffRequired)
        #expect(plan.allowInUse)
        #expect(!plan.overrideFloor)
        #expect(plan.reason == nil)
        #expect(plan.targetRemainingBinding == 40)
        #expect(plan.floorPercent == 25)
        #expect(plan.warnings.isEmpty)
        #expect(!plan.isNoOp)
    }

    @Test(arguments: [false, true])
    func `recommended wait is refused even when it names a future target`(_ empty: Bool) {
        let accounts = empty ? [] : [Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 22)])]
        let outcome = self.outcome(accounts: accounts)
        #expect(outcome.recommendation.action == .wait)
        #expect((outcome.recommendation.accountKey == nil) == empty)
        let result = SwitchPlanner.plan(
            SwitchIntent(agentID: Self.agentID),
            outcome: outcome,
            policy: Fixtures.workedPolicy)
        #expect(Self.refusalCode(result) == .noRecommendation)
    }

    @Test(arguments: [false, true])
    func `recommended stay creates a no op plan and recovers the current account`(_ explicitFrom: Bool) throws {
        let intent = SwitchIntent(agentID: Self.agentID, from: explicitFrom ? key("codex-2") : nil)
        let outcome = self.outcome(current: "codex-2")
        #expect(outcome.recommendation.action == .stay)
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy).get()
        #expect(plan.from == key("codex-2"))
        #expect(plan.to == key("codex-2"))
        #expect(plan.isNoOp)
        #expect(plan.warnings.contains(PolicyWarning("already-on-target")))
    }

    @Test(arguments: [0.0, 22.0, 25.0, 25.01, 100.0])
    func `explicit floored targets require remaining usage strictly above the floor`(_ remaining: Double) throws {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, remaining)])
        let outcome = self.outcome(accounts: [view])
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("codex-1")))
        let result = SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy)
        if remaining <= 25 {
            #expect(Self.refusalCode(result) == .atFloor)
        } else {
            let plan = try result.get()
            #expect(try abs(#require(plan.targetRemainingBinding) - remaining) < 0.000001)
            #expect(!plan.warnings.contains(PolicyWarning("floor-override")))
        }
    }

    @Test(arguments: [0.0, 22.0, 25.0], [nil, "", " \n\t", "Finish the current atomic step"] as [String?])
    func `floor overrides require a nonblank reason and retain it`(_ remaining: Double, _ reason: String?) throws {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, remaining)])
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("codex-1")),
            overrideFloor: true,
            reason: reason)
        let result = SwitchPlanner.plan(
            intent,
            outcome: self.outcome(accounts: [view]),
            policy: Fixtures.workedPolicy)
        if reason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            #expect(Self.refusalCode(result) == .overrideReasonRequired)
        } else {
            let plan = try result.get()
            #expect(plan.overrideFloor)
            #expect(plan.reason == reason)
            #expect(plan.warnings.contains(PolicyWarning("floor-override")))
        }
    }

    @Test(arguments: Self.unknownUsageCases, [false, true])
    func `healthy unknown usage switches with a warning`(_ view: AccountUsageView, _ overrideFloor: Bool) throws {
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("codex-1")),
            overrideFloor: overrideFloor,
            reason: "Continue explicitly")
        let result = SwitchPlanner.plan(
            intent,
            outcome: self.outcome(accounts: [view]),
            policy: Fixtures.workedPolicy)
        let plan = try result.get()
        #expect(plan.warnings.contains(.usageUnknown))
        #expect(SwitchResult(plan: plan, applied: false).warnings.contains("usage-unknown"))
    }

    @Test(arguments: [true, false])
    func `unknown usage respects retry cooldown until expiry`(_ active: Bool) {
        let view = AccountUsageView(
            ref: .init(provider: .codex, source: .codexSystem, opaqueID: "live"),
            accountKey: key("codex-1"),
            label: "Codex",
            credentialState: .ok,
            usageRetryAt: Fixtures.now.addingTimeInterval(active ? 60 : -1))
        let result = SwitchPlanner.plan(
            .init(agentID: Self.agentID, target: .account(key("codex-1"))),
            outcome: self.outcome(accounts: [view]),
            policy: Fixtures.workedPolicy)
        #expect(Self.refusalCode(result) == (active ? .usageUnknown : nil))
    }

    private static var unknownUsageCases: [AccountUsageView] {
        [
            Fixtures.view("codex-1"),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, nil)]),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80, synthetic: true)]),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80)], dataConfidence: .estimated),
            Fixtures.view(
                "codex-1",
                windows: [Fixtures.sample(.session, 80)],
                measuredAt: Fixtures.now.addingTimeInterval(-601)),
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80)], measuredAt: nil),
        ]
    }

    @Test(arguments: [CredentialState.ok, .expired, .needsReauth, .unknown], [false, true])
    func `credential checks apply to floored and unrestricted targets`(
        _ credential: CredentialState,
        _ unrestricted: Bool) throws
    {
        let account = unrestricted ? "opencodego" : "codex-1"
        let view = Fixtures.view(account, credentialState: credential, windows: [Fixtures.sample(.session, 80)])
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key(account)))
        let result = SwitchPlanner.plan(
            intent,
            outcome: self.outcome(accounts: [view]),
            policy: Fixtures.workedPolicy)
        if credential == .ok || (unrestricted && credential == .unknown) {
            #expect(try result.get().to == key(account))
        } else {
            #expect(Self.refusalCode(result) == .credential)
        }
    }

    @Test(arguments: [CredentialState.expired, .needsReauth, .unknown])
    func `floor overrides never bypass floored credential failures`(_ credential: CredentialState) {
        let view = Fixtures.view("codex-1", credentialState: credential, windows: [Fixtures.sample(.session, 0)])
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("codex-1")),
            overrideFloor: true,
            reason: "Continue explicitly")
        let result = SwitchPlanner.plan(
            intent,
            outcome: self.outcome(accounts: [view]),
            policy: Fixtures.workedPolicy)
        #expect(Self.refusalCode(result) == .credential)
    }

    @Test(arguments: [false, true], [nil, 0.0, 8.0, 80.0] as [Double?])
    func `planners can explicitly choose OpenCode Go under either subagent ordering`(
        _ subagentFirst: Bool,
        _ remaining: Double?) throws
    {
        let policy = Fixtures.policy(subagentFirst: subagentFirst)
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, remaining)])
        let input = PolicyInput(
            role: .planner,
            accounts: Fixtures.replacing(view),
            claims: ClaimSnapshot(counts: [key("opencodego"): 100]),
            current: key("claude-2"),
            now: Fixtures.now)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(input)
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("opencodego")),
            role: .planner,
            apply: true,
            from: key("claude-2"))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.to == key("opencodego"))
        #expect(plan.handoffRequired)
        #expect(plan.scope == .agent)
        #expect(plan.floorPercent == nil)
        #expect(!plan.overrideFloor)
        #expect(plan.warnings.contains(.exhausted(.opencodego)) == (remaining == 0))
        #expect(Set(plan.warnings).count == plan.warnings.count)
    }

    @Test(arguments: [0.0, 9.0, 10.0, 11.0])
    func `an unrestricted soft floor never blocks explicit choice`(_ remaining: Double) throws {
        var policy = Fixtures.workedPolicy
        policy.providers[.opencodego]?.floor = .percent(10)
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, remaining)])
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("opencodego")))
        let outcome = self.outcome(accounts: [view], policy: policy)
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.floorPercent == 10)
        #expect(plan.targetRemainingBinding == remaining)
        #expect(plan.handoffRequired)
        if remaining <= 10 {
            #expect(plan.warnings.contains(PolicyWarning("floor-override")))
        }
    }

    @Test
    func `an explicit choice can cross the hysteresis band`() throws {
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 28)])
        let input = PolicyInput(accounts: [view], latches: Self.latches(for: "codex-1"), now: Fixtures.now)
        let outcome = Fixtures.policyEngine().recommend(input)
        #expect(outcome.evaluation.evaluation(for: key("codex-1"))?.reason == .hysteresis)
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("codex-1")))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy).get()
        #expect(plan.warnings.contains(PolicyWarning("hysteresis")))
        #expect(!plan.overrideFloor)
    }

    @Test
    func `unrestricted targets remain explicit choices while latched`() throws {
        var policy = Fixtures.workedPolicy
        policy.providers[.opencodego]?.floor = .percent(10)
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 12)])
        let input = PolicyInput(
            accounts: [view],
            claims: ClaimSnapshot(counts: [key("opencodego"): 100]),
            latches: Self.latches(for: "opencodego"),
            now: Fixtures.now)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(input)
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("opencodego")))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.to == key("opencodego"))
        #expect(plan.handoffRequired)
    }

    @Test
    func `unrestricted exhaustion warns even without a warning threshold on another provider`() throws {
        var policy = Fixtures.workedPolicy
        policy.excludedProviders = [] // Exercise explicitly enabled Grok adapter policy.
        policy.providers[.grok] = ProviderPolicy(
            floor: .none,
            unrestricted: true,
            bindingWindows: [.credits])
        let view = Fixtures.view("grok-1", windows: [Fixtures.sample(.credits, 0)])
        let outcome = self.outcome(accounts: [view], policy: policy)
        #expect(outcome.evaluation.evaluation(for: key("grok-1"))?.warnings.isEmpty == true)
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("grok-1")))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.warnings == [.exhausted(.grok)])
    }

    @Test
    func `explicit targets do not inherit warnings from an unrelated recommendation`() throws {
        let policy = Fixtures.policy(subagentFirst: true)
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 8)])
        let input = PolicyInput(role: .subagent, accounts: Fixtures.replacing(view), now: Fixtures.now)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(input)
        #expect(outcome.recommendation.accountKey == key("opencodego"))
        #expect(outcome.warnings.contains(.low(.opencodego)))
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("codex-2")))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.warnings.isEmpty)
    }

    @Test(arguments: Self.claimCases, ClaimTarget.allCases)
    func `peer claims do not block switching after floor and hysteresis exceptions`(
        _ claims: ClaimCase,
        _ target: ClaimTarget) throws
    {
        let policy = Fixtures.workedPolicy
        let account = key("codex-1")
        let view = Fixtures.view("codex-1", windows: [Fixtures.sample(.session, target.remaining)])
        let input = PolicyInput(
            accounts: [view],
            claims: ClaimSnapshot(counts: [account: claims.count], heldByCaller: claims.held ? [account] : []),
            latches: target == .hysteresis ? Self.latches(for: "codex-1") : [:],
            now: Fixtures.now)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(input)
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(account),
            overrideFloor: target == .floor,
            reason: target == .floor ? "Finish the current step" : nil)
        let result = SwitchPlanner.plan(intent, outcome: outcome, policy: policy)
        #expect(try result.get().to == account)
    }

    struct ClaimCase: Sendable {
        let count: Int
        let held: Bool
    }

    private static let claimCases = [
        ClaimCase(count: 0, held: false),
        ClaimCase(count: 1, held: false),
        ClaimCase(count: 2, held: false),
        ClaimCase(count: 3, held: false),
        ClaimCase(count: 0, held: true),
        ClaimCase(count: 2, held: true),
        ClaimCase(count: 3, held: true),
    ]

    enum ClaimTarget: CaseIterable, Sendable {
        case healthy, floor, hysteresis

        var remaining: Double {
            switch self {
            case .healthy: 80
            case .floor: 22
            case .hysteresis: 28
            }
        }
    }

    @Test(arguments: [false, true], ["codex-2", "opencodego"])
    func `approval is required only for applied requests`(_ apply: Bool, _ account: String) throws {
        let provider: AccountProvider = account == "codex-2" ? .codex : .opencodego
        var policy = Fixtures.workedPolicy
        policy.providers[provider, default: ProviderPolicy()].requiresApproval = true
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key(account)), apply: apply)
        let result = SwitchPlanner.plan(intent, outcome: self.outcome(policy: policy), policy: policy)
        if apply {
            #expect(Self.refusalCode(result) == .approvalRequired)
        } else {
            #expect(try result.get().to == key(account))
        }
    }

    @Test(arguments: [false, true], [nil, false, true] as [Bool?])
    func `omitted apply uses config and explicit apply overrides it`(_ dryRunByDefault: Bool, _ apply: Bool?) throws {
        var policy = Fixtures.workedPolicy
        policy.switching.dryRunByDefault = dryRunByDefault
        policy.providers[.codex, default: ProviderPolicy()].requiresApproval = true
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("codex-2")),
            apply: apply,
            switching: policy.switching)
        let effectiveApply = apply ?? !dryRunByDefault
        #expect(intent.apply == effectiveApply)
        let result = SwitchPlanner.plan(intent, outcome: self.outcome(policy: policy), policy: policy)
        if effectiveApply {
            #expect(Self.refusalCode(result) == .approvalRequired)
        } else {
            #expect(try result.get().to == key("codex-2"))
        }
    }

    @Test
    func `an unknown explicit account is refused`() {
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("missing")))
        let result = SwitchPlanner.plan(intent, outcome: self.outcome(), policy: Fixtures.workedPolicy)
        #expect(Self.refusalCode(result) == .unknownTarget)
    }

    @Test
    func `an explicit account can be outside the role chain`() throws {
        var policy = Fixtures.workedPolicy
        // Allow Grok explicitly: this test covers targets outside the role chain, not the default exclusion.
        policy.excludedProviders = []
        policy.roles[.executor] = RolePolicy(
            chain: .links([.account(key("codex-1")), .account(key("codex-2"))]),
            fallbackChain: .some(nil))
        let view = Fixtures.view("grok-1", windows: [Fixtures.sample(.credits, 80)])
        let outcome = self.outcome(accounts: Fixtures.replacing(view), current: "codex-2", policy: policy)
        #expect(outcome.evaluation.evaluation(for: key("grok-1"))?.preferenceRank == nil)
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("grok-1")), role: .executor)
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.to == key("grok-1"))
        #expect(plan.handoffRequired)
        #expect(plan.scope == .agent)
    }

    @Test(arguments: SwitchScope.allCases, [nil, .agent, .machine] as [SwitchScope?])
    func `planner resolves Codex scopes under both configured defaults`(
        _ defaultScope: SwitchScope,
        _ requested: SwitchScope?) throws
    {
        var policy = Fixtures.workedPolicy
        policy.switching.defaultScope[.codex] = defaultScope
        let intent = SwitchIntent(agentID: Self.agentID, scope: requested, from: key("codex-1"))
        let plan = try SwitchPlanner.plan(
            intent,
            outcome: self.outcome(current: "codex-1", policy: policy),
            policy: policy).get()
        #expect(plan.scope == (requested ?? defaultScope))
        #expect(plan.scopeSource == (requested == nil ? .default : .request))
        #expect(!plan.handoffRequired)
    }

    @Test
    func `unsupported same provider scope becomes a planner refusal`() {
        let view = Fixtures.view("claude-1", windows: [Fixtures.sample(.session, 80)])
        let outcome = self.outcome(accounts: Fixtures.replacing(view), current: "claude-2")
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("claude-1")),
            scope: .agent,
            from: key("claude-2"))
        let result = SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy)
        #expect(Self.refusalCode(result) == .manualLoginRequired)
    }

    @Test(arguments: ["grok-1", "opencodego"])
    func `provider handoffs report agent scope and warn about an ignored machine request`(_ account: String) throws {
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key(account)),
            scope: .machine,
            from: key("codex-1"))
        let policy = AccountPolicy(excludedProviders: [])
        let outcome = AccountPolicyEngine(policy: policy).recommend(PolicyInput(
            accounts: Fixtures.workedInventory, current: key("codex-1"), now: Fixtures.now))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: policy).get()
        #expect(plan.handoffRequired)
        #expect(plan.scope == .agent)
        #expect(plan.scopeSource == .request)
        #expect(plan.warnings.contains(PolicyWarning("scope-ignored-for-handoff")))
    }

    @Test
    func `unknown current accounts do not invent a provider handoff`() throws {
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("codex-2")),
            from: key("unknown"))
        let outcome = self.outcome(current: "unknown")
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy).get()
        #expect(plan.from == key("unknown"))
        #expect(plan.scope == .agent)
        #expect(!plan.handoffRequired)
        #expect(plan.warnings.contains(PolicyWarning("unknown-current")))
    }

    @Test
    func `unknown current warnings survive when the intent has no from account`() throws {
        let intent = SwitchIntent(agentID: Self.agentID, target: .account(key("codex-2")))
        let plan = try SwitchPlanner.plan(
            intent,
            outcome: self.outcome(current: "unknown"),
            policy: Fixtures.workedPolicy).get()
        #expect(plan.from == nil)
        #expect(plan.warnings.contains(PolicyWarning("unknown-current")))
        #expect(Set(plan.warnings).count == plan.warnings.count)
    }

    @Test
    func `planner fallback before registering a current account remains a provider handoff`() throws {
        let input = PolicyInput(role: .planner, accounts: Fixtures.workedInventory, now: Fixtures.now)
        let outcome = Fixtures.policyEngine().recommend(input)
        #expect(outcome.recommendation.action == .switchProvider)
        let intent = SwitchIntent(agentID: Self.agentID, role: .planner)
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: Fixtures.workedPolicy).get()
        #expect(plan.from == nil)
        #expect(plan.to == key("opencodego"))
        #expect(plan.handoffRequired)
        #expect(plan.scope == .agent)
    }

    @Test
    func `recommended stay on OpenCode Go remains recognizable as a no op`() throws {
        let view = Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 80)])
        let outcome = self.outcome(accounts: [view], current: "opencodego")
        #expect(outcome.recommendation.action == .stay)
        let plan = try SwitchPlanner.plan(
            SwitchIntent(agentID: Self.agentID),
            outcome: outcome,
            policy: Fixtures.workedPolicy).get()
        #expect(plan.isNoOp)
        #expect(plan.from == plan.to)
        #expect(plan.warnings.contains(PolicyWarning("already-on-target")))
    }

    @Test
    func `scope capabilities can add per agent Claude support without changing the planner`() {
        let view = Fixtures.view("claude-1", windows: [Fixtures.sample(.session, 80)])
        let outcome = self.outcome(accounts: Fixtures.replacing(view), current: "claude-2")
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key("claude-1")),
            scope: .agent,
            from: key("claude-2"))
        var capabilities = SwitchCapabilities.current
        capabilities.supportedScopes[.claude] = [.agent, .machine]
        let result = SwitchPlanner.plan(
            intent,
            outcome: outcome,
            policy: Fixtures.workedPolicy,
            capabilities: capabilities)
        #expect(Self.refusalCode(result) == .manualLoginRequired)
    }

    @Test(arguments: [
        ("codex-2", "codex-1"), ("opencodego", "codex-1"),
        ("codex-2", "codex-2"), ("opencodego", "opencodego"),
    ])
    func `the null switcher refuses credential switches handoffs and no ops`(
        _ account: String,
        _ current: String) async throws
    {
        let intent = SwitchIntent(
            agentID: Self.agentID,
            target: .account(key(account)),
            apply: true,
            from: key(current))
        let plan = try SwitchPlanner
            .plan(intent, outcome: self.outcome(current: current), policy: Fixtures.workedPolicy).get()
        #expect(plan.isNoOp == (account == current))
        let switcher: any AccountSwitcher = UnavailableAccountSwitcher()
        do {
            _ = try await switcher.perform(plan)
            Issue.record("The unavailable switcher must always refuse")
        } catch {
            #expect(error.code == .switcherUnavailable)
            #expect(!error.detail.isEmpty)
        }
    }

    @Test(arguments: SwitchRefusalCode.allCases)
    func `switch execution refusals have stable codes and exit statuses`(
        _ code: SwitchRefusalCode) throws
    {
        let expected: [SwitchRefusalCode: (String, Int32)] = [
            .excludedProvider: ("excluded-provider", 1),
            .atFloor: ("at-floor", 1),
            .usageUnknown: ("usage-unknown", 1),
            .leaseConflict: ("lease-conflict", 75),
            .guiSessionRequired: ("gui-session-required", 1),
            .adapterFailed: ("adapter-failed", 69),
            .manualLoginRequired: ("manual-login-required", 69),
            .leaseCap: ("lease-cap", 75),
            .lockBusy: ("lock-busy", 75),
            .liveAccountInUse: ("live-account-in-use", 75),
            .handoffTargetNotLive: ("handoff-target-not-live", 75),
            .scopeUnsupported: ("scope-unsupported", 1),
            .unknownTarget: ("unknown-target", 64),
            .noRecommendation: ("no-recommendation", 1),
            .approvalRequired: ("approval-required", 1),
            .overrideReasonRequired: ("override-reason-required", 1),
            .credential: ("credential", 1),
            .switcherUnavailable: ("switcher-unavailable", 69),
            .accountDisabled: ("account-disabled", 1),
            .accountExpired: ("account-expired", 1),
            .accountExhausted: ("account-exhausted", 1),
        ]
        let (raw, exitCode) = try #require(expected[code])
        #expect(code.rawValue == raw)
        #expect(code.exitCode == exitCode)
        let data = try AgentBarJSON.encoder().encode(code)
        #expect(try AgentBarJSON.decoder().decode(SwitchRefusalCode.self, from: data) == code)
    }

    @Test
    func `switch refusals use stable wire codes`() throws {
        let refusal = SwitchRefusal(code: .overrideReasonRequired, detail: "A reason is required")
        let data = try AgentBarJSON.encoder().encode(refusal)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["code": "override-reason-required", "detail": "A reason is required"])
        #expect(try AgentBarJSON.decoder().decode(SwitchRefusal.self, from: data) == refusal)
    }

    @Test(arguments: ["exec-auth-refactor", "a.b_c-1", "a", "0", String(repeating: "x", count: 48)])
    func `switch agent identifiers validate and round trip as strings`(_ raw: String) throws {
        let value = try AgentID(validating: raw)
        #expect(AgentID(rawValue: raw) == value)
        let encoded = try AgentBarJSON.encoder().encode(value)
        #expect(String(bytes: encoded, encoding: .utf8) == "\"\(raw)\"")
        #expect(try AgentBarJSON.decoder().decode(AgentID.self, from: encoded) == value)
    }

    @Test(arguments: ["", "_x", ".x", "-x", "Agent", "a/b", "a b", "ａ", String(repeating: "x", count: 49)])
    func `invalid switch agent identifiers fail every entry point`(_ raw: String) throws {
        #expect(AgentID(rawValue: raw) == nil)
        #expect(throws: IdentifierError.self) { try AgentID(validating: raw) }
        let data = try AgentBarJSON.encoder().encode(raw)
        do {
            _ = try AgentBarJSON.decoder().decode(AgentID.self, from: data)
            Issue.record("Invalid agent identifiers must not decode")
        } catch DecodingError.dataCorrupted {}
    }

    @Test
    func `switch agent identifier validation reports the matching error`() {
        #expect(throws: IdentifierError.empty) { try AgentID(validating: "") }
        #expect(throws: IdentifierError.tooLong(max: 48)) {
            try AgentID(validating: String(repeating: "x", count: 49))
        }
        #expect(throws: IdentifierError.invalidCharacters) { try AgentID(validating: "_x") }
    }

    private func outcome(
        accounts: [AccountUsageView] = Fixtures.workedInventory,
        current: String? = nil,
        policy: AccountPolicy = Fixtures.workedPolicy) -> RecommendationOutcome
    {
        Fixtures.policyEngine(policy: policy).recommend(PolicyInput(
            accounts: accounts,
            current: current.map(key),
            now: Fixtures.now))
    }

    private static func refusalCode(_ result: Result<SwitchPlan, SwitchRefusal>) -> SwitchRefusalCode? {
        guard case let .failure(refusal) = result else { return nil }
        return refusal.code
    }

    private static func latches(for account: String) -> [AccountKey: FloorLatch] {
        let accountKey = key(account)
        return [accountKey: FloorLatch(
            accountKey: accountKey,
            window: .session,
            releaseAt: utc("2026-10-23T16:40:00Z"),
            latchedAt: Fixtures.now.addingTimeInterval(-60))]
    }
}

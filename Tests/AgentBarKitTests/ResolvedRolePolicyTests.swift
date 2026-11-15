import Testing
@testable import AgentBarKit

struct ResolvedRolePolicyTests {
    @Test(arguments: AgentRole.allCases)
    func `default roles preserve primary order and fallback source`(_ role: AgentRole) {
        let result = AccountPolicy.default.resolvedRole(role)
        let executor: [ChainLink] = [
            .account(key("codex-1")), .account(key("codex-2")),
            .account(key("opencodego")),
        ]
        let openCode: [ChainLink] = [.account(key("opencodego")), .account(key("opencodego-2"))]
        let planner: [ChainLink] = [.account(key("claude-1")), .account(key("claude-2"))]
        #expect(result.role == role)
        #expect(result.onExhausted == .fallback)
        #expect(result.maxWaitMinutes == nil)
        switch role {
        case .planner, .reviewer, .verify:
            #expect(result.links == planner)
            #expect(result.fallbackLinks == openCode)
            #expect(result.fallbackSource == nil)
        case .executor, .subagent, .experiment:
            let build = Array(executor.prefix(2)) + planner + openCode
            let links = role == .executor ? build : role == .experiment ? openCode : executor +
                (role == .executor ? [.account(key("opencodego-2"))] : [])
            #expect(result.links == links)
            #expect(result.fallbackLinks.isEmpty)
            #expect(result.fallbackSource == nil)
        }
    }

    @Test(arguments: AgentRole.allCases)
    func `default effective order excludes all Grok accounts`(
        role: AgentRole)
    {
        let otherGrok = AccountUsageView(
            ref: AccountRef(provider: .grok, source: .grokManaged, opaqueID: "grok-gmail"),
            accountKey: key("grok-gmail"),
            label: "Grok Gmail",
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.credits, 100))],
            dataConfidence: .exact,
            measuredAt: Fixtures.now)
        let inventory = Fixtures.workedInventory + [otherGrok]
        let engine = AccountPolicyEngine(policy: .default)
        let evaluated = engine.evaluate(PolicyInput(role: role, accounts: inventory, now: Fixtures.now))
        let expected = switch role {
        case .planner, .reviewer, .verify: ["claude-1", "claude-2", "opencodego"]
        case .experiment: ["opencodego"]
        case .executor: ["codex-1", "codex-2", "claude-1", "claude-2", "opencodego"]
        case .subagent: ["codex-1", "codex-2", "opencodego"]
        }
        #expect(evaluated.chain.map(\.accountKey) == expected.map(key))
        #expect(evaluated.evaluation(for: key("grok-gmail"))?.preferenceRank == nil)
        let outcome = engine.recommend(PolicyInput(role: role, accounts: [otherGrok], now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == nil)
    }

    @Test(arguments: [OnExhausted.wait, .fallback])
    func `reviewer inherits planner policy and preserves its own role`(_ exhausted: OnExhausted) {
        var policy = AccountPolicy.default
        policy.roles[.planner]?.onExhausted = exhausted
        policy.roles[.planner]?.maxWaitMinutes = .some(60)
        let planner = policy.resolvedRole(.planner)
        let reviewer = policy.resolvedRole(.reviewer)
        #expect(reviewer.role == .reviewer)
        #expect(reviewer.links == planner.links)
        #expect(reviewer.onExhausted == exhausted)
        #expect(reviewer.fallbackLinks == planner.fallbackLinks)
        #expect(reviewer.fallbackSource == nil)
        #expect(reviewer.maxWaitMinutes == 60)
    }

    @Test
    func `reviewer can override every inherited setting`() {
        var policy = AccountPolicy.default
        policy.roles[.reviewer] = RolePolicy(
            chain: .role(.planner),
            onExhausted: .wait,
            fallbackChain: .some(.links([.account(key("grok-1"))])),
            maxWaitMinutes: .some(90))
        let result = policy.resolvedRole(.reviewer)
        #expect(result.links == policy.resolvedRole(.planner).links)
        #expect(result.onExhausted == .wait)
        #expect(result.fallbackLinks == [.account(key("grok-1"))])
        #expect(result.fallbackSource == nil)
        #expect(result.maxWaitMinutes == 90)
    }

    @Test(arguments: [false, true], [false, true])
    func `explicit null clears inherited optional settings independently`(_ clearFallback: Bool, _ clearWait: Bool) {
        var policy = AccountPolicy.default
        policy.roles[.planner]?.maxWaitMinutes = .some(60)
        policy.roles[.reviewer]?.fallbackChain = clearFallback ? .some(nil) : nil
        policy.roles[.reviewer]?.maxWaitMinutes = clearWait ? .some(nil) : nil
        let result = policy.resolvedRole(.reviewer)
        #expect(result.fallbackLinks.isEmpty == clearFallback)
        #expect(result.fallbackSource == nil)
        #expect(result.maxWaitMinutes == (clearWait ? nil : 60))
    }

    @Test
    func `fallback role selects only primary links even when fallbacks refer back`() {
        var policy = AccountPolicy.default
        policy.roles[.planner]?.fallbackChain = .some(.role(.executor))
        policy.roles[.executor]?.fallbackChain = .some(.role(.planner))
        let planner = policy.resolvedRole(.planner)
        let executor = policy.resolvedRole(.executor)
        #expect(planner.fallbackLinks == executor.links)
        #expect(executor.fallbackLinks == planner.links)
        #expect(planner.fallbackSource == .executor)
        #expect(executor.fallbackSource == .planner)
        #expect(policy.roleAliasCycles().isEmpty)
    }

    @Test
    func `fallback can name an alias of the same primary role`() {
        var policy = AccountPolicy.default
        policy.roles[.planner]?.fallbackChain = .some(.role(.reviewer))
        let result = policy.resolvedRole(.planner)
        #expect(result.fallbackLinks == result.links)
        #expect(result.fallbackSource == .reviewer)
        #expect(policy.roleAliasCycles().isEmpty)
    }

    @Test
    func `transitive aliases inherit settings at each level`() {
        var policy = AccountPolicy.default
        policy.roles[.planner]?.onExhausted = .wait
        policy.roles[.reviewer]?.maxWaitMinutes = .some(30)
        policy.roles[.subagent] = RolePolicy(chain: .role(.reviewer))
        let result = policy.resolvedRole(.subagent)
        #expect(result.links == policy.resolvedRole(.planner).links)
        #expect(result.onExhausted == .wait)
        #expect(result.maxWaitMinutes == 30)
        #expect(result.fallbackSource == nil)
    }

    @Test(arguments: AgentRole.allCases)
    func `missing roles use role specific defaults`(_ role: AgentRole) {
        let empty = AccountPolicy(roles: [:])
        #expect(empty.resolvedRole(role) == AccountPolicy.default.resolvedRole(role))
    }

    @Test(arguments: AgentRole.allCases)
    func `self aliases safely resolve to role defaults`(_ role: AgentRole) {
        var policy = AccountPolicy.default
        policy.roles[role] = RolePolicy(chain: .role(role))
        #expect(policy.roleAliasCycles() == [[role]])
        #expect(policy.resolvedRole(role) == AccountPolicy.default.resolvedRole(role))
    }

    @Test
    func `cycles are found once and involved roles use defaults`() {
        var policy = AccountPolicy.default
        policy.roles[.planner] = RolePolicy(chain: .role(.reviewer))
        policy.roles[.reviewer] = RolePolicy(chain: .role(.planner))
        #expect(policy.roleAliasCycles() == [[.planner, .reviewer]])
        for role in AgentRole.allCases {
            #expect(policy.resolvedRole(role) == AccountPolicy.default.resolvedRole(role))
        }
    }

    @Test
    func `restoring a default alias cannot leave a second cycle unresolved`() {
        var policy = AccountPolicy.default
        policy.roles[.planner] = RolePolicy(chain: .role(.reviewer))
        policy.roles[.reviewer] = RolePolicy(chain: .role(.reviewer))
        #expect(policy.roleAliasCycles() == [[.reviewer]])
        for role in AgentRole.allCases {
            #expect(policy.resolvedRole(role) == AccountPolicy.default.resolvedRole(role))
        }
    }
}

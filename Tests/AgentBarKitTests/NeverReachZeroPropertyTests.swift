import Foundation
import Testing
@testable import AgentBarKit

struct NeverReachZeroPropertyTests {
    @Test(arguments: Array(0..<200), [AccountSelection.priority, .balanced])
    func `seeded reading sequences never hold a cooldown past its end or start one from unknown usage`(
        _ seed: Int, _ selection: AccountSelection)
    {
        var policy = Fixtures.workedPolicy
        policy.selection = selection
        let engine = AccountPolicyEngine(policy: policy)
        var generator = SeededGenerator(seed: UInt64(seed) + 1)
        var now = Fixtures.now
        var latches: [AccountKey: FloorLatch] = [:]
        for step in 0..<6 {
            now = now.addingTimeInterval(Double(generator.next() % 20000))
            let fresh = step == 0 || generator.next() % 3 == 0
            let known = step == 0 || generator.next() % 3 != 2
            let reset: Date? = seed % 2 == 0 ? nil : Fixtures.now.addingTimeInterval(7200)
            let view = Fixtures.view(
                "codex-1",
                windows: [
                    WindowSample(
                        kind: .session,
                        usedPercent: known ? (step == 0 ? 90 : 40) : nil,
                        resetsAt: reset,
                        windowMinutes: 300),
                ],
                measuredAt: fresh ? now : now.addingTimeInterval(-601))
            let previous = latches
            latches = engine.updatedLatches(previous: previous, accounts: [view], now: now)
            for (key, latch) in latches {
                #expect(previous[key] != nil || (fresh && known && step == 0))
                if let end = latch.releaseAt {
                    #expect(now < end)
                } else {
                    #expect(now < latch.latchedAt.addingTimeInterval(300 * 60))
                }
                if let old = previous[key], old.latchedAt == latch.latchedAt {
                    #expect(old.releaseAt == latch.releaseAt)
                }
            }
        }
    }

    @Test(arguments: Array(0..<500), [AccountSelection.priority, .balanced])
    func `seeded inventories never recommend exhausted or floored accounts`(
        _ iteration: Int, _ selection: AccountSelection) throws
    {
        var generator = SeededGenerator(seed: 0xA6E1_7BA2 &+ UInt64(iteration))
        var policy = self.policy(using: &generator)
        policy.selection = selection
        let input = self.input(policy: policy, using: &generator)
        let engine = Fixtures.policyEngine(policy: policy)
        let outcome = engine.recommend(input)
        let result = outcome.recommendation
        let candidates = self.candidates(for: outcome.evaluation, policy: policy, now: input.now)
        let eligible = candidates.filter(\.isEligible)

        // I1: every move or stay has an eligible target, including allowed off-chain choices.
        if result.action != .wait {
            let target = try #require(outcome.target)
            #expect(target.isEligible)
            #expect(target.provider != .grok)
            #expect(!target.exhausted)
            #expect(!target.atOrBelowFloor)
            #expect(result.accountKey == target.accountKey)
            if let floor = target.floorPercent {
                #expect(target.view.credentialState == .ok)
                if target.usageFresh, let remaining = target.remainingPercentBinding {
                    #expect(remaining > floor)
                } else {
                    #expect(target.remainingPercentBinding == nil)
                    #expect(target.warnings.contains(.usageUnknown))
                    // Off-chain stays are singleton groups; otherwise inspect the target's consecutive provider run.
                    let group = candidates.split(whereSeparator: { $0.provider != target.provider })
                        .first { group in group.contains { $0.accountKey == target.accountKey } } ?? [target][...]
                    #expect(!group.contains { candidate in
                        candidate.isEligible && candidate.usageFresh &&
                            candidate.remainingPercentBinding.map { $0 > floor } == true
                    })
                }
            }
        }

        // I2: crossing a floor must never produce a stay result.
        if outcome.current?.atOrBelowFloor == true {
            #expect(result.action != .stay)
        }

        // I3: a wait has no eligible account in the role's selected candidates.
        if result.action == .wait {
            #expect(eligible.isEmpty)
            #expect(!result.handoffRequired)
        }

        // I4: a new caller receives the first eligible preference, including fallback ranks.
        if selection == .priority, outcome.current == nil, result.action != .wait {
            let firstGroup = eligible.prefix { $0.provider == eligible.first?.provider }
            let preferred = firstGroup.first { $0.remainingPercentBinding != nil } ?? eligible.first
            #expect(result.accountKey == preferred?.accountKey)
            #expect(result.preferenceRank == preferred?.preferenceRank)
        }
        // I4b: balanced new callers stay in the first eligible group within its score margin.
        if selection == .balanced, input.current == nil, let target = outcome.target,
           let targetScore = engine.score(target)
        {
            let group = engine.firstEligibleTier(in: candidates)
            #expect(group.contains { $0.accountKey == target.accountKey })
            let margin = policy.defaultScope(for: target.provider) == .machine
                ? policy.balance.stayMarginPercent : 0
            for candidate in group {
                if let score = engine.score(candidate) {
                    #expect(score - targetScore <= margin)
                }
            }
        }
        if result.action == .stay {
            #expect(outcome.current?.isEligible == true)
            #expect(outcome.target?.accountKey == outcome.current?.accountKey)
            #expect(result.urgency == .none)
            let onChain = candidates.contains { $0.accountKey == outcome.current?.accountKey }
            #expect(onChain || eligible.isEmpty) // Step 7 preserves an allowed off-chain choice.
        }

        #expect(result.handoffRequired == (result.action == .switchProvider))
        #expect(engine.recommend(input).recommendation == result)
        #expect(engine.evaluate(input).chain == outcome.evaluation.chain)
        #expect(Set(outcome.warnings).count == outcome.warnings.count)
    }

    @Test(arguments: Array(0..<100), [false, true])
    func `usage drops under the lock never apply a floored target without an override`(
        _ iteration: Int,
        _ overrideFloor: Bool) async throws
    {
        var generator = SeededGenerator(seed: 0xD20F_1000 &+ UInt64(iteration))
        let account = generator.element(of: ["codex-1", "codex-2", "claude-1", "claude-2", "grok-1"])
        let mapping = try #require(Fixtures.standardConfig.accounts.first { $0.accountKey == key(account) })
        let floor = Double(generator.element(of: [10, 25, 50, 75]))
        let remaining = Double(generator.index(upperBound: Int(floor) + 1))
        let window = mapping.provider == .grok ? QuotaWindowKind.credits : .session
        var config = Fixtures.standardConfig
        config.accountPolicy.excludedProviders = [] // Preserve the full provider floor-override matrix.
        config.accountPolicy.switchFloorPercent = floor
        config.accountPolicy.providers[mapping.provider]?.floor = .percent(floor)
        let before = [Fixtures.observation(account, windows: [Fixtures.sample(window, floor + 10)])]
        let after = [Fixtures.observation(account, windows: [Fixtures.sample(window, remaining)])]
        let clock = ManualClock()
        let usage = FallingUsageSource(before: before, after: after)
        let switcher = RecordingSwitcher()
        let registry = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: clock)
        let leases = InMemoryLeaseStore()
        let service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: usage, registry: registry, switcher: switcher, clock: clock, leases: leases))
        let result = try await service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            target: account,
            apply: true,
            overrideFloor: overrideFloor,
            reason: overrideFloor ? "Fixture explicit override" : nil))
        if mapping.provider == .claude {
            #expect(result.refusal?.code == .manualLoginRequired)
            #expect(await usage.calls == 0)
            #expect(await switcher.plans.isEmpty)
            #expect(await leases.leases(now: Fixtures.now).isEmpty)
            return
        }
        let finalInventory = AccountInventoryBuilder.build(mappings: config.accounts, observations: after)
        let final = Fixtures.policyEngine(policy: config.accountPolicy).evaluate(PolicyInput(
            accounts: finalInventory, now: Fixtures.now))
        let target = try #require(final.evaluation(for: key(account)))
        #expect(target.atOrBelowFloor)
        #expect(target.exhausted == (remaining == 0))
        #expect(await usage.calls == 2)
        if overrideFloor {
            #expect(result.applied)
            #expect(result.warnings.contains("floor-override"))
            #expect(await switcher.plans.first?.overrideFloor == true)
        } else {
            #expect(!result.applied)
            #expect(result.refusal?.code == .atFloor)
            #expect(await switcher.plans.isEmpty)
            #expect(await leases.leases(now: Fixtures.now).isEmpty)
        }
    }

    @Test
    func `SplitMix64 fixture sequence is stable`() {
        var generator = SeededGenerator(seed: 0)
        #expect(generator.next() == 0xE220_A839_7B1D_CDAF)
        #expect(generator.next() == 0x6E78_9E6A_A1B9_65F4)
        #expect(generator.next() == 0x06C4_5D18_8009_454F)
    }

    @Test
    func `seeded corpus exercises every action and generated policy dimension`() {
        var coverage = CorpusCoverage()
        for iteration in 0..<500 {
            var generator = SeededGenerator(seed: 0xA6E1_7BA2 &+ UInt64(iteration))
            let policy = self.policy(using: &generator)
            let input = self.input(policy: policy, using: &generator)
            let outcome = Fixtures.policyEngine(policy: policy).recommend(input)
            coverage.record(policy: policy, input: input, outcome: outcome)
        }
        #expect(coverage.actions == [.stay, .switchAccount, .switchProvider, .wait])
        #expect(coverage.roles == Set(AgentRole.allCases))
        #expect(coverage.plannerModes == [.wait, .fallback])
        #expect(coverage.subagentHeads == [key("codex-1"), key("opencodego")])
        #expect(coverage.credentials == Set(CredentialState.allCases))
        #expect(coverage.confidences == Set(UsageConfidence.allCases))
        #expect(coverage.freshness == [true, false])
        #expect(coverage.claimCounts == Set(0..<5))
        #expect(coverage.withLatches == [true, false])
        #expect(coverage.withCurrent == [true, false])
        #expect(coverage.withCallerClaim == [true, false])
        #expect(coverage.remaining.contains(0))
        #expect(coverage.remaining.contains(25))
        #expect(coverage.remaining.contains(100))
        #expect(coverage.unknownRemaining)
    }

    private struct CorpusCoverage {
        var actions: Set<RecommendationAction> = []
        var roles: Set<AgentRole> = []
        var plannerModes: Set<OnExhausted> = []
        var subagentHeads: Set<AccountKey> = []
        var credentials: Set<CredentialState> = []
        var confidences: Set<UsageConfidence> = []
        var freshness: Set<Bool> = []
        var claimCounts: Set<Int> = []
        var withLatches: Set<Bool> = []
        var withCurrent: Set<Bool> = []
        var withCallerClaim: Set<Bool> = []
        var remaining: Set<Double> = []
        var unknownRemaining = false

        mutating func record(policy: AccountPolicy, input: PolicyInput, outcome: RecommendationOutcome) {
            self.actions.insert(outcome.recommendation.action)
            self.roles.insert(outcome.evaluation.role)
            self.plannerModes.insert(policy.resolvedRole(.planner).onExhausted)
            if case let .account(accountKey) = policy.resolvedRole(.subagent).links.first {
                self.subagentHeads.insert(accountKey)
            }
            self.credentials.formUnion(input.accounts.map(\.credentialState))
            self.confidences.formUnion(input.accounts.compactMap(\.dataConfidence))
            self.freshness.formUnion(outcome.evaluation.accounts.map(\.usageFresh))
            self.claimCounts.formUnion(input.claims.counts.values)
            self.withLatches.insert(!input.latches.isEmpty)
            self.withCurrent.insert(input.current != nil)
            self.withCallerClaim.insert(!input.claims.heldByCaller.isEmpty)
            let windows = input.accounts.flatMap(\.windows)
            self.remaining.formUnion(windows.compactMap(\.remainingPercent))
            self.unknownRemaining = self.unknownRemaining || windows.contains { $0.remainingPercent == nil }
        }
    }

    private func policy(using generator: inout SeededGenerator) -> AccountPolicy {
        var policy = Fixtures.policy(
            subagentFirst: generator.element(of: [false, true]),
            plannerMode: generator.element(of: [.wait, .fallback]),
            maxWaitMinutes: generator.element(of: [nil, 60, 158, 180]),
            fallback: generator.element(of: [true, true, false]))
        policy.switchFloorPercent = generator.element(of: [0, 10, 25, 25, 100])
        policy.hysteresisPercent = generator.element(of: [0, 5, 10])
        policy.defaultRole = generator.element(of: AgentRole.allCases)
        return policy
    }

    private func input(policy: AccountPolicy, using generator: inout SeededGenerator) -> PolicyInput {
        let inventory = Fixtures.standardConfig.accounts.map { self.view($0, using: &generator) }
        var counts: [AccountKey: Int] = [:]
        var held: Set<AccountKey> = []
        var latches: [AccountKey: FloorLatch] = [:]
        for view in inventory {
            guard let accountKey = view.accountKey else { continue }
            counts[accountKey] = generator.index(upperBound: 5)
            if generator.index(upperBound: 3) == 0 {
                held.insert(accountKey)
            }
            if policy.floorPercent(for: view.provider) != nil, generator.index(upperBound: 4) == 0 {
                latches[accountKey] = FloorLatch(
                    accountKey: accountKey,
                    window: view.provider == .grok ? .credits : .session,
                    releaseAt: generator.element(of: [nil, Fixtures.now.addingTimeInterval(9480)]),
                    latchedAt: Fixtures.now.addingTimeInterval(-300))
            }
        }
        let keys: [AccountKey?] = inventory.map(\.accountKey) + [nil, nil, key("unknown-current")]
        let roles: [AgentRole?] = AgentRole.allCases.map(\.self) + [nil]
        return PolicyInput(
            role: generator.element(of: roles),
            accounts: inventory,
            claims: ClaimSnapshot(counts: counts, heldByCaller: held),
            latches: latches,
            current: generator.element(of: keys),
            now: Fixtures.now)
    }

    private func view(_ mapping: AccountMapping, using generator: inout SeededGenerator) -> AccountUsageView {
        let remainingOptions: [Double?] = [nil, 0, 0.5, 10, 25, 25.01, 28, 30, 30.5, 70, 100]
        let windows = QuotaWindowKind.allCases.map { kind in
            let remaining = generator.index(upperBound: 3) == 0
                ? Double(generator.index(upperBound: 101)) : generator.element(of: remainingOptions)
            let reset: Date? = generator.element(of: [
                nil, Fixtures.now.addingTimeInterval(-60), Fixtures.now.addingTimeInterval(9480),
                Fixtures.now.addingTimeInterval(3 * 86400),
            ])
            return AccountWindowView(kind: kind, remainingPercent: remaining, resetsAt: reset, windowMinutes: nil)
        }
        let credentials: [CredentialState] = [.ok, .ok, .ok, .ok, .unknown, .expired, .needsReauth]
        let confidence: [UsageConfidence?] = [.exact, .exact, .percentOnly, .estimated, .unknown, nil]
        let measured: Date? = generator.element(of: [
            nil, Fixtures.now.addingTimeInterval(-601), Fixtures.now.addingTimeInterval(-600),
            Fixtures.now.addingTimeInterval(-100), Fixtures.now, Fixtures.now.addingTimeInterval(10),
        ])
        return AccountUsageView(
            ref: mapping.ref,
            accountKey: mapping.accountKey,
            label: mapping.label,
            isActive: mapping.accountKey == key("claude-1"),
            canSwitchTo: generator.element(of: [true, false]),
            credentialState: generator.element(of: credentials),
            windows: windows,
            dataConfidence: generator.element(of: confidence),
            measuredAt: measured,
            measuredBy: Fixtures.mini)
    }

    private func candidates(
        for evaluation: PolicyEvaluation,
        policy: AccountPolicy,
        now: Date) -> [AccountEvaluation]
    {
        let chain = evaluation.chain.compactMap { evaluation.evaluation(for: $0.accountKey) }
        let primary = Array(chain.prefix(evaluation.primaryCount))
        guard !primary.contains(where: \.isEligible), chain.count > primary.count else { return primary }
        let role = policy.resolvedRole(evaluation.role)
        if role.onExhausted == .fallback {
            return chain
        }
        if let maxWait = role.maxWaitMinutes {
            let reset = primary.compactMap(\.eligibleAt).min()
            if reset == nil || reset!.timeIntervalSince(now) > Double(maxWait) * 60 {
                return chain
            }
        }
        return primary
    }
}

private actor FallingUsageSource: UsageSource {
    let before: [AccountUsageObservation]
    let after: [AccountUsageObservation]
    private(set) var calls = 0

    init(before: [AccountUsageObservation], after: [AccountUsageObservation]) {
        self.before = before
        self.after = after
    }

    func observations() async throws -> [AccountUsageObservation] {
        self.calls += 1
        return self.calls == 1 ? self.before : self.after
    }
}

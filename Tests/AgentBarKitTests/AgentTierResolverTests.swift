import Foundation
import Testing
@testable import AgentBarKit

struct AgentTierResolverTests {
    struct TierCase: Sendable {
        let role: AgentRole
        let executor: AccountProvider?
        let current: String?
        let expectedTier: Tier
        let expectedRank: Int?
    }

    static let tierCases = [
        TierCase(role: .executor, executor: .codex, current: "codex-1", expectedTier: .codex, expectedRank: 1),
        TierCase(role: .executor, executor: .codex, current: "codex-2", expectedTier: .codex, expectedRank: 2),
        TierCase(role: .executor, executor: .grok, current: "grok-1", expectedTier: .offChain, expectedRank: nil),
        TierCase(
            role: .executor,
            executor: .opencodego,
            current: "opencodego",
            expectedTier: .opencodego,
            expectedRank: 3),
        TierCase(role: .executor, executor: .claude, current: "claude-1", expectedTier: .offChain, expectedRank: nil),
        TierCase(role: .executor, executor: nil, current: "codex-2", expectedTier: .offChain, expectedRank: nil),
        TierCase(role: .executor, executor: .codex, current: nil, expectedTier: .codex, expectedRank: nil),
        TierCase(role: .planner, executor: .claude, current: "claude-1", expectedTier: .claude, expectedRank: 1),
        TierCase(role: .planner, executor: .codex, current: "codex-2", expectedTier: .codex, expectedRank: 4),
        TierCase(role: .reviewer, executor: .grok, current: "grok-1", expectedTier: .offChain, expectedRank: nil),
        TierCase(
            role: .subagent,
            executor: .opencodego,
            current: "opencodego",
            expectedTier: .opencodego,
            expectedRank: 3),
    ]

    @Test(arguments: Self.tierCases)
    func `executor tier and current rank follow the registered role chain`(_ example: TierCase) throws {
        let record = try Self.record(role: example.role, executor: example.executor, currentKey: example.current)
        let policy = Fixtures.policy()
        let evaluation = Self.evaluation(role: example.role, policy: policy)
        let result = AgentTierResolver.resolve(record: record, policy: policy, evaluation: evaluation)
        #expect(result.tier == example.expectedTier)
        #expect(result.preferenceRank == example.expectedRank)
        #expect(result.plannerTier == nil)
    }

    @Test(arguments: AccountProvider.allCases)
    func `planner tier belongs to its own model slot independently of the executor chain`(
        _ provider: AccountProvider) throws
    {
        var record = try Self.record(executor: .codex, currentKey: "codex-2")
        record.planner = ModelSlot(model: "fixture-planner", provider: provider)
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: Self.evaluation())
        #expect(result.plannerTier == Tier(provider: provider))
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == 2)
    }

    @Test
    func `planner remains visible when the executor slot is absent`() throws {
        var record = try Self.record()
        record.planner = ModelSlot(model: "fixture-planner", provider: .claude)
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: nil)
        #expect(result.tier == .offChain)
        #expect(result.plannerTier == .claude)
        #expect(result.preferenceRank == nil)
    }

    struct FallbackCase: Sendable {
        let onExhausted: OnExhausted
        let maxWait: Int?
        let expectedTier: Tier
        let expectedRank: Int?
    }

    static let fallbackCases = [
        FallbackCase(onExhausted: .fallback, maxWait: nil, expectedTier: .codex, expectedRank: 4),
        FallbackCase(onExhausted: .wait, maxWait: nil, expectedTier: .offChain, expectedRank: nil),
        FallbackCase(onExhausted: .wait, maxWait: 60, expectedTier: .codex, expectedRank: 4),
    ]

    @Test(arguments: Self.fallbackCases, [AgentRole.planner, .reviewer])
    func `only reachable fallback providers contribute tiers`(_ example: FallbackCase, _ role: AgentRole) throws {
        let policy = Fixtures.policy(plannerMode: example.onExhausted, maxWaitMinutes: example.maxWait)
        let record = try Self.record(role: role, executor: .codex, currentKey: "codex-2")
        let result = AgentTierResolver.resolve(
            record: record, policy: policy, evaluation: Self.evaluation(role: role, policy: policy))
        #expect(result.tier == example.expectedTier)
        #expect(result.preferenceRank == example.expectedRank)
    }

    @Test(arguments: [false, true])
    func `subagent chain configuration changes rank without changing tier`(_ first: Bool) throws {
        let policy = Fixtures.policy(subagentFirst: first)
        let record = try Self.record(role: .subagent, executor: .opencodego, currentKey: "opencodego")
        let result = AgentTierResolver.resolve(
            record: record, policy: policy, evaluation: Self.evaluation(role: .subagent, policy: policy))
        #expect(result.tier == .opencodego)
        #expect(result.preferenceRank == (first ? 1 : 3))
    }

    @Test
    func `custom account links and provider selectors determine membership`() throws {
        var policy = AccountPolicy.default
        policy.roles[.executor]?.chain = .links([.account(key("claude-2")), .allAccounts(of: .codex)])
        let evaluation = Self.evaluation(policy: policy)
        for (provider, account, tier, rank) in [
            (AccountProvider.claude, "claude-2", Tier.claude, 1 as Int?),
            (.codex, "codex-2", .codex, 2),
            (.grok, "grok-1", .offChain, nil),
        ] {
            let record = try Self.record(executor: provider, currentKey: account)
            let result = AgentTierResolver.resolve(record: record, policy: policy, evaluation: evaluation)
            #expect(result.tier == tier)
            #expect(result.preferenceRank == rank)
        }
    }

    @Test
    func `unavailable inventory uses only provider selectors and the matching current account`() throws {
        let records = try [
            Self.record(executor: .codex),
            Self.record(executor: .codex, currentKey: "codex-2"),
            Self.record(executor: .grok),
            Self.record(executor: .grok, currentKey: "grok-1"),
            Self.record(executor: .grok, currentKey: "grok-gmail"),
            Self.record(executor: .claude, currentKey: "claude-1"),
        ]
        let tiers: [Tier] = [.offChain, .codex, .offChain, .offChain, .offChain, .offChain]
        for (record, tier) in zip(records, tiers) {
            let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: nil)
            #expect(result.tier == tier)
            #expect(result.preferenceRank == nil)
        }
    }

    @Test
    func `an account key never implies a provider by its spelling`() throws {
        var record = try Self.record(executor: .claude)
        record.current = CurrentAccount(provider: .claude, accountKey: key("codex-2"))
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: nil)
        #expect(result.tier == .claude)
        #expect(result.preferenceRank == nil)
        let knownInventory = AgentTierResolver.resolve(
            record: record, policy: .default, evaluation: Self.evaluation())
        #expect(knownInventory.tier == .offChain)
        #expect(knownInventory.preferenceRank == nil)
    }

    @Test
    func `an evaluation for another role cannot donate its ranks`() throws {
        let record = try Self.record(executor: .codex, currentKey: "codex-2")
        let result = AgentTierResolver.resolve(
            record: record, policy: .default, evaluation: Self.evaluation(role: .planner))
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == nil)
    }

    @Test(arguments: [AccountProvider.claude, .grok, .opencodego])
    func `current provider must agree with the executor and inventory for a rank`(_ provider: AccountProvider) throws {
        var record = try Self.record(executor: .codex)
        record.current = CurrentAccount(provider: provider, accountKey: key("codex-2"))
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: Self.evaluation())
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == nil)
    }

    @Test
    func `matching executor and current providers cannot override the inventory provider`() throws {
        var record = try Self.record(executor: .opencodego)
        record.current = CurrentAccount(provider: .opencodego, accountKey: key("codex-2"))
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: Self.evaluation())
        #expect(result.tier == .opencodego)
        #expect(result.preferenceRank == nil)
    }

    @Test(arguments: [nil, "missing", "codex-3"] as [String?])
    func `unmapped or missing current keys have no rank`(_ currentKey: String?) throws {
        var record = try Self.record(executor: .codex)
        record.current = CurrentAccount(
            provider: .codex, accountKey: currentKey.map(key), accountId: "codex-managed:local")
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: Self.evaluation())
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == nil)
    }

    @Test
    func `an empty inventory does not invent providers for account links`() throws {
        let record = try Self.record(executor: .codex, currentKey: "codex-2")
        let evaluation = Fixtures.policyEngine().evaluate(.init(accounts: [], now: Fixtures.now))
        let result = AgentTierResolver.resolve(record: record, policy: .default, evaluation: evaluation)
        #expect(result.tier == .offChain)
        #expect(result.preferenceRank == nil)
    }

    private static func evaluation(
        role: AgentRole = .executor,
        policy: AccountPolicy = .default) -> PolicyEvaluation
    {
        Fixtures.policyEngine(policy: policy).evaluate(.init(
            role: role, accounts: Fixtures.workedInventory, now: Fixtures.now))
    }

    private static func record(
        role: AgentRole = .executor,
        executor: AccountProvider? = nil,
        currentKey: String? = nil) throws -> AgentRecord
    {
        let current = currentKey.flatMap { account in
            Fixtures.standardConfig.accounts.first { $0.accountKey == key(account) }
                .map { CurrentAccount(provider: $0.provider, accountKey: $0.accountKey, accountId: $0.ref.accountId) }
        }
        let registration = AgentRegistration(
            name: "Tier fixture",
            origin: "Test harness",
            role: role,
            executor: executor.map { ModelSlot(model: "fixture-executor", provider: $0) },
            current: current)
        return try AgentRecord(
            id: AgentID(validating: "tier-fixture"),
            registration: registration,
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
    }
}

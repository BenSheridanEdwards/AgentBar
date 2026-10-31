import Foundation
import Testing
@testable import AgentBarKit

struct WorkedExampleTests {
    struct ExecutorRow: Sendable {
        let account: String
        let binding: QuotaWindowKind
        let remaining: Double
        let floor: Double?
        let atFloor: Bool
        let rank: Int
        let allowed: Bool
    }

    static let executorRows = [
        ExecutorRow(
            account: "codex-1",
            binding: .session,
            remaining: 22,
            floor: 25,
            atFloor: true,
            rank: 1,
            allowed: false),
        ExecutorRow(
            account: "codex-2",
            binding: .weekly,
            remaining: 40,
            floor: 25,
            atFloor: false,
            rank: 2,
            allowed: true),
        ExecutorRow(
            account: "grok-1",
            binding: .credits,
            remaining: 80,
            floor: 25,
            atFloor: false,
            rank: 3,
            allowed: true),
        ExecutorRow(
            account: "opencodego",
            binding: .weekly,
            remaining: 70,
            floor: nil,
            atFloor: false,
            rank: 4,
            allowed: true),
    ]

    @Test(arguments: Self.executorRows)
    func `executor worked table matches every policy column`(_ row: ExecutorRow) throws {
        let evaluation = Fixtures.policyEngine().evaluate(.init(
            role: .executor, accounts: Fixtures.workedInventory, now: Fixtures.now))
        let account = try #require(evaluation.evaluation(for: key(row.account)))
        #expect(account.bindingWindow == row.binding)
        #expect(account.remainingPercentBinding == row.remaining)
        #expect(account.floorPercent == row.floor)
        #expect(account.atOrBelowFloor == row.atFloor)
        #expect(account.preferenceRank == row.rank)
        #expect(account.allowedNow == row.allowed)
    }

    struct ExecutorStep: Sendable {
        let current: String
        let floorCodex2: Bool
        let floorGrok: Bool
        let exhaustOpenCode: Bool
        let action: RecommendationAction
        let target: String
        let rank: Int
        let reason: ReasonCode
    }

    static let executorSteps = [
        ExecutorStep(
            current: "codex-1",
            floorCodex2: false,
            floorGrok: false,
            exhaustOpenCode: false,
            action: .switchAccount,
            target: "codex-2",
            rank: 2,
            reason: .currentAtFloor),
        ExecutorStep(
            current: "codex-2",
            floorCodex2: true,
            floorGrok: false,
            exhaustOpenCode: false,
            action: .switchProvider,
            target: "grok-1",
            rank: 3,
            reason: .currentAtFloor),
        ExecutorStep(
            current: "grok-1",
            floorCodex2: true,
            floorGrok: true,
            exhaustOpenCode: false,
            action: .switchProvider,
            target: "opencodego",
            rank: 4,
            reason: .currentAtFloor),
        ExecutorStep(
            current: "opencodego",
            floorCodex2: true,
            floorGrok: true,
            exhaustOpenCode: true,
            action: .wait,
            target: "codex-1",
            rank: 1,
            reason: .allExhausted),
    ]

    @Test(arguments: Self.executorSteps)
    func `executor moves through the documented preference chain before waiting`(_ step: ExecutorStep) {
        var inventory = Fixtures.workedInventory
        if step.floorCodex2 {
            inventory = Fixtures.replacing(
                Fixtures.view("codex-2", windows: [Fixtures.sample(.session, 25)]),
                in: inventory)
        }
        if step.floorGrok {
            inventory = Fixtures.replacing(
                Fixtures.view("grok-1", windows: [Fixtures.sample(.credits, 25)]),
                in: inventory)
        }
        if step.exhaustOpenCode {
            inventory = Fixtures.replacing(
                Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 0)]),
                in: inventory)
        }
        let outcome = Fixtures.policyEngine().recommend(.init(
            role: .executor, accounts: inventory, current: key(step.current), now: Fixtures.now))
        let result = outcome.recommendation
        #expect(result.action == step.action)
        #expect(result.accountKey == key(step.target))
        #expect(result.preferenceRank == step.rank)
        #expect(result.urgency == .now)
        #expect(result.reason == step.reason)
        #expect(result.handoffRequired == (step.action == .switchProvider))
        #expect(result.waitUntil == (step.action == .wait ? utc("2026-10-23T16:40:00Z") : nil))
        #expect(outcome.target?.accountKey == result.accountKey)
    }

    @Test(arguments: [false, true])
    func `subagent worked example supports either OpenCode Go position`(_ first: Bool) {
        let outcome = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: first)).recommend(.init(
            role: .subagent, accounts: Fixtures.workedInventory, current: key("codex-1"), now: Fixtures.now))
        let result = outcome.recommendation
        #expect(result.action == (first ? .switchProvider : .switchAccount))
        #expect(result.accountKey == key(first ? "opencodego" : "codex-2"))
        #expect(result.preferenceRank == (first ? 1 : 2))
        #expect(result.urgency == .now)
        #expect(result.reason == .currentAtFloor)
        #expect(result.handoffRequired == first)
    }

    struct PlannerCase: Sendable {
        let mode: OnExhausted
        let maxWait: Int?
        let waits: Bool
    }

    static let plannerCases = [
        PlannerCase(mode: .fallback, maxWait: nil, waits: false),
        PlannerCase(mode: .wait, maxWait: nil, waits: true),
        PlannerCase(mode: .wait, maxWait: 60, waits: false),
    ]

    @Test(arguments: Self.plannerCases)
    func `planner worked recommendations reproduce the guard source fields`(_ example: PlannerCase) {
        let policy = Fixtures.policy(plannerMode: example.mode, maxWaitMinutes: example.maxWait)
        let outcome = Fixtures.policyEngine(policy: policy).recommend(.init(
            role: .planner, accounts: Fixtures.workedInventory, current: key("claude-2"), now: Fixtures.now))
        let result = outcome.recommendation
        // GuardResult itself belongs to commit 5; these are all fields supplied by the policy outcome.
        #expect(result.action != .stay)
        #expect(result.action == (example.waits ? .wait : .switchProvider))
        #expect(result.urgency == .now)
        #expect(result.reason == (example.waits ? .wait(.planner) : .fallback(.planner)))
        #expect(outcome.current?.accountKey == key("claude-2"))
        #expect(outcome.current?.remainingPercentBinding == 12)
        #expect(outcome.current?.floorPercent == 25)
        #expect(outcome.target?.accountKey == key(example.waits ? "claude-1" : "codex-2"))
        #expect(outcome.target?.provider == (example.waits ? .claude : .codex))
        #expect(result.accountKey == outcome.target?.accountKey)
        #expect(result.provider == outcome.target?.provider)
        #expect(result.preferenceRank == (example.waits ? 1 : 4))
        #expect(result.handoffRequired == !example.waits)
        #expect(result.waitUntil == utc("2026-10-23T16:40:00Z"))
        #expect(result.detail == (example.waits
                ? "Wait until 16:40 (Claude 1 session resets)"
                : "Claude is at the floor until 16:40; plan on Codex 2"))
        #expect(outcome.warnings.isEmpty)
    }

    @Test
    func `planner returns to Claude at the next boundary after a fresh reset`() {
        let reset = utc("2026-10-23T16:40:00Z")
        var inventory = Fixtures.replacing(Fixtures.view(
            "claude-1",
            windows: [Fixtures.sample(.session, 100, resetsAt: reset.addingTimeInterval(18000))],
            measuredAt: reset))
        inventory = Fixtures.replacing(Fixtures.view(
            "codex-2", windows: [Fixtures.sample(.weekly, 40)], measuredAt: reset), in: inventory)
        let engine = Fixtures.policyEngine(policy: Fixtures.policy())
        let previous = [key("claude-1"): FloorLatch(
            accountKey: key("claude-1"), window: .session, releaseAt: reset, latchedAt: Fixtures.now)]
        let latches = engine.updatedLatches(previous: previous, accounts: inventory, now: reset)
        let outcome = engine.recommend(.init(
            role: .planner, accounts: inventory, latches: latches, current: key("codex-2"), now: reset))
        #expect(latches[key("claude-1")] == nil)
        #expect(outcome.current?.isEligible == true)
        #expect(outcome.recommendation.action == .switchProvider)
        #expect(outcome.recommendation.accountKey == key("claude-1"))
        #expect(outcome.recommendation.preferenceRank == 1)
        #expect(outcome.recommendation.urgency == .atNextBoundary)
        #expect(outcome.recommendation.handoffRequired)
    }
}

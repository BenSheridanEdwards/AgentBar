import Foundation
import Testing
@testable import AgentBarKit

struct PendingDecisionTests {
    @Test(arguments: [false, true])
    func `decision a chooses the first healthy subagent preference without a current account`(_ first: Bool) {
        let inventory = Fixtures.replacing(Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 70)]))
        let result = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: first)).recommend(.init(
            role: .subagent, accounts: inventory, now: Fixtures.now)).recommendation
        #expect(result.accountKey == key(first ? "opencodego" : "codex-1"))
        #expect(result.preferenceRank == 1)
        #expect(result.urgency == .now)
    }

    @Test
    func `decision a last skips all floored predecessors`() {
        let inventory = self.blockedExecutorInventory(openCodeRemaining: 70)
        let result = Fixtures.policyEngine().recommend(.init(
            role: .subagent, accounts: inventory, now: Fixtures.now)).recommendation
        #expect(result.accountKey == key("opencodego"))
        #expect(result.preferenceRank == 3)
        #expect(result.urgency == .now)
    }

    @Test
    func `decision a first leaves exhausted OpenCode Go and returns after recovery`() {
        let engine = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: true))
        let healthyCodex = Fixtures.replacing(Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 70)]))
        let exhausted = Fixtures.replacing(
            Fixtures.view("opencodego", windows: [Fixtures.sample(.session, 0)]), in: healthyCodex)
        let leave = engine.recommend(.init(
            role: .subagent, accounts: exhausted, current: key("opencodego"), now: Fixtures.now))
        #expect(leave.recommendation.action == .switchProvider)
        #expect(leave.recommendation.accountKey == key("codex-1"))
        #expect(leave.recommendation.urgency == .now)
        #expect(leave.recommendation.reason == .currentExhausted)
        let recover = engine.recommend(.init(
            role: .subagent, accounts: healthyCodex, current: key("codex-1"), now: Fixtures.now))
        #expect(recover.recommendation.action == .switchProvider)
        #expect(recover.recommendation.accountKey == key("opencodego"))
        #expect(recover.recommendation.urgency == .atNextBoundary)
        #expect(recover.recommendation.reason == .chainPreferred)
    }

    @Test(arguments: [false, true], AgentRole.allCases)
    func `decision a never restricts OpenCode Go with unknown usage`(_ first: Bool, _ role: AgentRole) throws {
        let inventory = Fixtures.replacing(Fixtures.view("opencodego", windows: []))
        let result = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: first)).evaluate(.init(
            role: role, accounts: inventory, now: Fixtures.now))
        let openCode = try #require(result.evaluation(for: key("opencodego")))
        #expect(openCode.allowedNow)
        #expect(openCode.isEligible)
        #expect(openCode.floorPercent == nil)
        #expect(openCode.unrestricted)
        #expect(!openCode.requiresApproval)
        #expect(openCode.reason == nil)
    }

    @Test(arguments: [false, true])
    func `decision a permits planner choice of OpenCode Go independently of rank`(_ first: Bool) throws {
        let engine = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: first, plannerMode: .wait))
        let evaluation = engine.evaluate(.init(role: .planner, accounts: Fixtures.workedInventory, now: Fixtures.now))
        let openCode = try #require(evaluation.evaluation(for: key("opencodego")))
        #expect(openCode.preferenceRank == nil)
        #expect(openCode.allowedNow)
        #expect(!openCode.requiresApproval)
        #expect(openCode.floorPercent == nil)
        // Explicit switching is commit 3; a policy-selected planner move proves the provider handoff here.
        let fallback = Fixtures.policyEngine(policy: Fixtures.policy(subagentFirst: first)).recommend(.init(
            role: .planner,
            accounts: self.blockedExecutorInventory(openCodeRemaining: 70),
            current: key("claude-2"),
            now: Fixtures.now))
        #expect(fallback.recommendation.accountKey == key("opencodego"))
        #expect(fallback.recommendation.action == .switchProvider)
        #expect(fallback.recommendation.handoffRequired)
    }

    struct PlannerDecision: Sendable {
        let mode: OnExhausted
        let maxWait: Int?
        let knownReset: Bool
        let fallback: Bool
        let waits: Bool
    }

    static let plannerDecisions = [
        PlannerDecision(mode: .fallback, maxWait: nil, knownReset: true, fallback: true, waits: false),
        PlannerDecision(mode: .wait, maxWait: nil, knownReset: true, fallback: true, waits: true),
        PlannerDecision(mode: .wait, maxWait: 60, knownReset: true, fallback: true, waits: false),
        PlannerDecision(mode: .wait, maxWait: 180, knownReset: true, fallback: true, waits: true),
        PlannerDecision(mode: .wait, maxWait: 158, knownReset: true, fallback: true, waits: true),
        PlannerDecision(mode: .wait, maxWait: 60, knownReset: false, fallback: true, waits: false),
        PlannerDecision(mode: .wait, maxWait: 60, knownReset: true, fallback: false, waits: true),
        PlannerDecision(mode: .wait, maxWait: 60, knownReset: false, fallback: false, waits: true),
    ]

    @Test(arguments: Self.plannerDecisions)
    func `decision b applies wait limits strictly and falls back only when configured`(_ decision: PlannerDecision) {
        var inventory = Fixtures.workedInventory
        if !decision.knownReset {
            for account in ["claude-1", "claude-2"] {
                let sample = WindowSample(kind: .session, usedPercent: 90, resetsAt: nil, windowMinutes: 300)
                inventory = Fixtures.replacing(Fixtures.view(account, windows: [sample]), in: inventory)
            }
        }
        let policy = Fixtures.policy(
            plannerMode: decision.mode, maxWaitMinutes: decision.maxWait, fallback: decision.fallback)
        let result = Fixtures.policyEngine(policy: policy).recommend(.init(
            role: .planner, accounts: inventory, current: key("claude-2"), now: Fixtures.now)).recommendation
        #expect(result.action == (decision.waits ? .wait : .switchProvider))
        #expect(result.reason == (decision.waits ? .wait(.planner) : .fallback(.planner)))
        let target = decision.waits ? (decision.knownReset ? key("claude-1") : nil) : key("codex-2")
        #expect(result.accountKey == target)
        #expect(result.urgency == .now)
        #expect(result.handoffRequired == !decision.waits)
        #expect(result.waitUntil == (decision.knownReset ? utc("2026-10-23T16:40:00Z") : nil))
        if !decision.knownReset, decision.waits {
            #expect(result.detail == "No reset time known")
        }
    }

    @Test
    func `decision b fallback waits for the earliest account across both chains`() {
        let earliest = Fixtures.now.addingTimeInterval(1800)
        let inventory = Fixtures.replacing(
            Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 25, resetsAt: earliest)]),
            in: self.blockedExecutorInventory(openCodeRemaining: 0))
        let result = Fixtures.policyEngine(policy: Fixtures.policy()).recommend(.init(
            role: .planner, accounts: inventory, current: key("claude-2"), now: Fixtures.now)).recommendation
        #expect(result.action == .wait)
        #expect(result.reason == .fallback(.planner))
        #expect(result.waitUntil == earliest)
        #expect(result.accountKey == key("codex-1"))
        #expect(result.preferenceRank == 3)
        #expect(!result.handoffRequired)
    }

    @Test(arguments: [AgentRole.planner, .reviewer])
    func `decision b reviewer inherits wait behavior with its own reason`(_ role: AgentRole) {
        let result = Fixtures.policyEngine(policy: Fixtures.policy(plannerMode: .wait)).recommend(.init(
            role: role, accounts: Fixtures.workedInventory, current: key("claude-2"), now: Fixtures.now)).recommendation
        #expect(result.action == .wait)
        #expect(result.reason == .wait(role))
        #expect(result.accountKey == key("claude-1"))
    }

    @Test(arguments: [AgentRole.planner, .reviewer])
    func `decision b reviewer overrides do not alter planner fallback`(_ role: AgentRole) {
        var policy = Fixtures.policy()
        policy.roles[.reviewer]?.onExhausted = .wait
        let result = Fixtures.policyEngine(policy: policy).recommend(.init(
            role: role, accounts: Fixtures.workedInventory, current: key("claude-2"), now: Fixtures.now)).recommendation
        #expect(result.action == (role == .planner ? .switchProvider : .wait))
        #expect(result.reason == (role == .planner ? .fallback(.planner) : .wait(.reviewer)))
        #expect(result.accountKey == key(role == .planner ? "codex-2" : "claude-1"))
    }

    private func blockedExecutorInventory(openCodeRemaining: Double) -> [AccountUsageView] {
        var inventory = Fixtures.workedInventory
        for account in ["codex-1", "codex-2", "grok-1", "opencodego"] {
            let remaining = account == "opencodego" ? openCodeRemaining : 25
            let kind: QuotaWindowKind = account == "grok-1" ? .credits : .session
            inventory = Fixtures.replacing(
                Fixtures.view(account, windows: [Fixtures.sample(kind, remaining)]),
                in: inventory)
        }
        return inventory
    }
}

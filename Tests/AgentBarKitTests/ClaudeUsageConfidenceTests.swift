import Foundation
import Testing
@testable import AgentBarKit

struct ClaudeUsageConfidenceTests {
    @Test(arguments: [false, true])
    func `stale and explicitly unknown quota cannot floor or block a recommendation`(stale: Bool) throws {
        let now = Fixtures.now
        let view = Fixtures.view(
            "codex-1",
            windows: [Fixtures.sample(.session, 0)],
            dataConfidence: stale ? .exact : .unknown,
            measuredAt: stale ? now.addingTimeInterval(-601) : now)
        let engine = Fixtures.policyEngine()
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: now.addingTimeInterval(3600),
            latchedAt: now)
        let input = PolicyInput(accounts: [view], latches: [key("codex-1"): latch], now: now)
        let outcome = engine.recommend(input)
        let account = try #require(outcome.evaluation.accounts.first)
        #expect(!account.atOrBelowFloor)
        #expect(!account.exhausted)
        #expect(account.allowedNow)
        #expect(account.warnings.contains(.usageUnknown))
        #expect(outcome.recommendation.action != .wait)
        #expect(engine.updatedLatches(previous: [:], accounts: [view], now: now).isEmpty)
        let alarms = FloorBreachDetector.update(
            state: .init(),
            accounts: [view],
            policy: Fixtures.workedPolicy,
            now: now)
        #expect(alarms.baselines.isEmpty)
        #expect(alarms.breaches.isEmpty)
    }

    @Test(arguments: [false, true])
    func `signed in Claude remains recommendable with stale or unknown quota`(stale: Bool) throws {
        let now = Fixtures.now
        let view = AccountUsageView(
            ref: AccountRef(provider: .claude, source: .claudeSwap, opaqueID: "1"),
            accountKey: key("claude-1"),
            label: "Fixture Claude",
            credentialState: .ok,
            windows: [AccountWindowView(sample: Fixtures.sample(.weekly, 0))],
            dataConfidence: stale ? .exact : .unknown,
            measuredAt: stale ? now.addingTimeInterval(-601) : now,
            usageRetryAt: now.addingTimeInterval(3600),
            localLoginState: .signedIn)
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(accounts: [view], now: now))
        let account = try #require(outcome.evaluation.accounts.first)
        #expect(account.allowedNow)
        #expect(!account.atOrBelowFloor)
        #expect(account.warnings.contains(.usageUnknown))
        #expect(outcome.recommendation.action != .wait)
    }
}

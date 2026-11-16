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
        let input = PolicyInput(accounts: [view], now: now)
        let outcome = engine.recommend(input)
        let account = try #require(outcome.evaluation.accounts.first)
        #expect(!account.atOrBelowFloor)
        #expect(!account.exhausted)
        #expect(account.allowedNow)
        #expect(account.warnings.contains(.usageUnknown))
        #expect(outcome.recommendation.action != .wait)
        #expect(engine.updatedLatches(previous: [:], accounts: [view], now: now).isEmpty)
    }
}

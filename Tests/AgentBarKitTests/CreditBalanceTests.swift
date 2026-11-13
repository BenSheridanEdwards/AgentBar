import AgentBarKit
import Foundation
import Testing

struct CreditBalanceTests {
    @Test(arguments: AccountProvider.allCases)
    func `personal credit capability controls balance projection`(_ provider: AccountProvider) {
        let observation = AccountUsageObservation(
            ref: AccountRef(provider: provider, source: .tokenAccount, opaqueID: "fixture"), creditBalance: 5)
        let view = AccountUsageView(
            ref: observation.ref, accountKey: nil, label: "Fixture", creditBalance: 5)
        #expect(view.creditBalance == (provider.supportsPersonalCreditBalance ? 5 : nil))
        #expect(observation.creditBalance == (provider.supportsPersonalCreditBalance ? 5 : nil))
        #expect(provider.supportsPersonalCreditBalance == (provider == .codex))
    }

    @Test(arguments: [Double?.none, 0, 9, 10, 50])
    func `credits are informational and appear in accounts JSON`(_ balance: Double?) throws {
        let view = AccountUsageView(
            ref: AccountRef(provider: .codex, source: .codexSystem, opaqueID: "live"),
            accountKey: key("codex-1"),
            label: "Codex",
            credentialState: .ok,
            windows: [.init(kind: .session, remainingPercent: 80, resetsAt: nil, windowMinutes: nil)],
            measuredAt: Fixtures.now,
            creditBalance: balance)
        let engine = AccountPolicyEngine(policy: .default)
        let evaluation = try #require(engine.evaluate(.init(accounts: [view], now: Fixtures.now)).accounts.first)
        var baselineJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(view))
            as? [String: Any])
        baselineJSON.removeValue(forKey: "creditBalance")
        let baseline = try JSONDecoder().decode(
            AccountUsageView.self,
            from: JSONSerialization.data(withJSONObject: baselineJSON))
        let actual = engine.recommend(.init(accounts: [view], now: Fixtures.now)).recommendation
        let expected = engine.recommend(.init(accounts: [baseline], now: Fixtures.now)).recommendation
        #expect(actual == expected)
        #expect(evaluation.allowedNow)
        #expect(!evaluation.atOrBelowFloor)
        #expect(!evaluation.exhausted)
        #expect(evaluation.warnings.contains(.creditsLow) == (balance.map { $0 < 10 } ?? false))
        let data = try JSONEncoder().encode(AccountSummaryDTO(view: view))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["creditBalance"] as? Double) == balance)
    }
}

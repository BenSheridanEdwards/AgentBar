import AgentBarKit
import Foundation
import Testing

struct ClaudeNativePolicyTests {
    static let now = Date(timeIntervalSince1970: 1_900_000_000)

    static func view(_ state: AccountLocalLoginState, measured: Bool = true) -> AccountUsageView {
        AccountUsageView(
            ref: .init(provider: .claude, source: .claudeSwap, opaqueID: "2"),
            accountKey: AccountKey(rawValue: "claude-2")!,
            label: "Claude (Gmail)",
            isActive: state == .signedIn,
            credentialState: .ok,
            windows: measured ? [
                .init(kind: .session, remainingPercent: 80, resetsAt: nil, windowMinutes: 300),
                .init(kind: .weekly, remainingPercent: 80, resetsAt: nil, windowMinutes: 10080),
            ] : [],
            measuredAt: measured ? self.now : nil,
            localLoginState: state)
    }

    @Test func `fresh live Gmail is eligible and a non live cached account is excluded`() {
        let engine = AccountPolicyEngine(policy: .default)
        let active = engine.evaluate(.init(accounts: [Self.view(.signedIn)], now: Self.now)).accounts[0]
        let inactive = engine.evaluate(.init(accounts: [Self.view(.notSignedInHere)], now: Self.now)).accounts[0]
        #expect(active.allowedNow)
        #expect(!inactive.allowedNow)
        #expect(inactive.reason == .notSignedInHere)
    }

    @Test func `non live Claude is excluded even under unrestricted policy`() {
        var policy = AccountPolicy.default
        policy.providers[.claude] = .init(unrestricted: true)
        let result = AccountPolicyEngine(policy: policy).evaluate(
            .init(accounts: [Self.view(.notSignedInHere)], now: Self.now)).accounts[0]
        #expect(!result.allowedNow)
        #expect(result.reason == .notSignedInHere)
    }

    @Test func `expired access reports usage unknown with an otherwise healthy identity`() {
        let result = AccountPolicyEngine(policy: .default).evaluate(
            .init(accounts: [Self.view(.signedInAwaitingRefresh)], now: Self.now)).accounts[0]
        #expect(!result.allowedNow)
        #expect(result.view.credentialState == .ok)
        #expect(result.reason == .usageUnknown)
    }

    @Test func `missing measurement cannot become eligible from identity alone`() {
        let result = AccountPolicyEngine(policy: .default).evaluate(
            .init(accounts: [Self.view(.signedIn, measured: false)], now: Self.now)).accounts[0]
        #expect(!result.allowedNow)
        #expect(result.reason == .usageUnknown)
    }

    @Test func `undetermined local login is neutral rather than a credential failure`() {
        let result = AccountPolicyEngine(policy: .default).evaluate(
            .init(accounts: [Self.view(.unavailable)], now: Self.now)).accounts[0]
        #expect(result.reason == .loginStateUnavailable)
    }

    @Test func `recommend leaves a non live current account for an eligible provider`() throws {
        let codex = try AccountUsageView(
            ref: .init(provider: .codex, source: .codexSystem, opaqueID: "live"),
            accountKey: #require(.init(rawValue: "codex-1")),
            label: "Codex",
            credentialState: .ok,
            windows: Self.view(.signedIn).windows,
            measuredAt: Self.now)
        let outcome = try AccountPolicyEngine(policy: .default).recommend(.init(
            role: .executor,
            accounts: [
                Self.view(.notSignedInHere),
                codex,
            ],
            current: #require(.init(rawValue: "claude-2")),
            now: Self.now))
        #expect(outcome.recommendation.accountKey?.rawValue == "codex-1")
        #expect(outcome.recommendation.urgency == .now)
    }

    @Test func `account DTO round trip preserves local state and legacy identity`() throws {
        let dto = AccountSummaryDTO(view: Self.view(.signedIn))
        let result = try JSONDecoder().decode(AccountSummaryDTO.self, from: JSONEncoder().encode(dto))
        #expect(result.accountId == "claude-swap:2")
        #expect(result.localLoginState == .signedIn)
    }
}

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
        let inactive = engine.evaluate(.init(accounts: [Self.view(.notSignedInHere, measured: false)], now: Self.now))
            .accounts[0]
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

    @Test func `signed in missing measurement stays eligible with a warning`() {
        let result = AccountPolicyEngine(policy: .default).evaluate(
            .init(accounts: [Self.view(.signedIn, measured: false)], now: Self.now)).accounts[0]
        #expect(result.allowedNow)
        #expect(result.warnings.contains(.usageUnknown))
    }

    @Test(arguments: [AgentRole.planner, .reviewer, .verify])
    func `unknown Claude precedes builder fallback`(_ role: AgentRole) {
        var policy = AccountPolicy.default
        policy.roles[role] = .init(
            chain: .links([.allAccounts(of: .claude)]),
            onExhausted: .fallback,
            fallbackChain: .some(.links([.allAccounts(of: .codex)])))
        let outcome = AccountPolicyEngine(policy: policy).recommend(.init(
            role: role,
            accounts: [
                Self.view(.signedIn, measured: false),
                Fixtures.view("codex-1", windows: [Fixtures.sample(.session, 80)]),
            ],
            now: Self.now))
        #expect(outcome.recommendation.accountKey?.rawValue == "claude-2")
        #expect(outcome.warnings.contains(.usageUnknown))
    }

    @Test(arguments: [AccountProvider.claude, .codex])
    func `known usage precedes unknown and restrictions still block`(_ provider: AccountProvider) throws {
        func view(
            _ id: String,
            remaining: Double? = nil,
            status: AccountStatus? = nil,
            stale: Bool = false,
            retryAt: Date? = nil,
            reset: Date? = nil,
            login: AccountLocalLoginState? = nil) -> AccountUsageView
        {
            AccountUsageView(
                ref: .init(provider: provider, source: .codexSystem, opaqueID: id),
                accountKey: AccountKey(rawValue: "\(provider.rawValue)-\(id)"),
                label: id,
                credentialState: .ok,
                windows: remaining.map { [.init(
                    kind: .session,
                    remainingPercent: $0,
                    resetsAt: reset,
                    windowMinutes: 300)] } ?? [],
                measuredAt: stale ? Self.now.addingTimeInterval(-86400) : Self.now,
                usageRetryAt: retryAt,
                status: status,
                localLoginState: login ?? (provider == .claude ? .signedIn : nil))
        }
        let engine = AccountPolicyEngine(policy: .default)
        let role: AgentRole = provider == .claude ? .planner : .executor
        let unknown = view("1")
        let stale = view("1", remaining: 80, stale: true)
        #expect(engine.evaluate(.init(accounts: [stale], now: Self.now)).accounts[0].allowedNow)
        let low = view("1", remaining: 10, stale: true, reset: Self.now.addingTimeInterval(3600))
        let lowResult = engine.evaluate(.init(accounts: [low], now: Self.now)).accounts[0]
        #expect(lowResult.reason == nil)
        #expect(!lowResult.atOrBelowFloor)
        #expect(lowResult.allowedNow)
        #expect(lowResult.eligibleAt == nil)
        let known = view("2", remaining: 80)
        let outcome = engine.recommend(.init(role: role, accounts: [unknown, known], now: Self.now))
        #expect(outcome.recommendation.accountKey == known.accountKey)
        let fromUnknown = engine.recommend(.init(
            role: role, accounts: [unknown, known], current: unknown.accountKey, now: Self.now))
        #expect(fromUnknown.recommendation.accountKey == known.accountKey)
        #expect(!fromUnknown.warnings.contains(.usageUnknown))
        let latch = try FloorLatch(
            accountKey: #require(unknown.accountKey),
            window: .session,
            releaseAt: Self.now.addingTimeInterval(60),
            latchedAt: Self.now)
        let latched = try engine.evaluate(.init(
            accounts: [unknown], latches: [#require(unknown.accountKey): latch], now: Self.now)).accounts[0]
        #expect(latched.reason == .hysteresis)
        #expect(latched.warnings.contains(.usageUnknown))
        let onlyUnknown = engine.recommend(.init(role: role, accounts: [unknown], now: Self.now))
        #expect(onlyUnknown.target?.allowedNow == true)
        #expect(onlyUnknown.warnings.contains(.usageUnknown))
        for blocked in [
            view("1", remaining: 0),
            view("1", remaining: 10),
            view("1", retryAt: Self.now.addingTimeInterval(60)),
            view("1", status: .disabled),
            view("1", status: .exhausted),
        ] {
            #expect(!engine.evaluate(.init(accounts: [blocked], now: Self.now)).accounts[0].allowedNow)
        }
    }

    @Test func `healthy Claude credential alone does not allow unknown usage without local login`() {
        let view = AccountUsageView(
            ref: .init(provider: .claude, source: .claudeSwap, opaqueID: "1"),
            accountKey: nil,
            label: "Fixture",
            credentialState: .ok)
        let result = AccountPolicyEngine(policy: .default).evaluate(
            .init(accounts: [view], now: Self.now)).accounts[0]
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

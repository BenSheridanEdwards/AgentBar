import Foundation
import Testing
@testable import AgentBarKit

struct BindingWindowTests {
    struct Scenario: Sendable {
        let name: String
        let account: String
        let windows: [WindowSample]
        let measuredAt: Date
        let expectedKind: QuotaWindowKind?
        let expectedRemaining: Double?

        init(
            _ name: String,
            account: String = "codex-1",
            windows: [WindowSample],
            measuredAt: Date = Fixtures.now,
            kind: QuotaWindowKind?,
            remaining: Double?)
        {
            self.name = name
            self.account = account
            self.windows = windows
            self.measuredAt = measuredAt
            self.expectedKind = kind
            self.expectedRemaining = remaining
        }
    }

    static let scenarios: [Scenario] = [
        Scenario(
            "B1 session tighter",
            windows: [Fixtures.sample(.session, 22), Fixtures.sample(.weekly, 61)],
            kind: .session,
            remaining: 22),
        Scenario(
            "B2 weekly tighter",
            windows: [Fixtures.sample(.session, 64), Fixtures.sample(.weekly, 40)],
            kind: .weekly,
            remaining: 40),
        Scenario(
            "B3 Grok credits",
            account: "grok-1",
            windows: [Fixtures.sample(.credits, 80), Fixtures.sample(.session, 10)],
            kind: .credits,
            remaining: 80),
        Scenario(
            "B4 OpenCode weekly",
            account: "opencodego",
            windows: [
                Fixtures.sample(.session, 91), Fixtures.sample(.weekly, 70), Fixtures.sample(.monthly, 88),
            ],
            kind: .weekly,
            remaining: 70),
        Scenario(
            "B5 OpenCode monthly",
            account: "opencodego",
            windows: [
                Fixtures.sample(.session, 91), Fixtures.sample(.weekly, 70), Fixtures.sample(.monthly, 60),
            ],
            kind: .monthly,
            remaining: 60),
        Scenario(
            "B6 later reset wins",
            windows: [
                Fixtures.sample(.session, 40, resetsAt: utc("2026-10-23T15:00:00Z")), Fixtures.sample(.weekly, 40),
            ],
            kind: .weekly,
            remaining: 40),
        Scenario(
            "B7 synthetic excluded",
            windows: [
                Fixtures.sample(.session, 0, synthetic: true), Fixtures.sample(.weekly, 50),
            ],
            kind: .weekly,
            remaining: 50),
        Scenario("B8 no windows", windows: [], kind: nil, remaining: nil),
        Scenario(
            "B9 reset after measurement",
            windows: [
                Fixtures.sample(.session, 22, resetsAt: utc("2026-10-23T13:00:00Z")), Fixtures.sample(.weekly, 61),
            ],
            measuredAt: utc("2026-10-23T12:00:00Z"),
            kind: .weekly,
            remaining: 61),
        Scenario(
            "unknown partial window",
            windows: [Fixtures.sample(.session, nil), Fixtures.sample(.weekly, 45)],
            kind: .weekly,
            remaining: 45),
        Scenario(
            "all windows unknown",
            windows: [Fixtures.sample(.session, nil), Fixtures.sample(.weekly, nil)],
            kind: nil,
            remaining: nil),
        Scenario(
            "out of binding set ignored",
            windows: [Fixtures.sample(.session, 50), Fixtures.sample(.monthly, 0)],
            kind: .session,
            remaining: 50),
        Scenario(
            "equal reset uses policy order",
            windows: [
                Fixtures.sample(.weekly, 40, resetsAt: Fixtures.now),
                Fixtures.sample(.session, 40, resetsAt: Fixtures.now),
            ],
            kind: .session,
            remaining: 40),
        Scenario(
            "nil reset sorts before known reset",
            windows: [
                WindowSample(kind: .session, usedPercent: 60, resetsAt: nil, windowMinutes: nil),
                Fixtures.sample(.weekly, 40),
            ],
            kind: .weekly,
            remaining: 40),
        Scenario(
            "measurement at reset remains known",
            windows: [
                Fixtures.sample(.session, 40, resetsAt: Fixtures.now),
            ],
            kind: .session,
            remaining: 40),
        Scenario(
            "reset exactly now invalidates older measurement",
            windows: [
                Fixtures.sample(.session, 22, resetsAt: Fixtures.now), Fixtures.sample(.weekly, 61),
            ],
            measuredAt: Fixtures.now.addingTimeInterval(-1),
            kind: .weekly,
            remaining: 61),
    ]

    @Test(arguments: Self.scenarios)
    func `binding uses known configured windows and deterministic reset ties`(_ scenario: Scenario) {
        let engine = AccountPolicyEngine(policy: .default)
        let view = Fixtures.view(
            scenario.account, windows: scenario.windows, measuredAt: scenario.measuredAt)
        let binding = engine.binding(for: view, now: Fixtures.now)
        #expect(binding?.kind == scenario.expectedKind, "\(scenario.name)")
        #expect(binding?.remaining == scenario.expectedRemaining, "\(scenario.name)")
    }

    @Test
    func `provider binding override and reversed tie order are respected`() {
        var policy = AccountPolicy.default
        policy.providers[.codex] = ProviderPolicy(bindingWindows: [.monthly, .weekly, .session])
        let view = Fixtures.view("codex-1", windows: [
            Fixtures.sample(.session, 40, resetsAt: Fixtures.now),
            Fixtures.sample(.weekly, 40, resetsAt: Fixtures.now),
            Fixtures.sample(.monthly, 40, resetsAt: Fixtures.now),
        ])
        #expect(AccountPolicyEngine(policy: policy).binding(for: view, now: Fixtures.now)?.kind == .monthly)
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func `nonfinite directly supplied remaining is unknown`(_ remaining: Double) {
        let window = AccountWindowView(kind: .session, remainingPercent: remaining, resetsAt: nil, windowMinutes: nil)
        #expect(AccountPolicyEngine.remaining(window) == nil)
    }
}

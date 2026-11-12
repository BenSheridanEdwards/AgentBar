import AgentBarKit
import Foundation

func key(_ raw: String) -> AccountKey {
    guard let key = AccountKey(rawValue: raw) else { preconditionFailure("Invalid fixture account key: \(raw)") }
    return key
}

func utc(_ raw: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    guard let date = formatter.date(from: raw) else { preconditionFailure("Invalid fixture date: \(raw)") }
    return date
}

/// All access to the mutable instant is protected by the lock.
final class ManualClock: AgentBarClock, @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date

    init(now: Date = Fixtures.now) {
        self.instant = now
    }

    func now() -> Date {
        self.lock.withLock { self.instant }
    }

    func advance(by seconds: TimeInterval) {
        self.lock.withLock { self.instant.addTimeInterval(seconds) }
    }

    func set(_ instant: Date) {
        self.lock.withLock { self.instant = instant }
    }
}

enum Fixtures {
    /// Worked examples use a configured 25% floor.
    static let workedPolicy: AccountPolicy = {
        var policy = AccountPolicy.default
        policy.switchFloorPercent = 25
        return policy
    }()

    static let now = utc("2026-10-23T14:02:00Z")
    static let mini: MachineID = {
        guard let machine = MachineID(rawValue: "mini") else { preconditionFailure("Invalid fixture machine") }
        return machine
    }()

    static let standardConfig = AgentBarConfig(
        machine: MachineConfig(id: Self.mini, displayName: "Mac mini"),
        accounts: [
            AccountMapping(
                accountKey: key("codex-1"),
                provider: .codex,
                label: "Codex 1",
                source: AccountSourceRef(kind: .codexManaged, id: "6F0C2A1E-0000-4000-8000-000000000001")),
            AccountMapping(
                accountKey: key("codex-2"),
                provider: .codex,
                label: "Codex 2",
                source: AccountSourceRef(kind: .codexManaged, id: "6F0C2A1E-0000-4000-8000-000000000002")),
            AccountMapping(
                accountKey: key("claude-1"),
                provider: .claude,
                label: "Claude 1",
                source: AccountSourceRef(kind: .claudeSwap, id: "1")),
            AccountMapping(
                accountKey: key("claude-2"),
                provider: .claude,
                label: "Claude 2",
                source: AccountSourceRef(kind: .claudeSwap, id: "2")),
            AccountMapping(
                accountKey: key("grok-1"),
                provider: .grok,
                label: "Grok 1",
                source: AccountSourceRef(kind: .grokSystem, id: "live")),
            AccountMapping(
                accountKey: key("opencodego"),
                provider: .opencodego,
                label: "OpenCode Go",
                source: AccountSourceRef(kind: .tokenAccount, id: "B1D9..."),
                credentialRef: CredentialRef(
                    keychainService: "com.bensheridanedwards.agentbar.accounts", keychainAccount: "opencodego")),
        ],
        accountPolicy: Self.workedPolicy)

    static var observations: [AccountUsageObservation] {
        [
            observation("codex-1", isActive: true, windows: [sample(.session, 22), sample(.weekly, 61)]),
            observation("codex-2", windows: [sample(.session, 64), sample(.weekly, 40)]),
            observation("claude-1", windows: [sample(.session, 18)]),
            observation("claude-2", windows: [sample(.weekly, 12)]),
            observation("grok-1", windows: [sample(.credits, 80)]),
            observation("opencodego", windows: [
                sample(.session, 91), sample(.weekly, 70), sample(.monthly, 88),
            ]),
        ]
    }

    static var workedInventory: [AccountUsageView] {
        AccountInventoryBuilder.build(mappings: standardConfig.accounts, observations: observations)
    }

    static func sample(
        _ kind: QuotaWindowKind,
        _ remaining: Double?,
        resetsAt: Date? = nil,
        synthetic: Bool = false) -> WindowSample
    {
        let reset: Date = switch kind {
        case .session: utc("2026-10-23T16:40:00Z")
        case .weekly: Self.now.addingTimeInterval(3 * 24 * 60 * 60)
        case .monthly, .credits: Self.now.addingTimeInterval(7 * 24 * 60 * 60)
        }
        return WindowSample(
            kind: kind,
            usedPercent: remaining.map { 100 - $0 },
            resetsAt: resetsAt ?? reset,
            windowMinutes: kind == .session ? 300 : nil,
            isSyntheticPlaceholder: synthetic)
    }

    static func observation(
        _ account: String,
        isActive: Bool = false,
        isDisplaySelected: Bool = false,
        canSwitchTo: Bool = true,
        credentialState: CredentialState = .ok,
        windows: [WindowSample] = [],
        dataConfidence: UsageConfidence? = .exact,
        measuredAt: Date? = Self.now,
        measuredBy: MachineID? = Self.mini,
        error: String? = nil) -> AccountUsageObservation
    {
        guard let mapping = standardConfig.accounts.first(where: { $0.accountKey == key(account) }) else {
            preconditionFailure("Missing fixture mapping: \(account)")
        }
        return AccountUsageObservation(
            ref: mapping.ref,
            isActive: isActive,
            isDisplaySelected: isDisplaySelected,
            canSwitchTo: canSwitchTo,
            credentialState: credentialState,
            windows: windows,
            dataConfidence: dataConfidence,
            measuredAt: measuredAt,
            measuredBy: measuredBy,
            error: error)
    }

    static func view(
        _ account: String,
        isActive: Bool = false,
        credentialState: CredentialState = .ok,
        windows: [WindowSample] = [],
        dataConfidence: UsageConfidence? = .exact,
        measuredAt: Date? = Self.now) -> AccountUsageView
    {
        let observation = Self.observation(
            account,
            isActive: isActive,
            credentialState: credentialState,
            windows: windows,
            dataConfidence: dataConfidence,
            measuredAt: measuredAt)
        let views = AccountInventoryBuilder.build(
            mappings: Self.standardConfig.accounts.filter { $0.accountKey == key(account) },
            observations: [observation])
        guard let view = views.first else { preconditionFailure("Missing fixture view: \(account)") }
        return view
    }

    static func policyEngine(policy: AccountPolicy = Self.workedPolicy) -> AccountPolicyEngine {
        AccountPolicyEngine(policy: policy, options: .init(timeZone: TimeZone(secondsFromGMT: 0)!))
    }

    static func policy(
        subagentFirst: Bool = false,
        plannerMode: OnExhausted = .fallback,
        maxWaitMinutes: Int? = nil,
        fallback: Bool = true) -> AccountPolicy
    {
        var policy = Self.workedPolicy
        if subagentFirst {
            policy.roles[.subagent]?.chain = .links([
                .account(key("opencodego")), .account(key("codex-1")),
                .account(key("codex-2")), .account(key("grok-1")),
            ])
        }
        policy.roles[.planner]?.fallbackChain = .some(.role(.executor))
        policy.roles[.planner]?.onExhausted = plannerMode
        policy.roles[.planner]?.maxWaitMinutes = .some(maxWaitMinutes)
        if !fallback {
            policy.roles[.planner]?.fallbackChain = .some(nil)
        }
        return policy
    }

    static func replacing(
        _ view: AccountUsageView,
        in inventory: [AccountUsageView] = Self.workedInventory) -> [AccountUsageView]
    {
        inventory.map { $0.accountKey == view.accountKey ? view : $0 }
    }
}

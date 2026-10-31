import AgentBarKit
import Foundation

enum ServiceOperation: CaseIterable, Sendable {
    case accounts, usage, chain, recommend, guardCheck, switchAccount, register, heartbeat, agents
}

actor StubUsageSource: UsageSource {
    enum Failure: Error { case unavailable }

    private var values: [AccountUsageObservation]
    private var failing = false
    private(set) var calls = 0

    init(_ values: [AccountUsageObservation] = Fixtures.observations) {
        self.values = values
    }

    func observations() async throws -> [AccountUsageObservation] {
        self.calls += 1
        if self.failing { throw Failure.unavailable }
        return self.values
    }

    func replace(_ values: [AccountUsageObservation]) {
        self.values = values
    }

    func setFailing(_ failing: Bool) {
        self.failing = failing
    }
}

actor RecordingSwitcher: AccountSwitcher {
    private(set) var plans: [SwitchPlan] = []
    let outcome: SwitchOutcome
    let refusal: SwitchRefusal?

    init(outcome: SwitchOutcome = .init(), refusal: SwitchRefusal? = nil) {
        self.outcome = outcome
        self.refusal = refusal
    }

    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        self.plans.append(plan)
        if let refusal = self.refusal { throw refusal }
        return self.outcome
    }
}

actor RecordingClaimSource: ClaimSource {
    private(set) var instants: [Date] = []
    private(set) var callers: [AgentID?] = []
    let snapshot: ClaimSnapshot

    init(_ snapshot: ClaimSnapshot = .none) {
        self.snapshot = snapshot
    }

    func claims(now: Date, caller: AgentID?) async -> ClaimSnapshot {
        self.instants.append(now)
        self.callers.append(caller)
        return self.snapshot
    }
}

struct ServiceFixture: Sendable {
    static let id = AgentID(rawValue: "exec-auth-refactor")!
    let clock: ManualClock
    let usage: StubUsageSource
    let registry: InMemoryAgentRegistryStore
    let service: AgentBarService

    init(
        config: AgentBarConfig = {
            var config = Fixtures.standardConfig
            config.accountPolicy.roles[.planner]?.fallbackChain = .some(.role(.executor))
            return config
        }(),
        usage: StubUsageSource = StubUsageSource(),
        switcher: any AccountSwitcher = UnavailableAccountSwitcher(),
        claims: (any ClaimSource)? = nil,
        clock: ManualClock = ManualClock())
    {
        self.clock = clock
        self.usage = usage
        self.registry = InMemoryAgentRegistryStore(
            machine: config.machine.id,
            policy: config.accountPolicy.agents,
            clock: clock)
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: usage,
                registry: self.registry,
                claims: claims,
                switcher: switcher,
                clock: clock,
                engineOptions: .init(timeZone: TimeZone(secondsFromGMT: 0)!)))
    }

    static func request(
        current: String? = "codex-1",
        role: AgentRole = .executor,
        provider: AccountProvider = .codex) -> RegisterAgentRequest
    {
        RegisterAgentRequest(
            name: "Auth refactor",
            origin: "Test runner",
            role: role,
            executor: ModelSlotRequest(model: "fixture-model", provider: provider),
            id: self.id.rawValue,
            currentTask: "Refactor authentication",
            planner: ModelSlotRequest(model: "fixture-planner", provider: .claude),
            current: current.map { CurrentAccountRequest(provider: provider, accountKey: $0) },
            pid: 12345)
    }

    @discardableResult
    func register(_ request: RegisterAgentRequest = Self.request()) async throws -> AgentRecord {
        try await self.registry.register(AgentRegistrationValidator.validate(request))
    }
}

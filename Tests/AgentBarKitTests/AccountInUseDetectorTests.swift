import AgentBarKit
import Foundation
import Testing

struct AccountInUseDetectorTests {
    private static let caller = AgentID(rawValue: "caller")!
    private static let other = AgentID(rawValue: "other")!

    enum Situation: CaseIterable, Sendable {
        case nothing
        case otherRegistered
        case callerRegistered
        case unclaimedProcess
        case targetAgentLease
        case callerTargetAgentLease
        case targetMachineLease
        case liveLeaseWithUnrelatedActivity
        case combined
    }

    enum Mode: CaseIterable {
        case machine, agent, handoff
    }

    enum SlotSituation: CaseIterable, Sendable {
        case planner, executor, providerOnly, caller, differentAccount, differentProvider
    }

    @Test(arguments: SlotSituation.allCases, [false, true])
    func `slot accounts protect the live provider without treating descriptive slots as activity`(
        _ situation: SlotSituation,
        allowInUse: Bool) throws
    {
        let provider: AccountProvider = situation == .executor ? .codex : .claude
        let live = key("\(provider.rawValue)-1")
        let target = key("\(provider.rawValue)-2")
        let inventory = Fixtures.replacing(Fixtures.view("claude-2", windows: [Fixtures.sample(.session, 70)]))
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: inventory, current: live, now: Fixtures.now))
        let planning = SwitchPlanner.plan(
            SwitchIntent(
                agentID: Self.caller,
                target: .account(target),
                scope: .machine,
                allowInUse: allowInUse,
                from: live),
            outcome: outcome,
            policy: .default)
        if provider == .claude {
            switch planning {
            case let .failure(refusal): #expect(refusal.code == .manualLoginRequired)
            case .success: Issue.record("Claude must refuse before in-use detection")
            }
            return
        }
        let plan = try planning.get()
        let slot = ModelSlot(
            model: "fixture-model",
            provider: situation == .differentProvider ? .grok : provider,
            accountKey: situation == .providerOnly ? nil : (situation == .differentAccount ? target : live))
        let record = AgentRecord(
            id: situation == .caller ? Self.caller : Self.other,
            registration: AgentRegistration(
                name: "Synthetic slot agent",
                origin: "Test runner",
                role: .executor,
                planner: situation == .executor ? nil : slot,
                executor: situation == .executor ? slot : nil),
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
        for liveKnown in [false, true] {
            let verdict = AccountInUseDetector.verdict(
                plan: plan,
                caller: Self.caller,
                inputs: InUseInputs(liveAccount: liveKnown ? [provider: live] : [:], agents: [record]))
            let liveUse = [.planner, .executor].contains(situation) ||
                (!liveKnown && situation == .differentAccount)
            #expect(verdict.blocking == (liveUse && !allowInUse))
            #expect(verdict.reasons == (liveUse ? ["live-account-in-use"] : []))
        }
    }

    @Test(arguments: Situation.allCases, [false, true])
    func `in use rules preserve machine safety across scopes and overrides`(
        _ situation: Situation,
        _ allowInUse: Bool) throws
    {
        for mode in Mode.allCases {
            let plan = try self.plan(mode: mode, allowInUse: allowInUse)
            let verdict = AccountInUseDetector.verdict(
                plan: plan,
                caller: Self.caller,
                inputs: self.inputs(situation))
            let hasAgentLease = [.targetAgentLease, .callerTargetAgentLease, .combined].contains(situation)
            let hasLiveUse = [.otherRegistered, .unclaimedProcess, .liveLeaseWithUnrelatedActivity, .combined]
                .contains(situation)
            let blocks = mode == .machine && (hasAgentLease || (hasLiveUse && !allowInUse))
            #expect(verdict.blocking == blocks, "\(situation), \(mode), override \(allowInUse)")
            if mode != .machine {
                #expect(verdict.reasons.isEmpty)
            } else {
                #expect(verdict.reasons.contains("target-agent-lease") == hasAgentLease)
                #expect(verdict.reasons
                    .contains("live-account-leased") == (situation == .liveLeaseWithUnrelatedActivity))
                let registered = situation == .otherRegistered || situation == .combined
                #expect(verdict.reasons.contains("live-account-in-use") == registered)
                let process = situation == .unclaimedProcess || situation == .combined
                #expect(verdict.reasons.contains("unclaimed-provider-process") == process)
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func `live account leases protect other agents at every scope even when identity is unknown`(
        liveKnown: Bool,
        isCaller: Bool) throws
    {
        for leaseScope in SwitchScope.allCases {
            for mode in Mode.allCases {
                for allowInUse in [false, true] {
                    let verdict = try AccountInUseDetector.verdict(
                        plan: self.plan(mode: mode, allowInUse: allowInUse),
                        caller: Self.caller,
                        inputs: InUseInputs(
                            liveAccount: liveKnown ? [.codex: key("codex-1")] : [:],
                            accountProviders: [key("codex-1"): .codex],
                            leases: [self.lease(
                                agent: isCaller ? Self.caller : Self.other,
                                scope: leaseScope,
                                account: "codex-1")]))
                    #expect(verdict.blocking == (mode == .machine && !isCaller && !allowInUse))
                    #expect(verdict.reasons == (mode == .machine && !isCaller ? ["live-account-leased"] : []))
                }
            }
        }
    }

    @Test
    func `unknown live identity ignores other providers leases`() throws {
        let verdict = try AccountInUseDetector.verdict(
            plan: self.plan(mode: .machine, allowInUse: false),
            caller: Self.caller,
            inputs: InUseInputs(
                accountProviders: [key("grok-1"): .grok],
                leases: [self.lease(agent: Self.other, scope: .machine, account: "grok-1")]))
        #expect(!verdict.blocking)
        #expect(verdict.reasons.isEmpty)
    }

    @Test
    func `unclaimed process blocks even when live account cannot be resolved`() throws {
        let plan = try self.plan(mode: .machine, allowInUse: false)
        let verdict = AccountInUseDetector.verdict(
            plan: plan,
            caller: Self.caller,
            inputs: InUseInputs(unclaimedProcesses: [.codex: 1]))
        #expect(verdict.blocking)
        #expect(verdict.reasons == ["unclaimed-provider-process"])
    }

    @Test
    func `nonpositive process counts are not activity`() throws {
        let plan = try self.plan(mode: .machine, allowInUse: false)
        for count in [-1, 0] {
            let verdict = AccountInUseDetector.verdict(
                plan: plan,
                caller: Self.caller,
                inputs: InUseInputs(unclaimedProcesses: [.codex: count]))
            #expect(!verdict.blocking)
            #expect(verdict.reasons.isEmpty)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func `unknown live identity still protects registered agents except the caller`(
        allowInUse: Bool,
        isCaller: Bool) throws
    {
        for mode in Mode.allCases {
            let verdict = try AccountInUseDetector.verdict(
                plan: self.plan(mode: mode, allowInUse: allowInUse),
                caller: Self.caller,
                inputs: InUseInputs(agents: [self.agent(isCaller ? Self.caller : Self.other, current: "codex-1")]))
            #expect(verdict.blocking == (mode == .machine && !isCaller && !allowInUse))
            #expect(verdict.reasons.contains("live-account-in-use") == (mode == .machine && !isCaller))
        }
    }

    private func plan(mode: Mode, allowInUse: Bool) throws -> SwitchPlan {
        let current = mode == .handoff ? key("claude-1") : key("codex-1")
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: Fixtures.workedInventory,
            current: current,
            now: Fixtures.now))
        return try SwitchPlanner.plan(
            SwitchIntent(
                agentID: Self.caller,
                target: .account(key("codex-2")),
                scope: mode == .agent ? .agent : .machine,
                allowInUse: allowInUse,
                from: current),
            outcome: outcome,
            policy: .default).get()
    }

    private func inputs(_ situation: Situation) -> InUseInputs {
        var agents: [AgentRecord] = []
        var leases: [Lease] = []
        var processes: [AccountProvider: Int] = [:]
        switch situation {
        case .nothing: break
        case .otherRegistered: agents = [self.agent(Self.other, current: "codex-1")]
        case .callerRegistered: agents = [self.agent(Self.caller, current: "codex-1")]
        case .unclaimedProcess: processes = [.codex: 1]
        case .targetAgentLease: leases = [self.lease(agent: Self.other, scope: .agent)]
        case .callerTargetAgentLease: leases = [self.lease(agent: Self.caller, scope: .agent)]
        case .targetMachineLease: leases = [self.lease(agent: Self.other, scope: .machine)]
        case .liveLeaseWithUnrelatedActivity:
            agents = [self.agent(Self.other, current: "codex-2")]
            leases = [self.lease(agent: Self.other, scope: .agent, account: "codex-1")]
            processes = [.grok: 2]
        case .combined:
            agents = [self.agent(Self.other, current: "codex-1")]
            leases = [self.lease(agent: Self.other, scope: .agent)]
            processes = [.codex: 2]
        }
        return InUseInputs(
            liveAccount: [.codex: key("codex-1")],
            agents: agents,
            leases: leases,
            unclaimedProcesses: processes)
    }

    private func agent(_ id: AgentID, current: String) -> AgentRecord {
        AgentRecord(
            id: id,
            registration: AgentRegistration(
                name: "Synthetic agent",
                origin: "test",
                role: .executor,
                current: CurrentAccount(provider: .codex, accountKey: key(current))),
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
    }

    private func lease(agent: AgentID, scope: SwitchScope, account: String = "codex-2") -> Lease {
        Lease(
            leaseId: LeaseID(rawValue: "lse_000001")!,
            accountKey: key(account),
            machine: Fixtures.mini,
            agentId: agent,
            scope: scope,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(600))
    }
}

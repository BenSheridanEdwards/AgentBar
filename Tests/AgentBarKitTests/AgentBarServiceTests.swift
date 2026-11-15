import AgentBarKit
import Foundation
import Testing

struct AgentBarServiceTests {
    @Test(arguments: [nil, .codex, .claude, .grok, .opencodego] as [AccountProvider?])
    func `account summaries filter the inventory and report the local machine`(
        _ provider: AccountProvider?) async throws
    {
        let fixture = ServiceFixture()
        let result = try await fixture.service.accounts(provider: provider)
        let expected = Fixtures.standardConfig.accounts.filter { provider == nil || $0.provider == provider }
        #expect(result.schemaVersion == 1)
        #expect(result.machine == Fixtures.mini)
        #expect(result.accounts.map(\.accountKey) == expected.map(\.accountKey))
        #expect(result.accounts.map(\.accountId) == expected.map(\.ref.accountId))
        #expect(result.accounts.map(\.label) == expected.map(\.label))
        #expect(result.accounts.allSatisfy { $0.credentialState == .ok && $0.canSwitchTo })
    }

    @Test
    func `default usage reproduces the executor worked example`() async throws {
        let result = try await ServiceFixture().service.usage()
        #expect(result.schemaVersion == 1)
        #expect(result.generatedAt == Fixtures.now)
        #expect(result.machine == Fixtures.mini)
        #expect(result.role == .executor)
        #expect(result.roleDefaulted == true)
        let rows: [(String, QuotaWindowKind, Double, Bool)] = [
            ("codex-1", .session, 22, false),
            ("codex-2", .weekly, 40, true),
            ("opencodego", .weekly, 70, true),
        ]
        for (index, (account, window, remaining, allowed)) in rows.enumerated() {
            let row = try #require(result.accounts.first { $0.accountKey == key(account) })
            #expect(row.bindingWindow == window)
            #expect(row.remainingPercentBinding == remaining)
            #expect(row.floorPercent == (account == "opencodego" ? nil : 25))
            #expect(row.preferenceRank == (account == "opencodego" ? 5 : index + 1))
            #expect(row.allowedNow == allowed)
            #expect(row.atOrBelowFloor == (account == "codex-1"))
            #expect(!row.exhausted)
            #expect(row.usageFresh)
        }
        let grok = try #require(result.accounts.first { $0.accountKey == key("grok-1") })
        #expect(grok.preferenceRank == nil)
        #expect(!grok.allowedNow)
        #expect(grok.reason == .excludedProvider)
    }

    @Test(arguments: [false, true])
    func `usage includes only requested supported expansions`(_ include: Bool) async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let result = try await fixture.service.usage(include: include ? [.agents, .chains, .peers, .leases] : [])
        let object = try Self.jsonObject(result)
        #expect((object["agents"] != nil) == include)
        #expect((object["fallbackChains"] != nil) == include)
        #expect(object["peers"] == nil)
        #expect(object["leases"] == nil)
        #expect(object["revision"] == nil)
        #expect(object["policyHash"] == nil)
        if include {
            #expect(result.agents?.map(\.id) == [ServiceFixture.id])
            #expect(Set(result.fallbackChains?.keys.map(\.self) ?? []) == Set(AgentRole.allCases))
        }
    }

    @Test(arguments: [0.0, 599.0, 600.0, 1199.0, 1200.0])
    func `in use identifiers exclude stale and pruned agents`(_ elapsed: Double) async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: "codex-2"))
        fixture.clock.advance(by: elapsed)
        let result = try await fixture.service.usage()
        let row = try #require(result.accounts.first { $0.accountKey == key("codex-2") })
        #expect(row.inUseBy == (elapsed < 600 ? ["mini/exec-auth-refactor"] : []))
        let otherAccountsUnused = result.accounts.filter { $0.accountKey != key("codex-2") }
            .allSatisfy(\.inUseBy.isEmpty)
        #expect(otherAccountsUnused)
    }

    @Test
    func `provider filtering does not renumber the role chain`() async throws {
        let result = try await ServiceFixture().service.usage(role: .planner, provider: .codex)
        #expect(result.role == .planner)
        #expect(result.roleDefaulted == false)
        #expect(result.accounts.map(\.accountKey) == [key("codex-1"), key("codex-2")])
        #expect(result.accounts.map(\.preferenceRank) == [3, 4])
    }

    @Test(arguments: [nil, .planner, .reviewer, .executor, .subagent] as [AgentRole?])
    func `chain documents use a single role or all configured roles`(_ role: AgentRole?) async throws {
        let result = try await ServiceFixture().service.chain(role: role)
        #expect(result.schemaVersion == 1)
        #expect(result.machine == Fixtures.mini)
        if let role {
            #expect(result.role == role)
            let prefix = role == .planner || role == .reviewer ? ["claude-1", "claude-2"] : []
            let expected =
                (prefix + ["codex-1", "codex-2"] +
                    ((role == .executor || role == .subagent) ? ["claude-1", "claude-2"] : []) + ["opencodego"])
                .map(key)
            #expect(result.fallbackChain?.map(\.accountKey) == expected)
            #expect(result.fallbackChain?.map(\.rank) == Array(1...expected.count))
            #expect(result.fallbackChains == nil)
        } else {
            #expect(result.role == nil)
            #expect(result.fallbackChain == nil)
            #expect(Set(result.fallbackChains?.keys.map(\.self) ?? []) == Set(AgentRole.allCases))
        }
    }

    @Test
    func `recommendation uses the registered current and role`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let result = try await fixture.service.recommend(agentID: ServiceFixture.id)
        #expect(result.role == .executor)
        #expect(result.roleDefaulted == false)
        #expect(result.recommendedNext.action == .switchAccount)
        #expect(result.recommendedNext.accountKey == key("codex-2"))
        #expect(result.recommendedNext.urgency == .now)
        #expect(result.recommendedNext.reason == .currentAtFloor)
        #expect(result.recommendedNext.preferenceRank == 2)
        #expect(!result.recommendedNext.handoffRequired)
    }

    @Test
    func `explicit recommendation context overrides registered context`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: "claude-2", role: .planner, provider: .claude))
        let result = try await fixture.service.recommend(
            role: .executor,
            agentID: ServiceFixture.id,
            current: key("codex-2"))
        #expect(result.role == .executor)
        #expect(result.recommendedNext.action == .stay)
        #expect(result.recommendedNext.accountKey == key("codex-2"))
        let usage = try await fixture.service.usage(agentID: ServiceFixture.id)
        #expect(usage.role == .planner)
        #expect(usage.roleDefaulted == false)
    }

    @Test(arguments: [OnExhausted.wait, .fallback])
    func `guard reproduces both planner document examples`(_ mode: OnExhausted) async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy = Fixtures.policy(plannerMode: mode)
        let fixture = ServiceFixture(config: config)
        try await fixture.register(ServiceFixture.request(current: "claude-2", role: .planner, provider: .claude))
        let result = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
        #expect(result.schemaVersion == 1)
        #expect(!result.ok)
        #expect(result.urgency == .now)
        #expect(result.current?.accountKey == key("claude-2"))
        #expect(result.current?.remainingBinding == 12)
        #expect(result.current?.floorPercent == 25)
        #expect(result.waitUntil == utc("2026-10-23T16:40:00Z"))
        #expect(!result.leaseConflict)
        #expect(result.warnings.isEmpty)
        if mode == .wait {
            #expect(result.action == .wait)
            #expect(result.reason == .wait(.planner))
            #expect(result.detail == "Wait until 16:40 (Claude 1 session resets)")
            #expect(result.target?.accountKey == key("claude-1"))
            #expect(result.target?.provider == .claude)
            #expect(result.target?.handoffRequired == false)
        } else {
            #expect(result.action == .switchProvider)
            #expect(result.reason == .fallback(.planner))
            #expect(result.detail == "Claude is at the floor until 16:40; plan on Codex 2")
            #expect(result.target?.accountKey == key("codex-2"))
            #expect(result.target?.provider == .codex)
            #expect(result.target?.handoffRequired == true)
        }
    }

    @Test
    func `unknown guard agents need an explicit current account`() async throws {
        let fixture = ServiceFixture()
        do {
            _ = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
            Issue.record("Unknown agents without explicit context must fail")
        } catch {
            #expect(error == .unknownAgent(ServiceFixture.id))
            #expect(error.dto.error == "unknown-agent")
        }
        let result = try await fixture.service.guardCheck(agentID: ServiceFixture.id, current: key("codex-2"))
        #expect(result.ok)
        #expect(result.action == .stay)
        #expect(result.target == nil)
        #expect(await fixture.registry.agent(ServiceFixture.id) == nil)
    }

    @Test
    func `reads and switching do not imply a heartbeat or update the registered account by default`() async throws {
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(switcher: switcher)
        let registered = try await fixture.register()
        fixture.clock.advance(by: 100)
        _ = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
        _ = try await fixture.service.recommend(agentID: ServiceFixture.id)
        _ = try await fixture.service.switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue, apply: true))
        #expect(await fixture.registry.agent(ServiceFixture.id) == registered)
        #expect(await switcher.plans.count == 1)
    }

    @Test(arguments: [false, true], [nil, false, true] as [Bool?])
    func `switch apply resolves the request flag and dry run default`(_ dryRun: Bool, _ apply: Bool?) async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.switching.dryRunByDefault = dryRun
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(config: config, switcher: switcher)
        try await fixture.register()
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            target: "recommended",
            apply: apply))
        let effectiveApply = apply ?? !dryRun
        #expect(result.applied == effectiveApply)
        #expect(await switcher.plans.count == (effectiveApply ? 1 : 0))
        #expect(result.scope == .agent)
        #expect(result.scopeSource == .default)
        #expect(result.from == key("codex-1"))
        #expect(result.to == key("codex-2"))
        #expect(result.refusal == nil)
    }

    @Test
    func `switch results pass through adapter environment and warnings with the service lease`() async throws {
        let expiry = Fixtures.now.addingTimeInterval(600)
        let switcher = RecordingSwitcher(outcome: SwitchOutcome(
            env: SwitchEnvironment(codexHome: "/synthetic/codex-home", unset: ["LEGACY_TEST_HOME"]),
            leaseID: "lease-fixture",
            leaseExpiresAt: expiry,
            warnings: ["adapter-warning"]))
        let fixture = ServiceFixture(switcher: switcher)
        try await fixture.register()
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            apply: true,
            allowInUse: true))
        #expect(result.applied)
        #expect(result.env?.CODEX_HOME == "/synthetic/codex-home")
        #expect(result.env?.unset == ["LEGACY_TEST_HOME"])
        #expect(try LeaseID(rawValue: #require(result.lease?.leaseId)) != nil)
        #expect(result.lease?.leaseId != "lease-fixture")
        #expect(result.lease?.expiresAt == expiry)
        #expect(result.policy?.targetRemainingBinding == 40)
        #expect(result.policy?.floorPercent == 25)
        #expect(result.policy?.allowed == true)
        #expect(result.warnings.contains("adapter-warning"))
        let plan = try #require(await switcher.plans.first)
        #expect(plan.agentID == ServiceFixture.id)
        #expect(plan.from == key("codex-1"))
        #expect(plan.to == key("codex-2"))
        #expect(plan.allowInUse)
    }

    @Test
    func `unavailable adapters return a refusal without claiming to apply`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            apply: true))
        #expect(!result.applied)
        #expect(result.refusal?.code == .switcherUnavailable)
        #expect(result.env == nil)
        #expect(result.lease == nil)
    }

    @Test(arguments: [false, true])
    func `a recommended stay is a no op without invoking the adapter`(_ apply: Bool) async throws {
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(switcher: switcher)
        try await fixture.register(ServiceFixture.request(current: "codex-2"))
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            apply: apply))
        #expect(!result.applied)
        #expect(result.to == key("codex-2"))
        #expect(result.warnings.contains("already-on-target"))
        #expect(await switcher.plans.isEmpty)
    }

    @Test(arguments: ["codex-1", "missing-account"])
    func `planning refusals never invoke the adapter`(_ target: String) async throws {
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(switcher: switcher)
        try await fixture.register()
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            target: target,
            apply: true))
        #expect(!result.applied)
        #expect(result.refusal?.code == (target == "codex-1" ? .atFloor : .unknownTarget))
        #expect(await switcher.plans.isEmpty)
    }

    @Test(arguments: [SwitchScope.agent, .machine])
    func `explicit switch scope overrides the configured default`(_ scope: SwitchScope) async throws {
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(switcher: switcher)
        try await fixture.register()
        let result = try await fixture.service.switchAccount(SwitchRequest(
            agentId: ServiceFixture.id.rawValue,
            scope: scope,
            apply: true))
        #expect(result.scope == scope)
        #expect(result.scopeSource == .request)
        #expect(await switcher.plans.first?.scope == scope)
    }

    @Test
    func `an account at the floor stays on cooldown across refreshes until its window resets`() async throws {
        let fixture = ServiceFixture()
        let initial = try await fixture.service.usage()
        #expect(initial.accounts.first { $0.accountKey == key("codex-1") }?.reason == .atFloor)
        let observations = Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[0].ref
                ? Fixtures.observation(
                    "codex-1",
                    windows: [Fixtures.sample(.session, 60)]) : observation
        }
        await fixture.usage.replace(observations)
        let updated = try await fixture.service.usage()
        let row = try #require(updated.accounts.first { $0.accountKey == key("codex-1") })
        #expect(row.reason == .hysteresis)
        #expect(!row.atOrBelowFloor)
        #expect(!row.allowedNow)
        #expect(row.remainingPercentBinding == 60)
        #expect(await fixture.usage.calls == 2)
        fixture.clock.advance(by: 3 * 3600)
        let resetObservations = Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[0].ref
                ? Fixtures.observation(
                    "codex-1",
                    windows: [
                        Fixtures.sample(.session, 90, resetsAt: fixture.clock.now().addingTimeInterval(18000)),
                    ], measuredAt: fixture.clock.now()) : observation
        }
        await fixture.usage.replace(resetObservations)
        let resetUsage = try await fixture.service.usage()
        #expect(resetUsage.accounts.first { $0.accountKey == key("codex-1") }?.allowedNow == true)
    }

    @Test(arguments: [false, true])
    func `configuration reload preserves latches unless the account identity changes`(
        _ changeSource: Bool) async throws
    {
        let fixture = ServiceFixture()
        _ = try await fixture.service.usage()
        var observations = Fixtures.observations
        observations[0] = Fixtures.observation(
            "codex-1",
            windows: [Fixtures.sample(.session, 28)])
        await fixture.usage.replace(observations)
        let before = try await fixture.service.usage()
        #expect(before.accounts.first { $0.accountKey == key("codex-1") }?.reason == .hysteresis)

        var config = Fixtures.standardConfig
        config.accountPolicy = Fixtures.policy(subagentFirst: true)
        if changeSource {
            config.accounts[0].source.id = "replacement-source"
            observations[0] = AccountUsageObservation(
                ref: config.accounts[0].ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [Fixtures.sample(.session, 28)],
                dataConfidence: .exact,
                measuredAt: Fixtures.now,
                measuredBy: Fixtures.mini)
            await fixture.usage.replace(observations)
        }
        await fixture.service.replaceConfig(AgentBarConfigLoader.validate(config))
        let after = try await fixture.service.usage()
        let account = try #require(after.accounts.first { $0.accountKey == key("codex-1") })
        #expect(account.remainingPercentBinding == 28)
        #expect(account.reason == (changeSource ? nil : .hysteresis))
        #expect(account.allowedNow == changeSource)
    }

    @Test(arguments: [
        ServiceOperation.accounts, .usage, .chain, .recommend, .guardCheck, .switchAccount,
    ])
    func `usage failures surface without changing the registry`(_ operation: ServiceOperation) async throws {
        let fixture = ServiceFixture()
        let registered = try await fixture.register()
        fixture.clock.advance(by: 30)
        await fixture.usage.setFailing(true)
        do {
            switch operation {
            case .accounts: _ = try await fixture.service.accounts()
            case .usage: _ = try await fixture.service.usage()
            case .chain: _ = try await fixture.service.chain(role: nil)
            case .recommend: _ = try await fixture.service.recommend()
            case .guardCheck: _ = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
            case .switchAccount:
                _ = try await fixture.service.switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue))
            case .register, .heartbeat, .agents: Issue.record("Registry operations tolerate unavailable usage")
            }
            Issue.record("Usage failures must surface")
        } catch {
            guard case let .usageUnavailable(detail) = error else {
                Issue.record("Expected usageUnavailable, got \(error)")
                return
            }
            #expect(!detail.isEmpty)
            #expect(error.dto.error == "usage-unavailable")
        }
        #expect(await fixture.registry.agent(ServiceFixture.id) == registered)
    }

    @Test(arguments: Self.invalidSwitchRequests)
    func `switch request validation reports precise fields without invoking the adapter`(
        _ item: (SwitchRequest, String, String)) async throws
    {
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(switcher: switcher)
        try await fixture.register()
        do {
            _ = try await fixture.service.switchAccount(item.0)
            Issue.record("Invalid switch requests must fail")
        } catch {
            #expect(error == .invalidRequest(field: item.1, code: item.2))
        }
        #expect(await switcher.plans.isEmpty)
    }

    @Test
    func `replacing configuration immediately changes subagent recommendations`() async throws {
        let fixture = ServiceFixture()
        let before = try await fixture.service.recommend(role: .subagent)
        #expect(before.recommendedNext.accountKey == key("codex-2"))
        var config = Fixtures.standardConfig
        config.accountPolicy = Fixtures.policy(subagentFirst: true)
        config.accountPolicy.hysteresisPercent = 7
        let loaded = AgentBarConfigLoader.validate(config)
        await fixture.service.replaceConfig(loaded)
        let after = try await fixture.service.recommend(role: .subagent)
        #expect(after.recommendedNext.accountKey == key("opencodego"))
        #expect(after.recommendedNext.preferenceRank == 1)
        #expect(await fixture.service.configIssues == loaded.issues)
        #expect(await fixture.service.policy().hysteresisPercent == 7)
    }

    @Test(arguments: ["codex-1", "codex-2"])
    func `heartbeats return the current tier rank and switch advice`(_ current: String) async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: current))
        fixture.clock.advance(by: 300)
        let result = try await fixture.service.heartbeat(HeartbeatRequest(
            agentId: ServiceFixture.id.rawValue,
            currentTask: .some("Next step")))
        #expect(result.schemaVersion == 1)
        #expect(result.ok)
        #expect(result.expiresAt == Fixtures.now.addingTimeInterval(900))
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == (current == "codex-1" ? 1 : 2))
        #expect(result.shouldSwitch == (current == "codex-1"))
        #expect(!result.leaseConflict)
        let record = try #require(await fixture.registry.agent(ServiceFixture.id))
        #expect(record.currentTask == "Next step")
        #expect(record.current?.accountKey == key(current))
        #expect(record.lastHeartbeat == fixture.clock.now())
    }

    @Test(arguments: [false, true])
    func `agent listings compute stale state with the injected clock`(_ includeStale: Bool) async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: "codex-2"))
        fixture.clock.advance(by: 600)
        let result = try await fixture.service.agents(includeStale: includeStale)
        #expect(result.machine == Fixtures.mini)
        #expect(result.agents.count == (includeStale ? 1 : 0))
        if includeStale {
            let agent = try #require(result.agents.first)
            #expect(agent.stale)
            #expect(agent.tier == .codex)
            #expect(agent.plannerTier == .claude)
            #expect(agent.preferenceRank == 2)
        }
    }

    @Test
    func `registration validates sanitizes and returns enriched agent metadata`() async throws {
        let fixture = ServiceFixture()
        var request = ServiceFixture.request(current: "codex-2")
        request.name = "  Cafe\u{301}\u{202E}  "
        let agent = try await fixture.service.register(request)
        #expect(agent.id == ServiceFixture.id)
        #expect(agent.name == "Café")
        #expect(agent.machine == Fixtures.mini)
        #expect(agent.tier == .codex)
        #expect(agent.plannerTier == .claude)
        #expect(agent.preferenceRank == 2)
        #expect(agent.registeredAt == Fixtures.now)
        #expect(!agent.stale)
        let encoded = try Self.jsonObject(agent)
        #expect(encoded["pid"] == nil)
        #expect(await fixture.registry.agent(ServiceFixture.id)?.pid == 12345)
    }

    @Test
    func `registration and heartbeat validation errors preserve field and code`() async throws {
        let fixture = ServiceFixture()
        var request = ServiceFixture.request()
        request.name = " "
        do {
            _ = try await fixture.service.register(request)
            Issue.record("Empty names must fail registration")
        } catch {
            #expect(error == .invalidRequest(field: "name", code: "empty"))
            #expect(error.dto.error == "invalid-request")
        }
        do {
            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: "Bad ID"))
            Issue.record("Invalid heartbeat IDs must fail")
        } catch {
            #expect(error == .invalidRequest(field: "agentId", code: "pattern"))
        }
        #expect(await fixture.registry.list(includeStale: true).isEmpty)
    }

    @Test
    func `registry errors map into service errors`() async throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.agents.maxAgents = 1
        let fixture = ServiceFixture(config: config)
        do {
            _ = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
            Issue.record("Unknown heartbeat agents must fail")
        } catch {
            #expect(error == .unknownAgent(ServiceFixture.id))
        }
        _ = try await fixture.service.register(ServiceFixture.request())
        var second = ServiceFixture.request()
        second.id = "another-agent"
        do {
            _ = try await fixture.service.register(second)
            Issue.record("A full registry must reject a new ID")
        } catch {
            #expect(error == .registryFull(max: 1))
            #expect(error.dto.error == "registry-full")
        }
    }

    @Test(arguments: [RegistryError.busy, .unavailable])
    func `registry read failures refuse applied machine switches without invoking the adapter`(
        _ error: RegistryError) async throws
    {
        let switcher = RecordingSwitcher()
        let leases = InMemoryLeaseStore()
        let service = AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: FailingAgentRegistryStore(error, failLookup: false),
                switcher: switcher,
                clock: ManualClock(),
                leases: leases))
        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .machine, apply: true),
            current: key("codex-1"))
        #expect(!result.applied)
        #expect(result.refusal?.code == (error == .busy ? .lockBusy : .adapterFailed))
        #expect(result.refusal?.code.exitCode == (error == .busy ? 75 : 69))
        #expect(await switcher.plans.isEmpty)
        #expect(await leases.leases(now: Fixtures.now).isEmpty)
    }

    @Test(arguments: [RegistryError.busy, .unavailable], [false, true])
    func `usage omits unavailable agent expansions and warns without losing account usage`(
        _ error: RegistryError,
        _ includeAgents: Bool) async throws
    {
        let service = Self.service(registry: FailingAgentRegistryStore(error))
        let result = try await service.usage(include: includeAgents ? [.agents, .chains] : [])
        #expect(result.agents == nil)
        #expect(try (Self.jsonObject(result))["agents"] == nil)
        #expect(try #require(result.warnings).contains(PolicyWarning("registry-unavailable")))
        #expect(!result.accounts.isEmpty)
        let hasNoInUseAgents = result.accounts.allSatisfy(\.inUseBy.isEmpty)
        #expect(hasNoInUseAgents)
        #expect((result.fallbackChains != nil) == includeAgents)
        #expect(result.accounts.first { $0.accountKey == key("codex-2") }?.remainingPercentBinding == 40)
    }

    @Test(arguments: [RegistryError.busy, .unavailable], [
        ServiceOperation.usage, .recommend, .guardCheck, .switchAccount, .heartbeat, .agents,
    ])
    func `registry lookup failures propagate their service errors`(
        _ error: RegistryError,
        _ operation: ServiceOperation) async throws
    {
        let switcher = RecordingSwitcher()
        let service = Self.service(registry: FailingAgentRegistryStore(error), switcher: switcher)
        do {
            switch operation {
            case .usage: _ = try await service.usage(agentID: ServiceFixture.id, include: [.agents])
            case .recommend: _ = try await service.recommend(agentID: ServiceFixture.id)
            case .guardCheck: _ = try await service.guardCheck(agentID: ServiceFixture.id)
            case .switchAccount:
                _ = try await service.switchAccount(SwitchRequest(agentId: ServiceFixture.id.rawValue, apply: true))
            case .heartbeat: _ = try await service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
            case .agents: _ = try await service.agents()
            default: Issue.record("Unexpected operation")
            }
            Issue.record("Registry failures must surface")
        } catch let failure {
            #expect(failure == (error == .busy ? .registryBusy : .registryUnavailable))
            #expect(failure.dto.error == (error == .busy ? "registry-busy" : "registry-unavailable"))
        }
        #expect(await switcher.plans.isEmpty)
    }

    @Test(arguments: [RegistryError.busy, .unavailable, .recordTooLarge(maxBytes: 65536)])
    func `registration write failures map into service errors`(_ error: RegistryError) async throws {
        let service = Self.service(registry: FailingAgentRegistryStore(error, failPrune: false))
        do {
            _ = try await service.register(ServiceFixture.request())
            Issue.record("Registry writes must surface failures")
        } catch let failure {
            let expected: AgentBarServiceError = switch error {
            case .busy: .registryBusy
            case .unavailable: .registryUnavailable
            default: .invalidRequest(field: "agent", code: "too-large")
            }
            #expect(failure == expected)
        }
    }

    @Test(arguments: [RegistryError.busy, .unavailable])
    func `heartbeat write failures map after a successful agent lookup`(_ error: RegistryError) async throws {
        let record = try await ServiceFixture().register()
        let lease = AgentLifecycleFixture.lease(agent: ServiceFixture.id, ttl: 3600)
        let leases = InMemoryLeaseStore(leases: [lease])
        let service = AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: FailingAgentRegistryStore(error, failLookup: false, failPrune: false, lookupResult: record),
                clock: ManualClock(),
                leases: leases))
        do {
            _ = try await service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
            Issue.record("Registry writes must surface failures")
        } catch let failure {
            #expect(failure == (error == .busy ? .registryBusy : .registryUnavailable))
        }
        #expect(await leases.leases(now: Fixtures.now) == [lease])
    }

    @Test(arguments: [false, true])
    func `claims use the injected instant and do not limit account recommendations`(_ held: Bool) async throws {
        let claims = RecordingClaimSource(ClaimSnapshot(
            counts: [key("codex-2"): 2],
            heldByCaller: held ? [key("codex-2")] : []))
        let config = Fixtures.standardConfig
        let fixture = ServiceFixture(config: config, claims: claims)
        let result = try await fixture.service.recommend(agentID: ServiceFixture.id, current: key("codex-1"))
        #expect(result.recommendedNext.accountKey == key("codex-2"))
        #expect(await claims.instants == [Fixtures.now])
        #expect(await claims.callers == [ServiceFixture.id])
    }

    private static func jsonObject(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(value)) as? [String: Any])
    }

    private static func service(
        registry: any AgentRegistryStoring,
        switcher: any AccountSwitcher = UnavailableAccountSwitcher()) -> AgentBarService
    {
        AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(), registry: registry, switcher: switcher, clock: ManualClock()))
    }

    private static var invalidSwitchRequests: [(SwitchRequest, String, String)] {
        [
            (SwitchRequest(agentId: "Bad ID"), "agentId", "pattern"),
            (SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "Bad Key"), "target", "pattern"),
            (
                SwitchRequest(agentId: ServiceFixture.id.rawValue, reason: String(repeating: "x", count: 201)),
                "reason", "too-long"),
            (
                SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", provider: .claude),
                "provider", "mismatch"),
        ]
    }
}

extension AgentBarServiceTests {
    @Test
    func `a heartbeat crossing the prune deadline during usage refresh cannot renew a lease`() async throws {
        let clock = ManualClock()
        let usage = SuspendedAgentUsageSource()
        var config = Fixtures.standardConfig
        config.accountPolicy.leases.ttlSeconds = 3600
        let registry = InMemoryAgentRegistryStore(
            machine: Fixtures.mini, policy: config.accountPolicy.agents, clock: clock)
        _ = try await registry.register(AgentRegistrationValidator.validate(ServiceFixture.request()))
        let lease = try Lease(
            leaseId: #require(LeaseID(rawValue: "lse_000001")),
            accountKey: key("codex-1"),
            machine: Fixtures.mini,
            agentId: ServiceFixture.id,
            scope: .agent,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(3600))
        let leases = InMemoryLeaseStore(leases: [lease])
        let audit = InMemorySwitchAuditLog()
        let service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: usage, registry: registry, clock: clock, leases: leases, audit: audit))
        clock.advance(by: 1199)
        let heartbeat = Task {
            try await service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        }
        await usage.waitUntilSuspended()
        clock.advance(by: 1)
        await usage.release()
        do {
            _ = try await heartbeat.value
            Issue.record("A heartbeat crossing the prune deadline must fail before renewing leases")
        } catch {
            #expect((error as? AgentBarServiceError) == .unknownAgent(ServiceFixture.id))
        }
        #expect(await registry.agent(ServiceFixture.id) == nil)
        #expect(await leases.leases(now: clock.now()).isEmpty)
        let released = await audit.records
        #expect(released.count == 1)
        #expect(released.first?.action == .leaseRelease)
        #expect(released.first?.actor.kind == .cli)
        #expect(released.first?.lease == lease.leaseId)
    }

    @Test(arguments: [
        (AgentRole.executor, AccountProvider.codex, "codex-2", 2),
        (.planner, .claude, "claude-2", 2),
        (.planner, .codex, "codex-2", 4),
    ])
    func `registry operations retain tiers and latches when usage is unavailable`(
        _ role: AgentRole, _ provider: AccountProvider, _ current: String, _ rank: Int) async throws
    {
        let clock = ManualClock()
        let usage = StubUsageSource()
        await usage.setFailing(true)
        let registry = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: clock)
        let latch = FloorLatch(
            accountKey: key("codex-1"),
            window: .session,
            releaseAt: Fixtures.now.addingTimeInterval(3600),
            latchedAt: Fixtures.now)
        let latches = AgentRegistryLatchRecorder([key("codex-1"): latch])
        var config = Fixtures.standardConfig
        config.accountPolicy = Fixtures.policy()
        let service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: usage, registry: registry, clock: clock, latchStore: latches))
        let registered = try await service.register(ServiceFixture.request(
            current: current, role: role, provider: provider))
        #expect(registered.tier == Tier(provider: provider))
        #expect(registered.preferenceRank == rank)
        clock.advance(by: 120)
        let heartbeat = try await service.heartbeat(HeartbeatRequest(
            agentId: ServiceFixture.id.rawValue, currentTask: .some("Usage-independent update")))
        #expect(heartbeat.tier == Tier(provider: provider))
        #expect(heartbeat.preferenceRank == rank)
        #expect(!heartbeat.shouldSwitch)
        #expect(!heartbeat.leaseConflict)
        #expect(heartbeat.warnings?.contains(PolicyWarning("usage-unavailable")) == true)
        #expect(heartbeat.warnings?.contains(PolicyWarning("usage-unknown")) == true)
        #expect(heartbeat.expiresAt == clock.now().addingTimeInterval(600))
        let listed = try await service.agents()
        let agent = try #require(listed.agents.first)
        #expect(agent.tier == Tier(provider: provider))
        #expect(agent.preferenceRank == rank)
        #expect(agent.currentTask == "Usage-independent update")
        #expect(agent.lastHeartbeat == clock.now())
        #expect(await latches.saves.isEmpty)
        #expect(await latches.loads == 1)
        #expect(await latches.load() == [key("codex-1"): latch])
        let unregistered = try await service.unregister(UnregisterAgentRequest(agentId: ServiceFixture.id.rawValue))
        #expect(unregistered.ok)
        #expect(unregistered.registered)
        #expect(await latches.saves.isEmpty)
    }

    @Test(arguments: [false, true])
    func `stale or missing current observations suppress heartbeat switch advice`(_ missing: Bool) async throws {
        var observations = Fixtures.observations.filter { $0.ref != Fixtures.standardConfig.accounts[0].ref }
        if !missing {
            observations.append(Fixtures.observation(
                "codex-1",
                windows: [Fixtures.sample(.session, 5)],
                measuredAt: Fixtures.now.addingTimeInterval(-Double(AccountPolicy.default.maxUsageAgeSeconds) - 1)))
        }
        let fixture = ServiceFixture(usage: StubUsageSource(observations))
        try await fixture.register()
        let result = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(result.tier == .codex)
        #expect(result.preferenceRank == 1)
        #expect(!result.shouldSwitch)
        #expect(result.warnings?.contains(PolicyWarning("usage-unknown")) == true)
        #expect(result.warnings?.contains(PolicyWarning("usage-unavailable")) != true)
    }

    @Test(arguments: [nil, "unmapped-account"] as [String?])
    func `a missing current account evaluation suppresses heartbeat switch advice`(_ current: String?) async throws {
        let fixture = ServiceFixture()
        try await fixture.register(ServiceFixture.request(current: current))
        let result = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(!result.shouldSwitch)
        #expect(result.preferenceRank == nil)
        #expect(result.warnings?.contains(PolicyWarning("usage-unknown")) == true)
    }

    @Test(arguments: ["current", "planner", "executor"], [false, true])
    func `registration and heartbeat reject mapped account provider mismatches without writing`(
        _ field: String, _ heartbeat: Bool) async throws
    {
        let fixture = ServiceFixture()
        let original = try await fixture.register()
        fixture.clock.advance(by: 120)
        var request = ServiceFixture.request()
        switch field {
        case "current": request.current = CurrentAccountRequest(provider: .grok, accountKey: "codex-1")
        case "planner":
            request.planner = ModelSlotRequest(model: "fixture-model", provider: .claude, accountKey: "codex-2")
        default:
            request.executor = ModelSlotRequest(model: "fixture-model", provider: .grok, accountKey: "codex-2")
        }
        do {
            if heartbeat {
                _ = try await fixture.service.heartbeat(HeartbeatRequest(
                    agentId: ServiceFixture.id.rawValue,
                    current: .some(request.current),
                    planner: .some(request.planner),
                    executor: .some(request.executor)))
            } else {
                _ = try await fixture.service.register(request)
            }
            Issue.record("Mapped provider mismatches must fail")
        } catch {
            #expect(error == .invalidRequest(field: "\(field).provider", code: "mismatch"))
        }
        #expect(await fixture.registry.agent(ServiceFixture.id) == original)
        #expect(await fixture.usage.calls == 0)
    }

    @Test
    func `unmapped account keys remain opaque for registration and heartbeat`() async throws {
        let fixture = ServiceFixture()
        var request = ServiceFixture.request(current: "custom-current", provider: .grok)
        request.planner = ModelSlotRequest(model: "fixture-planner", provider: .claude, accountKey: "custom-planner")
        request.executor = ModelSlotRequest(model: "fixture-executor", provider: .grok, accountKey: "custom-executor")
        let agent = try await fixture.service.register(request)
        #expect(agent.current?.accountKey == key("custom-current"))
        #expect(agent.planner?.accountKey == key("custom-planner"))
        #expect(agent.executor?.accountKey == key("custom-executor"))
        _ = try await fixture.service.heartbeat(HeartbeatRequest(
            agentId: ServiceFixture.id.rawValue,
            current: .some(CurrentAccountRequest(provider: .codex, accountKey: "other-current")),
            planner: .some(ModelSlotRequest(model: "fixture-planner", provider: .grok, accountKey: "other-planner")),
            executor: .some(ModelSlotRequest(
                model: "fixture-executor",
                provider: .codex,
                accountKey: "other-executor"))))
        let stored = try #require(await fixture.registry.agent(ServiceFixture.id))
        #expect(stored.current?.accountKey == key("other-current"))
        #expect(stored.planner?.accountKey == key("other-planner"))
        #expect(stored.executor?.accountKey == key("other-executor"))
    }
}

private actor AgentRegistryLatchRecorder: FloorLatchStoring {
    private var latches: [AccountKey: FloorLatch]
    private(set) var loads = 0
    private(set) var saves: [[AccountKey: FloorLatch]] = []

    init(_ latches: [AccountKey: FloorLatch]) {
        self.latches = latches
    }

    func load() -> [AccountKey: FloorLatch] {
        self.loads += 1
        return self.latches
    }

    func save(_ latches: [AccountKey: FloorLatch]) {
        self.saves.append(latches)
        self.latches = latches
    }
}

private actor SuspendedAgentUsageSource: UsageSource {
    private var continuation: CheckedContinuation<[AccountUsageObservation], Never>?
    private var waitingForSuspension: CheckedContinuation<Void, Never>?

    func observations() async -> [AccountUsageObservation] {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.waitingForSuspension?.resume()
            self.waitingForSuspension = nil
        }
    }

    func waitUntilSuspended() async {
        guard self.continuation == nil else { return }
        await withCheckedContinuation { self.waitingForSuspension = $0 }
    }

    func release() {
        self.continuation?.resume(returning: Fixtures.observations)
        self.continuation = nil
    }
}

private actor FloorRecorder {
    var count = 0
    func record() { self.count += 1 }
}

extension AgentBarServiceTests {
    @Test func `account refresh passes views policy and time to the injected recorder`() async throws {
        let recorder = FloorRecorder()
        var dependencies = AgentBarServiceDependencies(
            usage: StubUsageSource(), registry: ServiceFixture().registry, clock: ManualClock())
        dependencies.floorBreachRecorder = { accounts, policy, now in
            #expect(!accounts.isEmpty)
            #expect(policy.switchFloorPercent == 25)
            #expect(now == Fixtures.now)
            await recorder.record()
        }
        let service = AgentBarService(config: Fixtures.standardConfig, dependencies: dependencies)
        _ = try await service.accounts()
        #expect(await recorder.count == 1)
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing

@Suite(.serialized, CodexCredentialFixtures())
@MainActor
struct CompositeAccountSwitcherTests {
    @Test
    func `executor handoff from Claude returns the next Codex home without promoting`() async throws {
        let container = try CodexAccountPromotionTestContainer(
            suiteName: "composite-switch-\(UUID().uuidString)",
            liveHomeName: ".codex")
        defer { container.tearDown() }
        let liveData = try container.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "acct-live")
        let target = try container.createManagedAccount(
            persistedEmail: "target@example.com", authAccountID: "acct-target")
        try container.persistAccounts([target])
        let mappings = [
            Self.mapping("claude-1", .claude, .claudeSwap, "1"),
            Self.mapping("claude-2", .claude, .claudeSwap, "2"),
            Self.mapping("codex-1", .codex, .codexSystem, "live"),
            Self.mapping("codex-2", .codex, .codexManaged, target.id.uuidString),
        ]
        let homes = AgentBarHomes(
            baseEnvironment: ["HOME": container.rootURL.path, "CODEX_HOME": container.liveHomeURL.path],
            userHome: container.rootURL)
        let switcher = CompositeAccountSwitcher(codex: CodexAccountSwitcher(
            store: container.fileStore, managedHomesRoot: container.managedHomesURL, homes: homes))
        let service = Self.service(mappings: mappings, remaining: ["codex-2": 70], switcher: switcher)
        let result = try await service.switchAccount(
            SwitchRequest(agentId: "executor-agent", role: .executor, apply: true),
            current: AccountKey(rawValue: "claude-1"))

        #expect(result.applied)
        #expect(result.to?.rawValue == "codex-2")
        #expect(result.handoffRequired)
        #expect(result.scope == .agent)
        #expect(result.env?.CODEX_HOME == target.managedHomePath)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(try container.liveAuthData() == liveData)
        #expect(try container.loadAccounts().accounts.count == 1)
    }

    @Test(arguments: [0.0, 80.0])
    func `OpenCode Go hands off without an environment at any usage level`(remaining: Double) async throws {
        let mapping = Self.mapping("opencodego", .opencodego, .opencodegoAmbient, "default")
        let service = Self.service(
            mappings: [mapping],
            remaining: ["opencodego": remaining],
            switcher: CompositeAccountSwitcher(codex: UnavailableAccountSwitcher()))
        let result = try await service.switchAccount(
            SwitchRequest(agentId: "executor-agent", target: "opencodego", apply: true))

        #expect(result.applied)
        #expect(result.handoffRequired)
        #expect(result.scope == .agent)
        #expect(result.env == nil)
        #expect(result.warnings.contains("opencodego-exhausted") == (remaining == 0))
    }

    @Test(arguments: AccountProvider.allCases)
    func `dispatches only to the target provider adapter`(provider: AccountProvider) async throws {
        let switcher = CompositeAccountSwitcher(
            codex: RecordingSwitcher(provider: .codex),
            claude: RecordingSwitcher(provider: .claude),
            grok: RecordingSwitcher(provider: .grok),
            openCodeGo: RecordingSwitcher(provider: .opencodego))
        let mapping = Self.mapping("target", provider, .tokenAccount, UUID().uuidString)
        let result = try await Self.service(
            mappings: [mapping],
            remaining: ["target": 80],
            switcher: switcher,
            policy: AccountPolicy(excludedProviders: [])).switchAccount(
            SwitchRequest(agentId: "executor-agent", target: "target", apply: true))

        if provider == .claude {
            #expect(result.refusal?.code == .manualLoginRequired)
            #expect(!result.applied)
        } else {
            #expect(result.applied)
            #expect(result.warnings.contains("adapter-\(provider.rawValue)"))
        }
    }

    private static func mapping(
        _ key: String, _ provider: AccountProvider, _ source: AccountSourceKind, _ id: String) -> AccountMapping
    {
        AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: provider,
            label: key,
            source: AccountSourceRef(kind: source, id: id))
    }

    private static func service(
        mappings: [AccountMapping],
        remaining: [String: Double],
        switcher: any AccountSwitcher,
        policy: AccountPolicy = .default) -> AgentBarService
    {
        let machine = MachineID(rawValue: "fixture-mac")!
        let clock = CompositeClock()
        return AgentBarService(
            config: AgentBarConfig(machine: MachineConfig(id: machine), accounts: mappings, accountPolicy: policy),
            dependencies: AgentBarServiceDependencies(
                usage: CompositeUsage(mappings: mappings, remaining: remaining),
                registry: InMemoryAgentRegistryStore(machine: machine, policy: .init(), clock: clock),
                switcher: switcher,
                clock: clock))
    }
}

private struct CompositeClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_792_842_000) }
}

private struct CompositeUsage: UsageSource {
    let mappings: [AccountMapping]
    let remaining: [String: Double]

    func observations() async throws -> [AccountUsageObservation] {
        self.mappings.map { mapping in
            AccountUsageObservation(
                ref: mapping.ref,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [QuotaWindowKind.session, .weekly, .credits].map {
                    WindowSample(
                        kind: $0,
                        usedPercent: 100 - self.remaining[mapping.accountKey.rawValue, default: 10],
                        resetsAt: nil,
                        windowMinutes: nil)
                },
                measuredAt: CompositeClock().now())
        }
    }
}

private struct RecordingSwitcher: AccountSwitcher {
    let provider: AccountProvider

    func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        #expect(plan.provider == self.provider)
        return SwitchOutcome(warnings: ["adapter-\(self.provider.rawValue)"])
    }
}

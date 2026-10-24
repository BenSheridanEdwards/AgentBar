import AgentBarKit
import Foundation
import Testing

struct SwitchAuditFailureTests {
    @Test
    func `audit failure warns on the applied result and event without rolling back the switch`() async throws {
        let audit = FailingSwitchAudit()
        let leases = InMemoryLeaseStore()
        let switcher = RecordingSwitcher(outcome: SwitchOutcome(
            env: SwitchEnvironment(codexHome: "/synthetic/home", unset: ["OPENAI_API_KEY"]),
            warnings: ["uses-default-home"]))
        let service = self.service(audit: audit, leases: leases, switcher: switcher)
        let events = await service.switchEvents()

        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: true),
            current: key("codex-1"))

        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(result.to == key("codex-2"))
        #expect(result.env?.CODEX_HOME == "/synthetic/home")
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.warnings == ["uses-default-home", "audit-unavailable"])
        let persisted = try #require(await leases.leases(now: Fixtures.now).first)
        #expect(result.lease?.leaseId == persisted.leaseId.rawValue)
        #expect(persisted.accountKey == key("codex-2"))
        #expect(await switcher.plans.count == 1)
        #expect(await audit.attempts.count == 1)
        #expect(await audit.attempts.first?.applied == true)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.phase == .applying)
        let applied = try #require(await iterator.next())
        #expect(applied.phase == .applied)
        #expect(applied.result == result)
    }

    @Test
    func `dry runs do not acquire an audit failure warning when audit is not requested`() async throws {
        let audit = FailingSwitchAudit()
        let service = self.service(audit: audit)
        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2"), current: key("codex-1"))
        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(!result.warnings.contains("audit-unavailable"))
        #expect(await audit.attempts.isEmpty)
    }

    @Test(arguments: [false, true])
    func `callers can suppress configured dry run audit records`(_ auditsDryRun: Bool) async throws {
        let audit = InMemorySwitchAuditLog()
        let service = self.service(audit: audit, logDryRuns: true)
        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: false),
            current: key("codex-1"),
            auditsDryRun: auditsDryRun)

        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(await audit.records.count == (auditsDryRun ? 1 : 0))
        #expect(await audit.records.allSatisfy { !$0.applied })
    }

    @Test(arguments: [false, true])
    func `dry run audit suppression prevents failure warnings`(_ auditsDryRun: Bool) async throws {
        let audit = FailingSwitchAudit()
        let service = self.service(audit: audit, logDryRuns: true)
        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: false),
            current: key("codex-1"),
            auditsDryRun: auditsDryRun)

        #expect(!result.applied)
        #expect(result.refusal == nil)
        #expect(result.warnings.contains("audit-unavailable") == auditsDryRun)
        #expect(await audit.attempts.count == (auditsDryRun ? 1 : 0))
    }

    @Test(arguments: [false, true])
    func `applied switches are audited when dry run audit is suppressed`(_ logDryRuns: Bool) async throws {
        let audit = InMemorySwitchAuditLog()
        let service = self.service(audit: audit, logDryRuns: logDryRuns)
        let result = try await service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: true),
            current: key("codex-1"),
            auditsDryRun: false)

        #expect(result.applied)
        #expect(result.refusal == nil)
        #expect(await audit.records.count == 1)
        #expect(await audit.records.first?.applied == true)
    }

    @Test
    func `post check audit failure reaches refresh warnings without suppressing the reversion`() async throws {
        let audit = FailingSwitchAudit()
        let checks = InMemoryPostCheckStore(checks: [PendingPostCheck(
            id: "lse_000001",
            provider: .codex,
            expected: key("codex-2"),
            previous: key("codex-1"),
            dueAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(600))])
        let service = self.service(audit: audit, postChecks: checks)
        let usage = try await service.usage()
        #expect(usage.warnings?.contains(PolicyWarning("audit-unavailable")) == true)
        #expect(usage.warnings?.contains(PolicyWarning("switch-reverted")) == true)
        #expect(await audit.attempts.count == 1)
        #expect(await audit.attempts.first?.result == .reverted)
        #expect(await checks.load().first?.lastWarning == PolicyWarning("switch-reverted"))
    }

    private func service(
        audit: any SwitchAuditing,
        leases: any LeaseStoring = InMemoryLeaseStore(),
        switcher: any AccountSwitcher = RecordingSwitcher(),
        postChecks: any PostCheckStoring = InMemoryPostCheckStore(),
        logDryRuns: Bool = false) -> AgentBarService
    {
        let clock = ManualClock()
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = logDryRuns
        return AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(),
                registry: InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: AgentsPolicy(), clock: clock),
                switcher: switcher,
                clock: clock,
                leases: leases,
                audit: audit,
                postChecks: postChecks,
                liveAccounts: AuditFailureLiveAccounts()))
    }
}

private actor FailingSwitchAudit: SwitchAuditing {
    private(set) var attempts: [SwitchAuditRecord] = []

    func append(_ record: SwitchAuditRecord) {
        self.attempts.append(record)
    }

    func appendReportingFailure(_ record: SwitchAuditRecord) -> Bool {
        self.append(record)
        return false
    }
}

private struct AuditFailureLiveAccounts: LiveAccountSource {
    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        [.codex: key("codex-1")]
    }
}

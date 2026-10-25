import AgentBarKit
import Foundation
import Testing

struct AccountAnnotationSwitchTests {
    struct Block: Sendable {
        let status: AccountStatus?
        let expires: String?
        let code: String
    }

    private static let blocks: [Block] = [
        Block(status: .disabled, expires: nil, code: "account-disabled"),
        Block(status: .exhausted, expires: nil, code: "account-exhausted"),
        Block(status: .active, expires: "2026-10-22T00:00:00Z", code: "account-expired"),
    ]

    @Test(arguments: Self.blocks)
    func `explicit switches refuse blocked targets despite override scope and in use flags`(
        _ block: Block) throws
    {
        let outcome = try self.outcome(block, note: "sk-switch-secret /Users/hidden/codex-home")
        let intent = SwitchIntent(
            agentID: ServiceFixture.id,
            target: .account(key("codex-2")),
            scope: .machine,
            overrideFloor: true,
            reason: "finish the current step",
            allowInUse: true,
            from: key("codex-1"))
        let refusal = try self.refusal(SwitchPlanner.plan(intent, outcome: outcome, policy: .default))
        #expect(refusal.code.rawValue == block.code)
        #expect(refusal.code.exitCode == 1)
        #expect(refusal.code.httpStatus == 422)
        #expect(refusal.code.retryable == false)
        #expect(!refusal.detail.isEmpty)
        #expect(!refusal.detail.contains("sk-switch-secret"))
        #expect(!refusal.detail.contains("/Users/hidden"))
    }

    @Test
    func `a recommended switch refuses when the recommended target is blocked`() throws {
        let outcome = try self.outcome(Self.blocks[0])
        let blocked = try #require(outcome.evaluation.evaluation(for: key("codex-2")))
        let recommendation = Recommendation(
            action: .switchAccount,
            provider: .codex,
            accountKey: key("codex-2"),
            preferenceRank: blocked.preferenceRank,
            urgency: .now,
            reason: ReasonCode("chain-preferred"),
            detail: "Switch to Codex 2",
            waitUntil: nil,
            handoffRequired: false)
        let forced = RecommendationOutcome(
            evaluation: outcome.evaluation,
            recommendation: recommendation,
            current: outcome.current,
            target: blocked,
            warnings: [])
        let refusal = try self.refusal(SwitchPlanner.plan(
            SwitchIntent(agentID: ServiceFixture.id, from: key("codex-1")),
            outcome: forced,
            policy: .default))
        #expect(refusal.code.rawValue == "account-disabled")
        #expect(refusal.code.exitCode == 1)
        #expect(refusal.code.httpStatus == 422)
    }

    @Test
    func `an unrestricted handoff target stays refused while it is disabled`() throws {
        let mapping = try self.mapping("opencodego", status: .disabled)
        let current = try self.mapping("codex-1")
        let views = self.inventory([current, mapping], observations: [
            self.observation(current, remaining: 90),
            self.observation(mapping, remaining: 90),
        ])
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: views, current: key("codex-1"), now: Fixtures.now))
        let refusal = try self.refusal(SwitchPlanner.plan(
            SwitchIntent(agentID: ServiceFixture.id, target: .account(key("opencodego")), from: key("codex-1")),
            outcome: outcome,
            policy: .default))
        #expect(refusal.code.rawValue == "account-disabled")
        let cleared = try self.mapping("opencodego")
        let open = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: self.inventory([current, cleared], observations: [
                self.observation(current, remaining: 90),
                self.observation(cleared, remaining: 90),
            ]),
            current: key("codex-1"),
            now: Fixtures.now))
        let plan = try SwitchPlanner.plan(
            SwitchIntent(agentID: ServiceFixture.id, target: .account(key("opencodego")), from: key("codex-1")),
            outcome: open,
            policy: .default).get()
        #expect(plan.to == key("opencodego"))
        #expect(plan.handoffRequired)
    }

    @Test
    func `an already on target request does not bypass a manual restriction`() throws {
        let account = try self.mapping("codex-1", status: .disabled)
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: self.inventory([account], observations: [self.observation(account, remaining: 90)]),
            current: key("codex-1"),
            now: Fixtures.now))
        let intent = SwitchIntent(
            agentID: ServiceFixture.id,
            target: .account(key("codex-1")),
            scope: .machine,
            overrideFloor: true,
            reason: "already here",
            allowInUse: true,
            from: key("codex-1"))
        let refusal = try self.refusal(SwitchPlanner.plan(intent, outcome: outcome, policy: .default))
        #expect(refusal.code.rawValue == "account-disabled")
        #expect(refusal.code.httpStatus == 422)
        #expect(!refusal.code.retryable)
    }

    @Test
    func `applied refusal leaves the switch file and leases unchanged and audits the reason`() async throws {
        let harness = try Harness(status: .disabled, expiresIn: nil, remaining: 90)
        defer { harness.remove() }
        let before = await harness.leases.leases(now: harness.clock.now())
        let result = try await harness.switchToTarget(
            overrideFloor: true,
            reason: "finish",
            allowInUse: true,
            scope: .machine)
        #expect(result.applied == false)
        #expect(result.refusal?.code.rawValue == "account-disabled")
        #expect(result.refusal?.code.exitCode == 1)
        #expect(result.refusal?.code.httpStatus == 422)
        #expect(result.refusal?.code.retryable == false)
        #expect(result.lease == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.marker.path))
        let after = await harness.leases.leases(now: harness.clock.now())
        #expect(after.map(\.leaseId) == before.map(\.leaseId))
        let records = await harness.audit.records
        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.result.rawValue == "account-disabled")
        #expect(record.applied == false)
        #expect(record.lease == nil)
        let audit = try AgentBarJSON.encoder().encode(records)
        let body = try AgentBarJSON.encoder().encode(result)
        let text = String(bytes: audit + body, encoding: .utf8) ?? ""
        #expect(!text.contains("sk-annotation-secret"))
        #expect(!text.contains("/Users/hidden"))
    }

    @Test
    func `a dry run refusal is not audited and writes no switch file`() async throws {
        let harness = try Harness(status: .disabled, expiresIn: nil, remaining: 90)
        defer { harness.remove() }
        let result = try await harness.service.switchAccount(
            SwitchRequest(agentId: ServiceFixture.id.rawValue, target: "codex-2", apply: false),
            current: key("codex-1"))
        #expect(result.applied == false)
        #expect(result.refusal?.code.rawValue == "account-disabled")
        #expect(await harness.audit.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.marker.path))
        #expect(await harness.leases.leases(now: harness.clock.now()).count == 1)
    }

    @Test
    func `a clock advanced while waiting for the switch lock refuses the expired target`() async throws {
        let harness = try Harness(status: nil, expiresIn: 60, remaining: 90, advanceOnLock: 120)
        defer { harness.remove() }
        let before = await harness.leases.leases(now: Fixtures.now)
        let result = try await harness.switchToTarget()
        #expect(result.applied == false)
        #expect(result.refusal?.code.rawValue == "account-expired")
        #expect(result.refusal?.code.exitCode == 1)
        #expect(result.refusal?.code.httpStatus == 422)
        #expect(result.refusal?.code.retryable == false)
        #expect(result.lease == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.marker.path))
        let after = await harness.leases.leases(now: harness.clock.now())
        #expect(after.map(\.leaseId) == before.map(\.leaseId))
        #expect(after.map(\.expiresAt) == before.map(\.expiresAt))
        let record = try #require(await harness.audit.records.first)
        #expect(await harness.audit.records.count == 1)
        #expect(record.result.rawValue == "account-expired")
        #expect(!record.applied)
        #expect(record.lease == nil)
        let text = try await String(bytes: AgentBarJSON.encoder().encode(harness.audit.records), encoding: .utf8) ?? ""
        #expect(!text.contains("sk-annotation-secret"))
        #expect(harness.clock.now() == Fixtures.now.addingTimeInterval(120))
    }

    @Test
    func `clearing the restriction restores switching and leaves the usage floor in force`() async throws {
        let harness = try Harness(status: .disabled, expiresIn: nil, remaining: 20)
        defer { harness.remove() }
        let blocked = try await harness.switchToTarget(overrideFloor: true, reason: "finish the step", allowInUse: true)
        #expect(blocked.refusal?.code.rawValue == "account-disabled")
        #expect(!FileManager.default.fileExists(atPath: harness.marker.path))
        var cleared = harness.config
        cleared.accounts[1].status = nil
        cleared.accounts[1].note = nil
        await harness.service.replaceConfig(AgentBarConfigLoader.Loaded(config: cleared, issues: []))
        let floored = try await harness.switchToTarget()
        #expect(floored.refusal?.code.rawValue == "at-floor")
        #expect(floored.applied == false)
        #expect(!FileManager.default.fileExists(atPath: harness.marker.path))
        #expect(await harness.leases.leases(now: harness.clock.now()).count == 1)
        let overridden = try await harness.switchToTarget(overrideFloor: true, reason: "finish the step")
        #expect(overridden.refusal == nil)
        #expect(overridden.applied)
        #expect(overridden.to == key("codex-2"))
        #expect(FileManager.default.fileExists(atPath: harness.marker.path))
    }

    private func outcome(
        _ block: Block,
        note: String? = nil,
        target: String = "codex-2") throws -> RecommendationOutcome
    {
        let current = try self.mapping("codex-1")
        let blocked = try self.mapping(target, status: block.status, expires: block.expires, note: note)
        let views = self.inventory([current, blocked], observations: [
            self.observation(current, remaining: 90),
            self.observation(blocked, remaining: 90),
        ])
        return Fixtures.policyEngine().recommend(PolicyInput(
            accounts: views, current: key("codex-1"), now: Fixtures.now))
    }

    private func refusal(_ result: Result<SwitchPlan, SwitchRefusal>) throws -> SwitchRefusal {
        guard case let .failure(refusal) = result else {
            Issue.record("Expected the switch to be refused")
            throw SwitchRefusal(code: .noRecommendation, detail: "Expected a refusal")
        }
        return refusal
    }

    private func mapping(
        _ account: String,
        status: AccountStatus? = nil,
        expires: String? = nil,
        note: String? = nil) throws -> AccountMapping
    {
        var mapping = try #require(Fixtures.standardConfig.accounts.first { $0.accountKey == key(account) })
        mapping.status = status
        mapping.expiresAt = try expires.map(AccountExpiry.init(parsing:))
        mapping.note = note
        return mapping
    }

    private func inventory(
        _ mappings: [AccountMapping],
        observations: [AccountUsageObservation]) -> [AccountUsageView]
    {
        AccountInventoryBuilder.build(mappings: mappings, observations: observations)
    }

    private func observation(_ mapping: AccountMapping, remaining: Double) -> AccountUsageObservation {
        let kind: QuotaWindowKind = mapping.provider == .grok ? .credits : .session
        return AccountUsageObservation(
            ref: mapping.ref,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [Fixtures.sample(kind, remaining)],
            dataConfidence: .exact,
            measuredAt: Fixtures.now,
            measuredBy: Fixtures.mini)
    }
}

private struct Harness: Sendable {
    let root: URL
    let marker: URL
    let config: AgentBarConfig
    let clock: ManualClock
    let leases: InMemoryLeaseStore
    let audit: InMemorySwitchAuditLog
    let service: AgentBarService

    init(
        status: AccountStatus?,
        expiresIn: TimeInterval?,
        remaining: Double,
        advanceOnLock: TimeInterval? = nil) throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-annotation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        self.marker = root.appendingPathComponent("switched")
        var config = Fixtures.standardConfig
        config.accounts[1].status = status
        if let expiresIn {
            config.accounts[1]
                .expiresAt = try AccountExpiry(parsing: Self.timestamp(Fixtures.now.addingTimeInterval(expiresIn)))
        }
        config.accounts[1].note = "sk-annotation-secret /Users/hidden/codex-home"
        self.config = config
        let clock = ManualClock()
        self.clock = clock
        let lease = Lease(
            leaseId: LeaseID(rawValue: "lse_000001")!,
            accountKey: key("codex-1"),
            machine: Fixtures.mini,
            agentId: ServiceFixture.id,
            scope: .agent,
            claimedAt: Fixtures.now.addingTimeInterval(-30),
            expiresAt: Fixtures.now.addingTimeInterval(600))
        let leases = InMemoryLeaseStore(leases: [lease])
        self.leases = leases
        let audit = InMemorySwitchAuditLog()
        self.audit = audit
        let lock: any SwitchLocking = if let advanceOnLock {
            AdvancingSwitchLock(clock: clock, seconds: advanceOnLock)
        } else {
            InMemorySwitchLock()
        }
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource([
                    Fixtures.observation("codex-1", windows: [Fixtures.sample(.session, 90)]),
                    Fixtures.observation("codex-2", windows: [Fixtures.sample(.session, remaining)]),
                ]),
                registry: InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: clock),
                claims: NoClaims(),
                switcher: MarkerSwitcher(marker: self.marker),
                clock: clock,
                locks: lock,
                leases: leases,
                audit: audit,
                liveAccounts: NoLiveAccounts(),
                inUse: NoInUseProcesses()))
    }

    func switchToTarget(
        overrideFloor: Bool = false,
        reason: String? = nil,
        allowInUse: Bool = false,
        scope: SwitchScope = .agent) async throws -> SwitchResult
    {
        try await self.service.switchAccount(
            SwitchRequest(
                agentId: ServiceFixture.id.rawValue,
                target: "codex-2",
                scope: scope,
                apply: true,
                overrideFloor: overrideFloor,
                reason: reason,
                allowInUse: allowInUse),
            current: key("codex-1"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.root)
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

private actor AdvancingSwitchLock: SwitchLocking {
    let clock: ManualClock
    let seconds: TimeInterval

    init(clock: ManualClock, seconds: TimeInterval) {
        self.clock = clock
        self.seconds = seconds
    }

    func withSwitchLock<T: Sendable>(
        timeout _: Duration,
        _ body: @Sendable () async throws(SwitchRefusal) -> T) async throws(SwitchRefusal) -> T
    {
        self.clock.advance(by: self.seconds)
        return try await body()
    }
}

private actor MarkerSwitcher: AccountSwitcher {
    let marker: URL

    init(marker: URL) {
        self.marker = marker
    }

    func perform(_: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        do {
            try Data("switched\n".utf8).write(to: self.marker, options: .withoutOverwriting)
            return SwitchOutcome()
        } catch {
            throw SwitchRefusal(code: .adapterFailed, detail: "Fixture could not record the switch")
        }
    }
}

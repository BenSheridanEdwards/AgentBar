import AgentBarKit
import Foundation
import Testing

struct SwitchPostCheckConcurrencyTests {
    @Test
    func `an old suspended observation cannot replace a newer machine switch check`() async throws {
        let old = Self.check()
        let store = InMemoryPostCheckStore(checks: [old])
        let audit = InMemorySwitchAuditLog()
        let pausedLive = PausedPostCheckLive(account: key("codex-1"))
        let firstService = Self.service(store: store, audit: audit, live: pausedLive)
        let firstRefresh = Task { try await firstService.usage() }
        await pausedLive.waitUntilSuspended()

        let laterService = Self.service(
            store: store, audit: audit, live: FixedPostCheckLive(account: key("codex-2")))
        let switched: SwitchResult
        do {
            switched = try await laterService.switchAccount(
                SwitchRequest(
                    agentId: ServiceFixture.id.rawValue, target: "codex-1", scope: .machine, apply: true),
                current: key("codex-2"))
        } catch {
            await pausedLive.release()
            _ = try await firstRefresh.value
            throw error
        }
        let beforeRelease = await store.load()
        await pausedLive.release()
        let firstResult = try await firstRefresh.value

        #expect(switched.applied)
        let newer = try #require(beforeRelease.first)
        #expect(newer.id != old.id)
        #expect(newer.expected == key("codex-1"))
        #expect(newer.previous == key("codex-2"))
        #expect(await store.load() == beforeRelease)
        #expect(firstResult.warnings == nil)
        let records = await audit.records
        #expect(records.count == 1)
        #expect(records.first?.action == .switch)
        #expect(records.first?.applied == true)
    }

    @Test
    func `two service refreshes report a changed post check only once`() async throws {
        let store = InMemoryPostCheckStore(checks: [Self.check()])
        let audit = InMemorySwitchAuditLog()
        let firstLive = PausedPostCheckLive(account: key("codex-1"))
        let secondLive = PausedPostCheckLive(account: key("codex-1"))
        let firstService = Self.service(store: store, audit: audit, live: firstLive)
        let secondService = Self.service(store: store, audit: audit, live: secondLive)
        let first = Task { try await firstService.usage() }
        await firstLive.waitUntilSuspended()
        let second = Task { try await secondService.usage() }
        await secondLive.waitUntilSuspended()
        await firstLive.release()
        let firstResult: UsageDocument
        do {
            firstResult = try await first.value
        } catch {
            await secondLive.release()
            _ = try await second.value
            throw error
        }
        await secondLive.release()
        let secondResult = try await second.value

        #expect(firstResult.warnings == [PolicyWarning("switch-reverted")])
        #expect(secondResult.warnings == [PolicyWarning("switch-reverted")])
        #expect(await audit.records.count == 1)
        #expect(await audit.records.first?.result == .reverted)
        let check = try #require(await store.load().first)
        #expect(check.lastWarning == PolicyWarning("switch-reverted"))
    }

    @Test
    func `confirming the expected live account clears the post check and reducer warning`() async throws {
        let pending = Self.check(lastWarning: PolicyWarning("switch-reverted"))
        let store = InMemoryPostCheckStore(checks: [pending])
        let audit = InMemorySwitchAuditLog()
        let service = Self.service(store: store, audit: audit, live: FixedPostCheckLive(account: pending.expected))
        let events = await service.switchEvents()
        var state = AccountSwitchState()
        state.apply(SwitchEvent(at: Fixtures.now, phase: .reverted, accountKey: pending.expected))
        #expect(state.revertedAccounts == [pending.expected])

        let result = try await service.usage()
        #expect(result.warnings == nil)
        #expect(await store.load().isEmpty)
        #expect(await audit.records.isEmpty)
        var iterator = events.makeAsyncIterator()
        let recovered = try #require(await iterator.next())
        #expect(recovered.phase == .applied)
        #expect(recovered.accountKey == pending.expected)
        #expect(recovered.result == nil)
        state.apply(recovered)
        #expect(state.revertedAccounts.isEmpty)
    }

    private static func check(lastWarning: PolicyWarning? = nil) -> PendingPostCheck {
        PendingPostCheck(
            id: "lse_000001",
            provider: .codex,
            expected: key("codex-2"),
            previous: key("codex-1"),
            dueAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(3600),
            lastWarning: lastWarning)
    }

    private static func service(
        store: InMemoryPostCheckStore,
        audit: InMemorySwitchAuditLog,
        live: any LiveAccountSource) -> AgentBarService
    {
        let observations = Fixtures.observations.map { observation in
            observation.ref == Fixtures.standardConfig.accounts[0].ref
                ? Fixtures.observation("codex-1", windows: [Fixtures.sample(.session, 80)]) : observation
        }
        let clock = ManualClock()
        let registry = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: .init(), clock: clock)
        return AgentBarService(
            config: Fixtures.standardConfig,
            dependencies: AgentBarServiceDependencies(
                usage: StubUsageSource(observations),
                registry: registry,
                switcher: RecordingSwitcher(),
                clock: clock,
                audit: audit,
                postChecks: store,
                liveAccounts: live,
                idGenerator: PostCheckLeaseIDGenerator()))
    }
}

private actor PausedPostCheckLive: LiveAccountSource {
    let account: AccountKey
    private var suspended: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    init(account: AccountKey) { self.account = account }

    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] {
        await withCheckedContinuation { continuation in
            self.suspended = continuation
            self.observer?.resume()
            self.observer = nil
        }
        return [.codex: self.account]
    }

    func waitUntilSuspended() async {
        guard self.suspended == nil else { return }
        await withCheckedContinuation { self.observer = $0 }
    }

    func release() {
        self.suspended?.resume()
        self.suspended = nil
    }
}

private struct FixedPostCheckLive: LiveAccountSource {
    let account: AccountKey

    func liveAccounts(mappings _: [AccountMapping]) async -> [AccountProvider: AccountKey] { [.codex: self.account] }
}

private struct PostCheckLeaseIDGenerator: LeaseIDGenerating {
    func next() -> LeaseID { LeaseID(rawValue: "lse_000002")! }
}

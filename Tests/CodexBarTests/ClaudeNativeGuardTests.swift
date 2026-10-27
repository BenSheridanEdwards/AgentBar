import AgentBarBridge
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeNativeGuardTests {
    @Test func `guard accepts fresh live native usage and rejects waiting stale or backed off measurements`() {
        let now = ClaudeNativeUsageServiceTests.now
        for mode in 0..<5 {
            let row = ProviderAccountUsageSnapshot(
                id: .init(source: "claude-swap", opaqueID: "2"),
                provider: .claude,
                displayLabel: "Claude (Gmail)",
                isActive: mode != 4,
                usesLastKnownUsage: mode == 2,
                usageRetryAt: mode == 3 ? now.addingTimeInterval(300) : nil,
                snapshot: ClaudeNativePresentationTests.usage(
                    email: "fixture@gmail.com",
                    now: now),
                error: nil,
                sourceLabel: "Claude Code",
                localLoginState: mode == 1 ? .signedInAwaitingRefresh : mode == 4 ?
                    .notSignedInHere : .signedIn)
            let outcome = CodexBarCLI.nativeClaudeGuardOutcome(row, window: .session, now: now)
            let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 10, failOpen: false)
            #expect(result.decision == (mode == 0 ? .ok : .unknown))
            #expect(result.exitCode == (mode == 0 ? 0 : 69))
        }
    }

    @Test func `guard rejects an aged measurement even if a caller marks it live`() {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-code", opaqueID: "live"),
            provider: .claude,
            displayLabel: "Claude",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now.addingTimeInterval(-601)),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let result = CodexBarCLI.evaluateGuard(
            outcome: CodexBarCLI.nativeClaudeGuardOutcome(row, window: .weekly, now: now),
            minimumRemainingPercent: 10,
            failOpen: false)
        #expect(result.decision == .unknown)
        #expect(result.exitCode == 69)
    }
}

extension ClaudeNativeGuardTests {
    @Test(arguments: [-301.0, -300, 599, 600])
    func `guard applies the shared freshness age bounds`(age: TimeInterval) {
        let now = ClaudeNativeUsageServiceTests.now
        let row = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-code", opaqueID: "live"),
            provider: .claude,
            displayLabel: "Claude",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(
                email: "fixture@gmail.com",
                now: now.addingTimeInterval(-age)),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let result = CodexBarCLI.evaluateGuard(
            outcome: CodexBarCLI.nativeClaudeGuardOutcome(row, window: .session, now: now),
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(result.exitCode == (age >= -300 && age < 600 ? 0 : 69))
    }

    struct Scenario: Sendable {
        let measuredAge: TimeInterval
        let resetAge: TimeInterval?
        let attemptAge: TimeInterval
        let expectedGETs: Int
        let expectedExit: Int32
    }

    @Test(arguments: [
        Scenario(measuredAge: 343, resetAge: 300, attemptAge: 344, expectedGETs: 1, expectedExit: 0),
        Scenario(measuredAge: 343, resetAge: nil, attemptAge: 344, expectedGETs: 0, expectedExit: 0),
        Scenario(measuredAge: 20, resetAge: 10, attemptAge: 30, expectedGETs: 0, expectedExit: 69),
        Scenario(measuredAge: 343, resetAge: 300, attemptAge: 31, expectedGETs: 0, expectedExit: 69),
    ])
    func `guard refresh respects resets and keeps successful and failed attempt throttles`(
        scenario: Scenario) async throws
    {
        let fixture = try ClaudeNativeGuardFixture(
            measuredAge: scenario.measuredAge, resetAge: scenario.resetAge, attemptAge: scenario.attemptAge)
        defer { fixture.clean() }
        let rows = await fixture.collector.refresh(probeSavedTokens: false)
        let outcome = await fixture.wait(account: rows.first(where: \.isActive))
        let result = CodexBarCLI.evaluateGuard(
            outcome: outcome,
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(fixture.requests.read().filter { $0 == "/api/oauth/usage" }.count == scenario.expectedGETs)
        #expect(fixture.requests.read().allSatisfy { ["/api/oauth/profile", "/api/oauth/usage"].contains($0) })
        #expect(result.exitCode == scenario.expectedExit)
        #expect(fixture.sleeps.read().isEmpty)
    }

    @Test func `guard joins an in flight app measurement after two seconds without HTTP`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        let rows = await fixture.collector.refresh(probeSavedTokens: false)
        let outcome = await fixture.wait(account: rows.first(where: \.isActive), publishAfter: 2)
        let result = CodexBarCLI.evaluateGuard(
            outcome: outcome,
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(result.exitCode == 0)
        #expect(result.remainingPercent == 75)
        #expect(fixture.sleeps.read() == [1, 1])
        #expect(fixture.requests.read().isEmpty)
    }

    @Test(arguments: [0, 0.5, 3.5, 20, 60])
    func `guard wait is bounded by its remaining timeout and twenty seconds`(remaining: TimeInterval) async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        let rows = await fixture.collector.refresh(probeSavedTokens: false)
        let start = fixture.clock.read()
        let outcome = await fixture.wait(account: rows.first(where: \.isActive), remaining: remaining)
        let result = CodexBarCLI.evaluateGuard(
            outcome: outcome,
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(result.exitCode == 69)
        #expect(result.unavailableReason == .fetchFailed)
        #expect(fixture.clock.read().timeIntervalSince(start) == max(0, min(remaining - 0.5, 20)))
        #expect(fixture.sleeps.read().allSatisfy { $0 <= 1 })
        #expect(fixture.requests.read().isEmpty)
    }

    @Test(arguments: ["backoff", "waiting login", "inactive", "expired timeout", "old attempt", "future attempt"])
    func `guard never waits without an eligible live reservation`(scenario: String) async throws {
        let fixture = try ClaudeNativeGuardFixture(
            attemptAge: scenario == "old attempt" ? 31 : scenario == "future attempt" ? -1 : 5)
        defer { fixture.clean() }
        let candidate = fixture.collector.cachedAccounts().first(where: \.isActive)
        let original = try #require(candidate)
        let row = ProviderAccountUsageSnapshot(
            id: original.id,
            provider: .claude,
            displayLabel: original.displayLabel,
            accountEmail: original.accountEmail,
            isActive: scenario != "inactive",
            usesLastKnownUsage: true,
            usageRetryAt: scenario == "backoff" ? fixture.clock.read().addingTimeInterval(60) : nil,
            snapshot: original.snapshot,
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: scenario == "waiting login" ? .signedInAwaitingRefresh : .signedIn)
        let outcome = await fixture.wait(account: row, remaining: scenario == "expired timeout" ? 0 : 60)
        let result = CodexBarCLI.evaluateGuard(
            outcome: outcome,
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(result.exitCode == 69)
        #expect(fixture.sleeps.read().isEmpty)
        #expect(fixture.requests.read().isEmpty)
    }
}

extension ClaudeNativeGuardTests {
    @Test func `own failed transport finishes its reservation and guard returns immediately`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 344, failTransport: true)
        defer { fixture.clean() }
        let start = fixture.clock.read()
        let refreshed = await fixture.collector.refreshWithReservation()
        #expect(refreshed.madeReservation)
        #expect(try fixture.store.load().nativeAttemptFinished?["fixture@gmail.com"] == start)
        let outcome = await fixture.wait(
            account: refreshed.accounts.first(where: \.isActive), madeReservation: refreshed.madeReservation)
        let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 25, failOpen: false)
        #expect(result.exitCode == 69)
        #expect(fixture.sleeps.read().isEmpty)
        #expect(fixture.clock.read() == start)
        #expect(fixture.requests.read().count == 1)
        #expect(fixture.credentials.read() == 1)
    }

    @Test func `own reservation never waits even when completion persistence is unavailable`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        _ = await fixture.wait(
            account: fixture.collector.cachedAccounts().first(where: \.isActive), madeReservation: true)
        #expect(fixture.sleeps.read().isEmpty)
    }

    @Test(arguments: [0.0, 2])
    func `guard stops when another attempt finishes without a measurement`(finishedAfter: TimeInterval) async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        if finishedAfter == 0 {
            try fixture.store.finishNativeUsage(
                email: "fixture@gmail.com",
                startedAt: fixture.clock.read().addingTimeInterval(-5),
                now: fixture.clock.read())
        }
        let outcome = await fixture.wait(
            account: fixture.collector.cachedAccounts().first(where: \.isActive), finishAfter: finishedAfter)
        let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 25, failOpen: false)
        #expect(result.exitCode == 69)
        #expect(fixture.sleeps.read().count == Int(finishedAfter))
        #expect(fixture.requests.read().isEmpty)
        #expect(fixture.credentials.read() == 0)
    }

    @Test func `guard fetch wiring polls only cached accounts before the deadline margin`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        let start = fixture.clock.read()
        let calls = ClaudeNativeFixtureBox<[Bool]>([])
        let reads = ClaudeNativeFixtureBox<[Date]>([])
        let outcome = await CodexBarCLI.guardFetchOutcome(
            window: .session,
            deadline: start.addingTimeInterval(4),
            storeRoot: fixture.root,
            accounts: { cached in
                calls.update { $0.append(cached) }
                if cached {
                    reads.update { $0.append(fixture.clock.read()) }
                    return .init(accounts: fixture.collector.cachedAccounts())
                }
                // Initial collection consumes part of the outer timeout.
                fixture.clock.update { $0 = $0.addingTimeInterval(1) }
                return await fixture.collector.refreshWithReservation()
            },
            now: { fixture.clock.read() },
            sleep: { interval in
                fixture.sleeps.update { $0.append(interval) }
                fixture.clock.update { $0 = $0.addingTimeInterval(interval) }
            })
        let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 25, failOpen: false)
        #expect(result.exitCode == 69)
        #expect(result.unavailableReason == .fetchFailed)
        #expect(calls.read() == [false, true, true, true])
        #expect(reads.read().allSatisfy { $0 < start.addingTimeInterval(3.5) })
        #expect(fixture.clock.read() == start.addingTimeInterval(3.5))
        #expect(fixture.requests.read().isEmpty)
        #expect(fixture.credentials.read() == 0)
    }

    @Test(arguments: [29.0, 30, 30.001])
    func `guard does not wait beyond the live attempt age limit`(age: TimeInterval) async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: age)
        defer { fixture.clean() }
        _ = await fixture.wait(account: fixture.collector.cachedAccounts().first(where: \.isActive))
        #expect(fixture.sleeps.read().reduce(0, +) == max(0, 30 - age))
    }

    @Test func `guard stops on a new measurement even when its requested window is unavailable`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        let start = fixture.clock.read()
        let outcome = await CodexBarCLI.guardFetchOutcome(
            window: .weekly,
            deadline: start.addingTimeInterval(60),
            storeRoot: fixture.root,
            accounts: { cached in
                if cached { return .init(accounts: fixture.collector.cachedAccounts()) }
                return await fixture.collector.refreshWithReservation()
            },
            now: { fixture.clock.read() },
            sleep: { interval in
                fixture.sleeps.update { $0.append(interval) }
                fixture.clock.update { $0 = $0.addingTimeInterval(interval) }
                if fixture.clock.read().timeIntervalSince(start) >= 2 {
                    try fixture.store.save(
                        email: "fixture@gmail.com",
                        usage: .init(
                            primary: .init(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                            secondary: nil,
                            updatedAt: fixture.clock.read()),
                        accountKey: "claude-2")
                }
            })
        let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 25, failOpen: false)
        #expect(result.exitCode == 69)
        #expect(fixture.sleeps.read() == [1, 1])
        #expect(fixture.requests.read().isEmpty)
        #expect(fixture.credentials.read() == 0)
    }

    @Test func `guard never returns a different email after a login switch during polling`() async throws {
        let fixture = try ClaudeNativeGuardFixture(attemptAge: 5)
        defer { fixture.clean() }
        let switched = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-code", opaqueID: "other"),
            provider: .claude,
            displayLabel: "Other",
            accountEmail: "other@gmail.com",
            isActive: true,
            snapshot: ClaudeNativePresentationTests.usage(email: "other@gmail.com", now: fixture.clock.read()),
            error: nil,
            sourceLabel: "Claude Code",
            localLoginState: .signedIn)
        let outcome = await CodexBarCLI.waitForNativeClaudeGuardOutcome(
            account: fixture.collector.cachedAccounts().first(where: \.isActive),
            window: .session,
            store: fixture.store,
            deadline: fixture.clock.read().addingTimeInterval(1.5),
            cachedAccounts: { [switched] },
            now: { fixture.clock.read() },
            sleep: { interval in fixture.clock.update { $0 = $0.addingTimeInterval(interval) } })
        let result = CodexBarCLI.evaluateGuard(outcome: outcome, minimumRemainingPercent: 25, failOpen: false)
        #expect(result.exitCode == 69)
    }
}

private struct ClaudeNativeGuardFixture: Sendable {
    let root: URL
    let store: ClaudeNativeUsageStore
    let clock: ClaudeNativeFixtureBox<Date>
    let requests = ClaudeNativeFixtureBox<[String]>([])
    let sleeps = ClaudeNativeFixtureBox<[TimeInterval]>([])
    let collector: ClaudeNativeAccountCollector
    let credentials = ClaudeNativeFixtureBox(0)

    init(
        measuredAge: TimeInterval = 343,
        resetAge: TimeInterval? = 300,
        attemptAge: TimeInterval,
        failTransport: Bool = false) throws
    {
        let now = ClaudeNativeUsageServiceTests.now
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClaudeNativeUsageStore(root: root)
        let clock = ClaudeNativeFixtureBox(now)
        let requests = self.requests
        let credentials = self.credentials
        self.root = root
        self.store = store
        self.clock = clock
        try store.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: now.addingTimeInterval(-attemptAge)))
        try store.save(
            email: "fixture@gmail.com",
            usage: UsageSnapshot(
                primary: .init(
                    usedPercent: 15,
                    windowMinutes: 300,
                    resetsAt: resetAge.map { now.addingTimeInterval(-$0) },
                    resetDescription: nil),
                secondary: nil,
                updatedAt: now.addingTimeInterval(-measuredAge),
                identity: .init(
                    providerID: .claude,
                    accountEmail: "fixture@gmail.com",
                    accountOrganization: nil,
                    loginMethod: nil)),
            accountKey: "claude-2")
        let service = ClaudeNativeUsageService()
        let base = ClaudeNativeUsageServiceTests.transport()
        let transport = ProviderHTTPTransportHandler { request in
            requests.update { $0.append(request.url!.path) }
            if failTransport { throw URLError(.cannotConnectToHost) }
            return try await base.data(for: request)
        }
        self.collector = ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: store,
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                await service.refresh(
                    environment: ["HOME": root.path],
                    reader: ClaudeNativeUsageServiceTests.reader,
                    credentialReader: {
                        credentials.update { $0 += 1 }
                        return ClaudeNativeUsageServiceTests.credential()
                    },
                    transport: transport,
                    backoffStore: nil,
                    now: { clock.read() })
            }, now: { clock.read() })
    }

    func wait(
        account: ProviderAccountUsageSnapshot?,
        remaining: TimeInterval = 60,
        publishAfter: TimeInterval? = nil,
        finishAfter: TimeInterval? = nil,
        madeReservation: Bool = false) async -> CodexBarCLI.GuardFetchOutcome
    {
        let start = self.clock.read()
        return await CodexBarCLI.waitForNativeClaudeGuardOutcome(
            account: account,
            madeReservation: madeReservation,
            window: .session,
            store: self.store,
            deadline: start.addingTimeInterval(remaining),
            cachedAccounts: { self.collector.cachedAccounts() },
            now: { self.clock.read() },
            sleep: { interval in
                self.sleeps.update { $0.append(interval) }
                self.clock.update { $0 = $0.addingTimeInterval(interval) }
                if let finishAfter, self.clock.read().timeIntervalSince(start) >= finishAfter {
                    let attempt = try #require(self.store.load().nativeAttempts?["fixture@gmail.com"])
                    try self.store.finishNativeUsage(
                        email: "fixture@gmail.com", startedAt: attempt, now: self.clock.read())
                }
                if let publishAfter, self.clock.read().timeIntervalSince(start) >= publishAfter {
                    try self.store.save(
                        email: "fixture@gmail.com",
                        usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: self.clock.read()),
                        accountKey: "claude-2")
                }
            })
    }

    func clean() { try? FileManager.default.removeItem(at: self.root) }
}

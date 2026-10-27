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

    @Test(arguments: ["reset", "fresh", "recent attempt", "failed attempt"])
    func `guard refresh respects resets and keeps successful and failed attempt throttles`(
        scenario: String) async throws
    {
        let fixture = try ClaudeNativeGuardFixture(
            measuredAge: scenario == "recent attempt" ? 20 : 343,
            resetAge: scenario == "fresh" ? nil : scenario == "recent attempt" ? 10 : 300,
            attemptAge: scenario == "recent attempt" ? 30 : scenario == "failed attempt" ? 31 : 344)
        defer { fixture.clean() }
        let rows = await fixture.collector.refresh(probeSavedTokens: false)
        let outcome = await fixture.wait(account: rows.first(where: \.isActive))
        let result = CodexBarCLI.evaluateGuard(
            outcome: outcome,
            minimumRemainingPercent: 25,
            failOpen: false)
        #expect(fixture.requests.read().filter { $0 == "/api/oauth/usage" }.count == (scenario == "reset" ? 1 : 0))
        #expect(fixture.requests.read().allSatisfy { ["/api/oauth/profile", "/api/oauth/usage"].contains($0) })
        #expect(result.exitCode == (scenario == "reset" || scenario == "fresh" ? 0 : 69))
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

    @Test(arguments: [3.5, 20, 60])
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
        #expect(fixture.clock.read().timeIntervalSince(start) == min(remaining, 20))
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

private struct ClaudeNativeGuardFixture: Sendable {
    let root: URL
    let store: ClaudeNativeUsageStore
    let clock: ClaudeNativeFixtureBox<Date>
    let requests = ClaudeNativeFixtureBox<[String]>([])
    let sleeps = ClaudeNativeFixtureBox<[TimeInterval]>([])
    let collector: ClaudeNativeAccountCollector

    init(measuredAge: TimeInterval = 343, resetAge: TimeInterval? = 300, attemptAge: TimeInterval) throws {
        let now = ClaudeNativeUsageServiceTests.now
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClaudeNativeUsageStore(root: root)
        let clock = ClaudeNativeFixtureBox(now)
        let requests = self.requests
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
                    credentialReader: { ClaudeNativeUsageServiceTests.credential() },
                    transport: transport,
                    backoffStore: nil,
                    now: { clock.read() })
            }, now: { clock.read() })
    }

    func wait(
        account: ProviderAccountUsageSnapshot?,
        remaining: TimeInterval = 60,
        publishAfter: TimeInterval? = nil) async -> CodexBarCLI.GuardFetchOutcome
    {
        let start = self.clock.read()
        return await CodexBarCLI.waitForNativeClaudeGuardOutcome(
            account: account,
            window: .session,
            store: self.store,
            deadline: start.addingTimeInterval(remaining),
            cachedAccounts: { self.collector.cachedAccounts() },
            now: { self.clock.read() },
            sleep: { interval in
                self.sleeps.update { $0.append(interval) }
                self.clock.update { $0 = $0.addingTimeInterval(interval) }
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

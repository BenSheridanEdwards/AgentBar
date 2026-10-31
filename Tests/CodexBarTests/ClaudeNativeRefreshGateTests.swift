import AgentBarBridge
import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRefreshGateTests {
    private func collector(
        root: URL,
        clock: ClaudeNativeFixtureBox<Date>,
        calls: ClaudeNativeFixtureBox<Int>) -> ClaudeNativeAccountCollector
    {
        ClaudeNativeAccountCollector(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: ClaudeNativeUsageServiceTests.reader,
            refresh: {
                calls.update { $0 += 1 }
                return .init(
                    identity: .init(email: "fixture@gmail.com"),
                    state: .signedIn,
                    usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: clock.read()),
                    attested: true)
            }, now: { clock.read() })
    }

    @Test func `fresh app usage is reused by new CLI collectors without credentials or HTTP`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let clock = ClaudeNativeFixtureBox(now.addingTimeInterval(30))
        let calls = ClaudeNativeFixtureBox(0)
        let store = ClaudeNativeUsageStore(root: root)
        try store.bind(accountKey: "claude-2", binding: .init(email: "fixture@gmail.com", source: "claude-swap:2"))
        try store.save(
            email: "fixture@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "fixture@gmail.com", now: now),
            accountKey: "claude-2")
        for _ in 0..<3 {
            let rows = await self.collector(root: root, clock: clock, calls: calls).refresh(probeSavedTokens: false)
            let live = try #require(rows.first { $0.isActive })
            #expect(live.snapshot?.updatedAt == now)
            #expect(!live.usesLastKnownUsage)
        }
        #expect(calls.read() == 0)
    }

    @Test func `manual only discovery stays offline and manual refresh obeys the shared minimum`() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = ClaudeNativeFixtureBox(ClaudeNativeUsageServiceTests.now)
        let calls = ClaudeNativeFixtureBox(0)
        for manual in [false, true, true] {
            _ = await self.collector(root: root, clock: clock, calls: calls)
                .refresh(manual: manual, refreshInterval: nil)
        }
        #expect(calls.read() == 1)
        clock.update { $0 = $0.addingTimeInterval(59) }
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(manual: true, refreshInterval: nil)
        #expect(calls.read() == 1)
        clock.update { $0 = $0.addingTimeInterval(1) }
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(manual: true, refreshInterval: nil)
        #expect(calls.read() == 2)
    }

    @Test func `configured cadence survives collectors and manual bypass cannot defeat Retry After`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let clock = ClaudeNativeFixtureBox(now)
        let calls = ClaudeNativeFixtureBox(0)
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(refreshInterval: 900)
        clock.update { $0 = now.addingTimeInterval(600) }
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(refreshInterval: 900)
        #expect(calls.read() == 1)
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(manual: true, refreshInterval: 900)
        #expect(calls.read() == 2)
        try ClaudeUsageBackoffStore(root: root).record(
            accountID: "email:fixture@gmail.com", retryAt: now.addingTimeInterval(1800), now: clock.read())
        clock.update { $0 = now.addingTimeInterval(1500) }
        let rows = await self.collector(root: root, clock: clock, calls: calls).refresh(manual: true)
        #expect(calls.read() == 2)
        #expect(rows.first { $0.isActive }?.usageRetryAt == now.addingTimeInterval(1800))
    }

    @Test func `a measurement for a different live email cannot suppress refresh`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        try ClaudeNativeUsageStore(root: root).save(
            email: "other@gmail.com",
            usage: ClaudeNativePresentationTests.usage(email: "other@gmail.com", now: now),
            accountKey: "claude-2")
        let calls = ClaudeNativeFixtureBox(0)
        _ = await self.collector(root: root, clock: .init(now), calls: calls).refresh(probeSavedTokens: false)
        #expect(calls.read() == 1)
    }

    @Test(arguments: [ClaudeNativeReadError.denied, .timedOut])
    func `background Keychain denial cooldown survives reader recreation and only manual refresh retries`(
        failure: ClaudeNativeReadError) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let calls = ClaudeNativeFixtureBox(0)
        for manual in [false, false, true, false] {
            let reader = ClaudeNativeKeychainReader(runner: { _ in
                calls.update { $0 += 1 }
                throw failure
            }, cooldownStore: .init(root: root))
            #expect(throws: failure) { try reader.read(username: "fixture", disabled: false, manual: manual, now: now) }
        }
        #expect(calls.read() == 2)
    }

    @Test func `credential loader reads Keychain first and falls back to only the scoped file`() throws {
        for keychainSucceeds in [false, true] {
            let order = ClaudeNativeFixtureBox<[String]>([])
            let data = ClaudeNativeUsageServiceTests.credential()
            let loader = ClaudeNativeCredentialLoader(keychainReader: {
                order.update { $0.append("keychain") }
                if !keychainSucceeds { throw ClaudeNativeReadError.denied }
                return data
            }, readFile: { url in
                order.update { $0.append(url.path) }
                return data
            })
            #expect(try loader.read(
                environment: ["HOME": "/fixture", "CLAUDE_SECURESTORAGE_CONFIG_DIR": "/fixture/secure"],
                keychainDisabled: false) == data)
            #expect(order.read() == (keychainSucceeds ? ["keychain"] : [
                "keychain",
                "/fixture/secure/.credentials.json",
            ]))
        }
    }

    @Test func `default saved token transport refuses tests before calling any HTTP implementation`() async throws {
        let calls = ClaudeNativeFixtureBox(0)
        let transport = ClaudeTokenFileUsageService
            .defaultTransport(underlying: ProviderHTTPTransportHandler { request in
                calls.update { $0 += 1 }
                return (
                    Data(),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        await #expect(throws: ClaudeNativeReadError.disabled) {
            _ = try await transport
                .data(for: URLRequest(url: #require(URL(string: "https://provider.invalid/fixture"))))
        }
        #expect(calls.read() == 0)
    }
}

extension ClaudeNativeRefreshGateTests {
    @Test func `concurrent reservations survive failed HTTP and enforce sixty seconds across stores`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let allowed = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try ClaudeNativeUsageStore(root: root).reserveNativeUsage(
                        email: "fixture@gmail.com", manual: true, refreshInterval: 1, now: now)
                }
            }
            var count = 0
            for try await reserved in group where reserved {
                count += 1
            }
            return count
        }
        #expect(allowed == 1)
        // Nothing finishes/saves usage: failed requests must still consume the reservation.
        #expect(try !ClaudeNativeUsageStore(root: root).reserveNativeUsage(
            email: "FIXTURE@gmail.com", manual: true, refreshInterval: 1, now: now.addingTimeInterval(59)))
        #expect(try ClaudeNativeUsageStore(root: root).reserveNativeUsage(
            email: "fixture@gmail.com", manual: true, refreshInterval: 1, now: now.addingTimeInterval(60)))
    }

    @Test func `failed native reservation storage cannot call credentials or HTTP`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("blocked".utf8).write(to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = ClaudeNativeFixtureBox(0)
        _ = await self.collector(root: root, clock: .init(ClaudeNativeUsageServiceTests.now), calls: calls).refresh()
        #expect(calls.read() == 0)
    }

    @Test func `default service with a valid saved token stays offline in test context`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let result = await ClaudeTokenFileUsageService(store: .init(root: fixture.root.appendingPathComponent("state")))
            .refresh(accountKey: "fixture", fileURL: fixture.token, now: ClaudeNativeUsageServiceTests.now)
        #expect(result.issue == .usageUnavailable)
        #expect(result.usage == nil)
    }
}

extension ClaudeNativeRefreshGateTests {
    @Test(arguments: [59.0, 59.999, 60, 60.001])
    func `reset invalidation keeps the sixty second floor measured from the successful attempt`(
        elapsed: TimeInterval) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let store = ClaudeNativeUsageStore(root: root)
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: now.addingTimeInterval(-elapsed)))
        try store.save(
            email: "fixture@gmail.com",
            usage: UsageSnapshot(
                primary: .init(
                    usedPercent: 15,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(-5),
                    resetDescription: nil),
                secondary: nil,
                updatedAt: now.addingTimeInterval(-10)),
            accountKey: nil)
        #expect(try !store.reserveNativeUsage(email: "fixture@gmail.com", manual: true, refreshInterval: 600, now: now))
        let allowed = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try ClaudeNativeUsageStore(root: root).reserveNativeUsage(
                        email: "FIXTURE@gmail.com", manual: false, refreshInterval: 600, now: now)
                }
            }
            var count = 0
            for try await reserved in group where reserved {
                count += 1
            }
            return count
        }
        #expect(allowed == (elapsed >= 60 ? 1 : 0))
    }
}

extension ClaudeNativeRefreshGateTests {
    @Test(arguments: [false, true], [119.999, 120, 120.001])
    func `transient and abandoned attempts permit one retry at exactly two minutes across stores`(
        finished: Bool, age: TimeInterval) async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeNativeUsageStore(root: root)
        let attempt = ClaudeNativeUsageServiceTests.now
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com",
            manual: false,
            refreshInterval: 600,
            now: attempt))
        if finished {
            try store.finishNativeUsage(
                email: "FIXTURE@gmail.com",
                startedAt: attempt,
                retryable: true,
                now: attempt.addingTimeInterval(1))
        }
        let allowed = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try ClaudeNativeUsageStore(root: root).reserveNativeUsage(
                        email: "FIXTURE@gmail.com",
                        manual: false,
                        refreshInterval: 600,
                        now: attempt.addingTimeInterval(age))
                }
            }
            var count = 0
            for try await reserved in group where reserved {
                count += 1
            }
            return count
        }
        #expect(allowed == (age >= 120 ? 1 : 0))
    }

    @Test func `completion records success and cannot finish a newer reservation`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let store = ClaudeNativeUsageStore(root: root)
        let calls = ClaudeNativeFixtureBox(0)
        _ = await self.collector(root: root, clock: .init(now), calls: calls).refresh(probeSavedTokens: false)
        #expect(try store.load().nativeAttemptFinished?["fixture@gmail.com"] == now)
        let next = now.addingTimeInterval(600)
        #expect(try store.reserveNativeUsage(
            email: "fixture@gmail.com",
            manual: false,
            refreshInterval: 600,
            now: next))
        try store.finishNativeUsage(email: "fixture@gmail.com", startedAt: now, now: next.addingTimeInterval(1))
        #expect(try store.load().nativeAttemptFinished?["fixture@gmail.com"] == now)
    }

    @Test func `Retry After precedes even an eligible failed attempt retry`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ClaudeNativeUsageServiceTests.now
        let store = ClaudeNativeUsageStore(root: root)
        #expect(try store.reserveNativeUsage(email: "fixture@gmail.com", manual: false, refreshInterval: 600, now: now))
        try store.finishNativeUsage(
            email: "fixture@gmail.com", startedAt: now, retryable: true, now: now.addingTimeInterval(1))
        let retryAt = now.addingTimeInterval(121)
        try ClaudeUsageBackoffStore(root: root).record(accountID: "email:fixture@gmail.com", retryAt: retryAt, now: now)
        let clock = ClaudeNativeFixtureBox(now.addingTimeInterval(120))
        let calls = ClaudeNativeFixtureBox(0)
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(probeSavedTokens: false)
        #expect(calls.read() == 0)
        #expect(try store.load().nativeAttempts?["fixture@gmail.com"] == now)
        clock.update { $0 = retryAt }
        _ = await self.collector(root: root, clock: clock, calls: calls).refresh(probeSavedTokens: false)
        #expect(calls.read() == 1)
    }
}

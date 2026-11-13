import AgentBarBridge
import Foundation
import Testing
@testable import AgentBarKit
@testable import CodexBarCore

struct ClaudeTokenFileUsageTests {
    static let now = ClaudeNativeUsageServiceTests.now
    static let headers = [
        "anthropic-ratelimit-unified-status": "allowed_warning",
        "anthropic-ratelimit-unified-5h-status": "allowed",
        "anthropic-ratelimit-unified-5h-utilization": "0.05",
        "anthropic-ratelimit-unified-5h-reset": "1900003600",
        "anthropic-ratelimit-unified-7d-status": "allowed_warning",
        "anthropic-ratelimit-unified-7d-utilization": "0.94",
        "anthropic-ratelimit-unified-7d-reset": "1900007200",
    ]

    @Test func `one tiny POST maps unified windows ignores response body and persists no secret`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let calls = ClaudeNativeFixtureBox(0)
        let transport = ProviderHTTPTransportHandler { request in
            calls.update { $0 += 1 }
            #expect(request.httpMethod == "POST")
            #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
            let authorizationMatches = request.value(forHTTPHeaderField: "Authorization") ==
                "Bearer " + ClaudeTokenFileReaderTests.sentinel
            #expect(authorizationMatches)
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("claude-cli/") == true)
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasSuffix(" (external, cli)") == true)
            let bodyData = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(body["model"] as? String == "fixture-model")
            #expect(body["max_tokens"] as? Int == 1)
            #expect(body["system"] as? String == "You are Claude Code, Anthropic's official CLI for Claude.")
            return (Data(ClaudeTokenFileReaderTests.sentinel.utf8), HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: Self.headers)!)
        }
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let result = await ClaudeTokenFileUsageService(
            store: store,
            transport: transport).refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            model: "fixture-model",
            now: Self.now)
        #expect(calls.read() == 1)
        #expect(result.usage?.primary?.usedPercent == 5)
        #expect(result.usage?.secondary?.usedPercent == 94)
        #expect(result.usage?.primary?.resetsAt == Self.now.addingTimeInterval(3600))
        #expect(result.usage?.secondary?.resetsAt == Self.now.addingTimeInterval(7200))
        #expect(result.usage?.updatedAt == Self.now)
        #expect(result.status == "allowed_warning")
        #expect(result.hasCredential)
        let exposesSecret = String(reflecting: result).contains(ClaudeTokenFileReaderTests.sentinel)
        #expect(!exposesSecret)
        try Self.assertNoPersistedSecret(root: store.fileURL.deletingLastPathComponent())
    }

    @Test func `app and CLI share the ten minute gate and manual minimum`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let calls = ClaudeNativeFixtureBox(0)
        let transport = Self.transport(calls: calls)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let app = ClaudeTokenFileUsageService(
            store: store,
            transport: transport)
        let cli = ClaudeTokenFileUsageService(
            store: store,
            transport: transport)
        _ = await app.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now)
        _ = cli.cached(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now.addingTimeInterval(1000))
        _ = await cli.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now.addingTimeInterval(599))
        #expect(calls.read() == 1)
        _ = await cli.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            manual: true,
            now: Self.now.addingTimeInterval(60))
        #expect(calls.read() == 1)
        _ = await app.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            manual: true,
            now: Self.now.addingTimeInterval(61))
        #expect(calls.read() == 2)
        _ = await cli.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now.addingTimeInterval(662))
        #expect(calls.read() == 3)
        let cached = cli.cached(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now.addingTimeInterval(663))
        #expect(cached.usage?.updatedAt == Self.now.addingTimeInterval(662))
    }

    @Test(arguments: [401, 403, 200])
    func `rejection and missing headers use fixed neutral messages and never response bodies`(
        _ status: Int) async throws
    {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let transport = ProviderHTTPTransportHandler { request in
            (Data(ClaudeTokenFileReaderTests.sentinel.utf8), HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: [:])!)
        }
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let result = await ClaudeTokenFileUsageService(
            store: store,
            transport: transport).refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now)
        #expect(result.usage == nil)
        #expect(result.issue == (status == 200 ? .usageUnavailable : .rejected))
        let exposesSecret = String(reflecting: result).contains(ClaudeTokenFileReaderTests.sentinel)
        #expect(!exposesSecret)
        let issue = try #require(result.issue)
        #expect(!issue.message.contains("Re-login"))
        try Self.assertNoPersistedSecret(root: store.fileURL.deletingLastPathComponent())
    }

    @Test(arguments: ["900", "Sun, 17 Mar 2030 18:01:40 GMT"])
    func `429 preserves measured headers and shared persistent backoff even for manual retry`(
        _ retry: String) async throws
    {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let calls = ClaudeNativeFixtureBox(0)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let headers = Self.headers.merging(["Retry-After": retry]) { _, new in new }
        let transport = Self.transport(
            calls: calls,
            status: 429,
            headers: headers)
        let service = ClaudeTokenFileUsageService(
            store: store,
            transport: transport)
        let result = await service.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now)
        #expect(result.usage?.secondary?.usedPercent == 94)
        #expect(result.retryAt != nil)
        #expect(try ClaudeUsageBackoffStore(root: store.fileURL.deletingLastPathComponent())
            .latestRetryAt(now: Self.now) == result.retryAt)
        let other = ClaudeTokenFileUsageService(
            store: store,
            transport: transport)
        _ = await other.refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            manual: true,
            now: Self.now.addingTimeInterval(61))
        let alternate = fixture.root.appendingPathComponent("alternate.token")
        try Data(ClaudeTokenFileReaderTests.sentinel.utf8).write(to: alternate)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: alternate.path)
        _ = await other.refresh(
            accountKey: "claude-2",
            fileURL: alternate,
            manual: true,
            now: Self.now.addingTimeInterval(61))
        #expect(calls.read() == 1)
        try Self.assertNoPersistedSecret(root: store.fileURL.deletingLastPathComponent())
    }

    static func transport(
        calls: ClaudeNativeFixtureBox<Int>,
        status: Int = 200,
        headers: [String: String] = Self.headers)
        -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            calls.update { $0 += 1 }
            return (Data(), HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: headers)!)
        }
    }

    static func assertNoPersistedSecret(root: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil)
        for file in files {
            let bytes = try Data(contentsOf: file)
            let containsSecret = (String(
                bytes: bytes,
                encoding: .utf8)?.contains(ClaudeTokenFileReaderTests.sentinel) ?? false)
            #expect(!containsSecret)
        }
    }
}

extension ClaudeTokenFileUsageTests {
    @Test func `overlapping collectors reserve one probe and failed storage cannot bypass the gate`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let calls = ClaudeNativeFixtureBox(0)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let transport = Self.transport(calls: calls)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    _ = await ClaudeTokenFileUsageService(
                        store: store,
                        transport: transport).refresh(
                        accountKey: "claude-2",
                        fileURL: fixture.token,
                        now: Self.now)
                }
            }
        }
        #expect(calls.read() == 1)
        let blockedStore = ClaudeNativeUsageStore(root: fixture.token)
        _ = await ClaudeTokenFileUsageService(
            store: blockedStore,
            transport: transport).refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            now: Self.now)
        #expect(calls.read() == 1)
        let tokenUnchanged = try Data(contentsOf: fixture.token) ==
            Data((" \n" + ClaudeTokenFileReaderTests.sentinel + "\n").utf8)
        #expect(tokenUnchanged)
    }
}

extension ClaudeTokenFileUsageTests {
    @Test func `measurement and retry after use response time while the reservation retains start time`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let clock = ClaudeNativeFixtureBox(Self.now)
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let transport = ProviderHTTPTransportHandler { request in
            clock.update { $0 = Self.now.addingTimeInterval(120) }
            let headers = Self.headers.merging(["Retry-After": "900"]) { _, new in new }
            return (Data(), HTTPURLResponse(
                url: request.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: headers)!)
        }
        let result = await ClaudeTokenFileUsageService(
            store: store,
            transport: transport).refresh(
            accountKey: "claude-2",
            fileURL: fixture.token,
            clock: { clock.read() })
        #expect(result.usage?.updatedAt == Self.now.addingTimeInterval(120))
        #expect(result.retryAt == Self.now.addingTimeInterval(1020))
        #expect(try store.load().tokenFiles?["claude-2"]?.lastProbeAt == Self.now)
    }
}

extension ClaudeTokenFileUsageTests {
    @Test func `partial unified headers never manufacture a complete measurement`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        for (index, missing) in Self.headers.keys.sorted().enumerated() {
            var headers = Self.headers
            headers[missing] = nil
            let calls = ClaudeNativeFixtureBox(0)
            let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state-\(index)"))
            let result = await ClaudeTokenFileUsageService(
                store: store,
                transport: Self.transport(calls: calls, headers: headers)).refresh(
                accountKey: "claude-2",
                fileURL: fixture.token,
                now: Self.now)
            #expect(result.usage == nil)
            #expect(result.issue == .usageUnavailable)
            #expect(result.hasCredential)
            try Self.assertNoPersistedSecret(root: store.fileURL.deletingLastPathComponent())
        }
    }
}

extension ClaudeTokenFileUsageTests {
    @Test(arguments: ["allowed", "allowed_warning"])
    func `weekly only response replaces session measurement`(_ status: String) async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let calls = ClaudeNativeFixtureBox(0)
        _ = await ClaudeTokenFileUsageService(
            store: store,
            transport: Self.transport(calls: calls)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: Self.now)
        var headers = Self.headers.filter { !$0.key.contains("-5h-") }
        headers["anthropic-ratelimit-unified-status"] = status
        headers["anthropic-ratelimit-unified-7d-status"] = status
        headers["anthropic-ratelimit-unified-representative-claim"] = "seven_day"
        let result = await ClaudeTokenFileUsageService(
            store: store,
            transport: Self.transport(calls: calls, headers: headers)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: Self.now.addingTimeInterval(601))
        #expect(try store.load().tokenFiles?["claude-2"]?.usage?.primary == nil)
        #expect(result.issue == nil)
        #expect(result.usage?.primary == nil)
        #expect(result.usage?.secondary?.usedPercent == 94)
        #expect(result.usage?.updatedAt == Self.now.addingTimeInterval(601))
    }
}

extension ClaudeTokenFileUsageTests {
    @Test(arguments: [
        "missing-status",
        "missing-utilization",
        "missing-reset",
        "bad-utilization",
        "bad-reset",
        "partial-session",
        "weekly-only-overall-rejected",
        "warning",
        "missing-overall",
        "empty",
    ])
    func `invalid weekly responses retain original measurement age`(_ variant: String) async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let calls = ClaudeNativeFixtureBox(0)
        _ = await ClaudeTokenFileUsageService(
            store: store, transport: Self.transport(calls: calls)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: Self.now)
        var headers = Self.headers.filter { !$0.key.contains("-5h-") }
        headers["anthropic-ratelimit-unified-status"] = "allowed"
        headers["anthropic-ratelimit-unified-7d-status"] = "allowed"
        headers["anthropic-ratelimit-unified-representative-claim"] = "seven_day"
        switch variant {
        case "missing-status": headers["anthropic-ratelimit-unified-7d-status"] = nil
        case "missing-utilization": headers["anthropic-ratelimit-unified-7d-utilization"] = nil
        case "missing-reset": headers["anthropic-ratelimit-unified-7d-reset"] = nil
        case "bad-utilization": headers["anthropic-ratelimit-unified-7d-utilization"] = "NaN"
        case "bad-reset": headers["anthropic-ratelimit-unified-7d-reset"] = "bad"
        case "partial-session": headers["anthropic-ratelimit-unified-5h-status"] = "allowed"
        case "weekly-only-overall-rejected": headers["anthropic-ratelimit-unified-status"] = "rejected"
        case "warning": headers["anthropic-ratelimit-unified-status"] = "allowed_warning"
        case "missing-overall": headers["anthropic-ratelimit-unified-status"] = nil
        default: headers = [:]
        }
        let service = ClaudeTokenFileUsageService(
            store: store, transport: Self.transport(calls: calls, headers: headers))
        let result = await service.refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: Self.now.addingTimeInterval(7200))
        #expect(result.issue == .usageUnavailable)
        #expect(result.usage?.updatedAt == Self.now)
        #expect(try store.load().tokenFiles?["claude-2"]?.usage?.updatedAt == Self.now)
    }
}

extension ClaudeTokenFileUsageTests {
    @Test func `rejected complete headers replace stored measurement`() async throws {
        let fixture = try ClaudeTokenFileFixture()
        defer { fixture.clean() }
        let store = ClaudeNativeUsageStore(root: fixture.root.appendingPathComponent("state"))
        let calls = ClaudeNativeFixtureBox(0)
        _ = await ClaudeTokenFileUsageService(
            store: store, transport: Self.transport(calls: calls)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, now: Self.now)
        var headers = Self.headers
        headers["anthropic-ratelimit-unified-status"] = "rejected"
        headers["anthropic-ratelimit-unified-7d-utilization"] = "1.0"
        headers["Retry-After"] = "900"
        let now = Self.now.addingTimeInterval(61)
        let result = await ClaudeTokenFileUsageService(
            store: store, transport: Self.transport(calls: calls, status: 429, headers: headers)).refresh(
            accountKey: "claude-2", fileURL: fixture.token, manual: true, now: now)
        #expect(result.retryAt != nil)
        let usage = try #require(store.load().tokenFiles?["claude-2"]?.usage)
        #expect(usage.updatedAt == now)
        #expect(usage.secondary?.usedPercent == 100)
        var mapping = ClaudeNativeAccountBindingTests.mappings[1]
        mapping.email = "fixture@gmail.com"
        mapping.tokenFile = fixture.token.path
        let collector = ClaudeNativeAccountCollector(
            mappings: [mapping],
            environment: ["HOME": fixture.root.path],
            store: store,
            reader: ClaudeNativeUsageServiceTests.reader,
            now: { now })
        let observation = try #require(collector.cachedAccounts().first.flatMap { AccountObservationMapper.map($0) })
        let inventory = AccountInventoryBuilder.build(mappings: [mapping], observations: [observation])
        let evaluation = AccountPolicyEngine(policy: .default).evaluate(.init(
            role: .reviewer, accounts: inventory, now: now))
        #expect(evaluation.accounts.first?.allowedNow == false)
        #expect(evaluation.accounts.first?.reason == .exhausted || evaluation.accounts.first?.reason == .atFloor)
    }
}

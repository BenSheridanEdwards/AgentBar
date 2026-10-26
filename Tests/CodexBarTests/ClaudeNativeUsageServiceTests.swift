import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeUsageServiceTests {
    static let now = Date(timeIntervalSince1970: 1_900_000_000)
    static let reader = ClaudeNativeLoginReader { _ in
        Data(#"{"oauthAccount":{"emailAddress":"fixture@gmail.com"}}"#.utf8)
    }

    static func credential(expires: Double = 1_900_003_600_000, token: String = "fixture-access") -> Data {
        Data("""
        {"claudeAiOauth":{"accessToken":"\(token)","expiresAt":\(expires),
        "refreshToken":"must-never-be-used"}}
        """.utf8)
    }

    static func transport(email: String = "fixture@gmail.com", status: Int = 200) -> ProviderHTTPTransportHandler {
        ProviderHTTPTransportHandler { request in
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.url?.host == "api.anthropic.com")
            #expect(["/api/oauth/profile", "/api/oauth/usage"].contains(request.url?.path ?? ""))
            let profile = request.url?.path == "/api/oauth/profile"
            let data = profile ? Data("{\"email\":\"\(email)\"}".utf8)
                : Data(#"{"five_hour":{"utilization":25},"seven_day":{"utilization":40}}"#.utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func `unexpired credential fetches attested usage using only GET requests`() async {
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { Self.credential() },
            transport: Self.transport(),
            backoffStore: nil,
            now: { Self.now })
        #expect(result.state == .signedIn)
        #expect(result.attested)
        #expect(result.identity?.email == "fixture@gmail.com")
        #expect(result.usage?.primary?.usedPercent == 25)
        #expect(result.usage?.updatedAt == Self.now)
    }

    @Test func `profile mismatch never publishes usage`() async {
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { Self.credential() },
            transport: Self.transport(email: "other@example.com"),
            backoffStore: nil,
            now: { Self.now })
        #expect(result.state == .unavailable)
        #expect(result.issue == .changing)
        #expect(!result.attested)
        #expect(result.usage == nil)
    }

    @Test func `expired and missing expiry cause zero HTTP requests`() async {
        for credential in [Self.credential(expires: 1000), Data(#"{"claudeAiOauth":{"accessToken":"fixture"}}"#.utf8)] {
            let result = await ClaudeNativeUsageService().refresh(
                environment: ["HOME": "/fixture"],
                reader: Self.reader,
                credentialReader: { credential },
                transport: ProviderHTTPTransportHandler { _ in
                    Issue
                        .record(
                            "Expired credentials must not send any HTTP request")
                    throw URLError(.badServerResponse)
                },
                backoffStore: nil,
                now: { Self.now })
            #expect(result.state == .signedInAwaitingRefresh)
            #expect(result.identity?.email == "fixture@gmail.com")
        }
    }

    @Test func `401 waits for Claude Code without invoking refresh`() async {
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { Self.credential() },
            transport: Self.transport(status: 401),
            backoffStore: nil,
            now: { Self.now })
        #expect(result.state == .signedInAwaitingRefresh)
        #expect(result.usage == nil)
    }

    @Test func `credential read failure retains signed in identity without HTTP`() async {
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { throw ClaudeNativeReadError.denied },
            transport: ProviderHTTPTransportHandler { _ in
                Issue.record("Denied credentials must not send HTTP")
                throw URLError(.badServerResponse)
            },
            backoffStore: nil,
            now: { Self.now })
        #expect(result.identity?.email == "fixture@gmail.com")
        #expect(result.state == .signedIn)
        #expect(result.issue == .denied)
    }
}

final class ClaudeNativeFixtureBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func read() -> Value { self.lock.withLock { self.value } }
    func update<Result>(_ body: (inout Value) -> Result) -> Result { self.lock.withLock { body(&self.value) } }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `external credential replacement resumes usage on the next observation`() async {
        let service = ClaudeNativeUsageService()
        let credential = ClaudeNativeFixtureBox(Self.credential(expires: 1000))
        let first = await service.refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { credential.read() },
            transport: Self.transport(),
            backoffStore: nil,
            now: { Self.now })
        #expect(first.state == .signedInAwaitingRefresh)
        credential.update { $0 = Self.credential(token: "replacement-fixture") }
        let second = await service.refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { credential.read() },
            transport: Self.transport(),
            backoffStore: nil,
            now: { Self.now })
        #expect(second.state == .signedIn)
        #expect(second.usage?.primary?.usedPercent == 25)
    }

    @Test func `profile is attested once per credential generation`() async {
        let service = ClaudeNativeUsageService()
        let calls = ClaudeNativeFixtureBox<[String]>([])
        let base = Self.transport()
        let transport = ProviderHTTPTransportHandler { request in
            calls.update { $0.append(request.url!.path) }
            return try await base.data(for: request)
        }
        for _ in 0..<2 {
            _ = await service.refresh(
                environment: ["HOME": "/fixture"],
                reader: Self.reader,
                credentialReader: { Self.credential() },
                transport: transport,
                backoffStore: nil,
                now: { Self.now })
        }
        #expect(calls.read().filter { $0 == "/api/oauth/profile" }.count == 1)
        #expect(calls.read().filter { $0 == "/api/oauth/usage" }.count == 2)
    }

    @Test func `changing login during HTTP never publishes the previous account measurement`() async {
        let identity = ClaudeNativeFixtureBox("fixture@gmail.com")
        let reader = ClaudeNativeLoginReader { _ in
            Data("{\"oauthAccount\":{\"emailAddress\":\"\(identity.read())\"}}".utf8)
        }
        let transport = ProviderHTTPTransportHandler { request in
            let data: Data
            if request.url!.path == "/api/oauth/profile" {
                data = Data("{\"email\":\"\(identity.read())\"}".utf8)
            } else {
                identity.update { $0 = "new@example.com" }
                data = Data(#"{"five_hour":{"utilization":25}}"#.utf8)
            }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: reader,
            credentialReader: { Self.credential() },
            transport: transport,
            backoffStore: nil,
            now: { Self.now })
        #expect(result.usage == nil || result.usage?.identity?.accountEmail == "new@example.com")
        #expect(result.identity?.email != "fixture@gmail.com" || result.state == .unavailable)
    }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `a rejected generation waits without more HTTP until Claude Code replaces its access token`() async {
        let service = ClaudeNativeUsageService()
        let requests = ClaudeNativeFixtureBox(0)
        let credential = ClaudeNativeFixtureBox(Self.credential())
        let denied = ProviderHTTPTransportHandler { request in
            requests.update { $0 += 1 }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        for _ in 0..<2 {
            let result = await service.refresh(
                environment: ["HOME": "/fixture"],
                reader: Self.reader,
                credentialReader: { credential.read() },
                transport: denied,
                backoffStore: nil,
                now: { Self.now })
            #expect(result.state == .signedInAwaitingRefresh)
        }
        #expect(requests.read() == 1)
        credential.update { $0 = Self.credential(token: "new-access-fixture") }
        let refreshed = await service.refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { credential.read() },
            transport: Self.transport(),
            backoffStore: nil,
            now: { Self.now })
        #expect(refreshed.usage?.primary?.usedPercent == 25)
    }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `pure native usage mapping uses the injected measurement clock for cost too`() async {
        let base = Self.transport()
        let transport = ProviderHTTPTransportHandler { request in
            if request.url!.path == "/api/oauth/profile" { return try await base.data(for: request) }
            return (Data(#"""
            {"five_hour":{"utilization":25},"extra_usage":{"is_enabled":true,"monthly_limit":2000,"used_credits":500}}
            """#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: Self.reader,
            credentialReader: { Self.credential() },
            transport: transport,
            backoffStore: nil,
            now: { Self.now })
        #expect(result.usage?.providerCost?.updatedAt == Self.now)
    }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `profile mismatch is attested only once for an unchanged generation`() async {
        let service = ClaudeNativeUsageService()
        let requests = ClaudeNativeFixtureBox(0)
        let base = Self.transport(email: "different@example.com")
        let transport = ProviderHTTPTransportHandler { request in
            requests.update { $0 += 1 }
            return try await base.data(for: request)
        }
        for _ in 0..<2 {
            let result = await service.refresh(
                environment: ["HOME": "/fixture"],
                reader: Self.reader,
                credentialReader: { Self.credential() },
                transport: transport,
                backoffStore: nil,
                now: { Self.now })
            #expect(result.state == .unavailable)
            #expect(result.usage == nil)
        }
        #expect(requests.read() == 1)
    }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `concurrent observations share one profile attestation per generation`() async {
        let service = ClaudeNativeUsageService()
        let credentialReads = ClaudeNativeFixtureBox(0)
        let profiles = ClaudeNativeFixtureBox(0)
        let entered = AsyncStream<Void>.makeStream()
        let latch = ClaudeNativeProfileLatch()
        let base = Self.transport()
        let transport = ProviderHTTPTransportHandler { request in
            if request.url!.path == "/api/oauth/profile" {
                profiles.update { $0 += 1 }
                await latch.wait()
            }
            return try await base.data(for: request)
        }
        let refresh: @Sendable () async -> ClaudeNativeLoginSnapshot = {
            await service.refresh(
                environment: ["HOME": "/fixture"],
                reader: Self.reader,
                credentialReader: {
                    let count = credentialReads.update { value -> Int in value += 1; return value }
                    if count == 2 { entered.continuation.yield(()) }
                    return Self.credential()
                },
                transport: transport,
                backoffStore: nil,
                now: { Self.now })
        }
        let first = Task { await refresh() }
        let second = Task { await refresh() }
        var iterator = entered.stream.makeAsyncIterator()
        _ = await iterator.next()
        await latch.open()
        let a = await first.value
        let b = await second.value
        entered.continuation.finish()
        #expect(a.usage?.primary?.usedPercent == 25)
        #expect(b.usage?.primary?.usedPercent == 25)
        #expect(profiles.read() == 1)
    }
}

private actor ClaudeNativeProfileLatch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if self.opened { return }
        await withCheckedContinuation { self.waiters.append($0) }
    }

    func open() {
        self.opened = true
        for waiter in self.waiters {
            waiter.resume()
        }
        self.waiters.removeAll()
    }
}

extension ClaudeNativeUsageServiceTests {
    @Test func `unrelated config writes during HTTP preserve login and usage with one credential read`() async {
        let writes = ClaudeNativeFixtureBox(0)
        let reads = ClaudeNativeFixtureBox(0)
        let reader = ClaudeNativeLoginReader { _ in
            Data(
                """
                {"oauthAccount":{"emailAddress":"fixture@gmail.com","accountUuid":"fixture-id"},
                "startupCount":\(writes.read())}
                """.utf8)
        }
        let base = Self.transport()
        let transport = ProviderHTTPTransportHandler { request in
            writes.update { $0 += 1 }
            return try await base.data(for: request)
        }
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: reader,
            credentialReader: { reads.update { $0 += 1 }; return Self.credential() },
            transport: transport,
            backoffStore: nil,
            now: { Self.now })
        #expect(result.state == .signedIn)
        #expect(result.issue == nil)
        #expect(result.usage?.primary?.usedPercent == 25)
        #expect(reads.read() == 1)
    }
}

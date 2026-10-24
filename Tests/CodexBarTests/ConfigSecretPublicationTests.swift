import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct ConfigSecretPublicationTests {
    @Test
    func `encoding a keychain config does not mutate secret storage`() throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.store.fileURL)
        let edited = try fixture.edited()
        let encoded = try fixture.store.encodedData(for: edited)
        #expect(try CodexBarConfig.decode(from: encoded).providerConfig(for: .opencodego)?.apiKey == "new-fixture-key")
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
        #expect(try Data(contentsOf: fixture.store.fileURL) == original)
    }

    @Test
    func `rejected publication cannot change existing keychain items`() throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.store.fileURL)
        let edited = try fixture.edited()
        #expect(throws: CancellationError.self) {
            try fixture.store.save(edited) {
                #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
                throw CancellationError()
            }
        }
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
        #expect(try Data(contentsOf: fixture.store.fileURL) == original)
    }

    @Test
    func `publication validates under the config lock before updating secrets and returns final bytes`() throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let edited = try fixture.edited()
        var validated = false
        let published = try fixture.store.save(edited) {
            #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
            var competingWrite = false
            try fixture.store.updateIfAvailable { _ in
                competingWrite = true
                return true
            }
            #expect(!competingWrite)
            validated = true
        }
        #expect(validated)
        #expect(try published == Data(contentsOf: fixture.store.fileURL))
        let text = try #require(String(bytes: published, encoding: .utf8))
        #expect(!text.contains("new-fixture-key"))
        let raw = try CodexBarConfig.decode(from: published)
        #expect(raw.providerConfig(for: .opencodego)?.apiKey == nil)
        #expect(raw.providerConfig(for: .opencodego)?.secretRefs["apiKey"] == "opencodego/apiKey")
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "new-fixture-key"])
    }

    @Test
    func `best effort refresh writes secrets only when its comparison authorizes publication`() throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.store.fileURL)
        try fixture.store.updateIfAvailable { config in
            config.providers[0].apiKey = "ignored-fixture-key"
            return false
        }
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
        #expect(try Data(contentsOf: fixture.store.fileURL) == original)
        try fixture.store.updateIfAvailable { config in
            config.providers[0].apiKey = "refreshed-fixture-key"
            return true
        }
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "refreshed-fixture-key"])
        #expect(try fixture.store.load()?.providerConfig(for: .opencodego)?.apiKey == "refreshed-fixture-key")
        #expect(try !String(contentsOf: fixture.store.fileURL, encoding: .utf8).contains("refreshed-fixture-key"))
    }

    @Test
    func `a stale settings write permit preserves config and keychain values`() throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.store.fileURL)
        let edited = try fixture.edited()
        let coordinator = SettingsConfigPersistenceCoordinator()
        let stale = coordinator.makeWritePermit()
        _ = try coordinator.load(fixture.store, reload: true)
        #expect(throws: CancellationError.self) {
            try SettingsStore.writeConfig(edited, to: fixture.store, watcher: nil, permit: stale)
        }
        #expect(fixture.secrets.snapshot() == ["opencodego/apiKey": "original-fixture-key"])
        #expect(try Data(contentsOf: fixture.store.fileURL) == original)
    }

    @Test
    func `login conflict cannot update an existing secret backed token`() async throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "fixture",
            token: "original-fixture-token",
            addedAt: 1,
            lastUsed: nil,
            externalIdentifier: "github:user:42")
        try fixture.store.save(CodexBarConfig(
            providers: [ProviderConfig(
                id: .copilot,
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))],
            secretStorage: .keychain))
        let secretAccount = "copilot/tokenAccount/\(account.id.uuidString)"
        var editedBytes: Data?
        var events: [String] = []
        await #expect(throws: CLIArgumentError.self) {
            try await CodexBarCLI.loginCopilot(store: fixture.store, transport: Self.loginTransport()) { event in
                events.append(event.status)
                guard event.status == "authorization_pending" else { return }
                do {
                    var edited = try #require(try fixture.store.load())
                    edited.shareUsageWithCLI = true
                    try fixture.store.save(edited)
                    editedBytes = try Data(contentsOf: fixture.store.fileURL)
                } catch {
                    Issue.record(error)
                }
            }
        }
        #expect(events == ["authorization_pending"])
        #expect(fixture.secrets.snapshot()[secretAccount] == "original-fixture-token")
        #expect(try Data(contentsOf: fixture.store.fileURL) == editedBytes)
    }

    @Test
    func `config watcher suppresses final dehydrated bytes and still observes external edits`() async throws {
        let fixture = try SecretPublicationFixture()
        defer { fixture.remove() }
        let changes = SecretPublicationChanges()
        let watcher = ConfigFileWatcher(fileURL: fixture.store.fileURL) { changes.increment() }
        defer { watcher.stop() }
        let coordinator = SettingsConfigPersistenceCoordinator()
        try SettingsStore.writeConfig(
            fixture.edited(), to: fixture.store, watcher: watcher, permit: coordinator.makeWritePermit())
        watcher.start()
        try await Task.sleep(for: .milliseconds(350))
        #expect(changes.eventCount == 0)

        var external = try #require(try fixture.store.load())
        external.shareUsageWithCLI = true
        try fixture.store.save(external)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while changes.eventCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(changes.eventCount > 0)
    }

    private static func loginTransport() -> ProviderHTTPTransportHandler {
        ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let body: String
            switch url.path {
            case "/login/device/code":
                body = """
                {"device_code":"fixture-code","user_code":"ABCD-EFGH",
                 "verification_uri":"https://github.com/login/device","expires_in":900,"interval":1}
                """
            case "/login/oauth/access_token":
                body = #"{"access_token":"new-fixture-token","token_type":"bearer","scope":"read:user"}"#
            case "/user":
                body = #"{"id":42,"login":"fixture"}"#
            default:
                Issue.record("Unexpected synthetic login request")
                throw URLError(.badURL)
            }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }
}

private struct SecretPublicationFixture {
    let root: URL
    let secrets: InMemoryConfigSecretStore
    let store: CodexBarConfigStore

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.secrets = InMemoryConfigSecretStore()
        self.store = CodexBarConfigStore(
            fileURL: self.root.appendingPathComponent("config.json"),
            secrets: self.secrets)
        try self.store.save(CodexBarConfig(
            providers: [ProviderConfig(id: .opencodego, apiKey: "original-fixture-key")],
            secretStorage: .keychain))
    }

    func edited() throws -> CodexBarConfig {
        var config = try #require(try self.store.load())
        var provider = try #require(config.providerConfig(for: .opencodego))
        provider.apiKey = "new-fixture-key"
        config.setProviderConfig(provider)
        return config
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

private final class SecretPublicationChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var eventCount: Int {
        self.lock.withLock { self.value }
    }

    func increment() { self.lock.withLock { self.value += 1 } }
}

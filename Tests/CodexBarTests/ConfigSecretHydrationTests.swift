import Foundation
import Testing
@testable import CodexBarCore

struct ConfigSecretHydrationTests {
    @Test(arguments: [false, true])
    func `missing or unreadable secret keeps its ref and records only its path`(readFails: Bool) throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(readFailures: readFails ? ["opencodego/apiKey"] : [])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        var provider = ProviderConfig(id: .opencodego, apiKey: "ignored-plaintext")
        provider.secretRefs = ["apiKey": "opencodego/apiKey"]
        try store.saveEncodedData(CodexBarConfig(providers: [provider], secretStorage: .keychain).encodedData())

        let loaded = try #require(try store.load())

        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == nil)
        #expect(loaded.providerConfig(for: .opencodego)?.secretRefs == provider.secretRefs)
        #expect(loaded.loadIssues == ["missing-secret:providers.opencodego.apiKey"])
        #expect(!loaded.loadIssues.joined().contains("ignored-plaintext"))
        try store.save(loaded)
        let disk = try CodexBarConfig.decode(from: Data(contentsOf: store.fileURL))
        #expect(disk.providerConfig(for: .opencodego)?.secretRefs == provider.secretRefs)
    }

    @Test
    func `missing token account secret hydrates as an empty token without losing metadata`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let migrated = ConfigSecretMigrator.apply(ConfigSecretFixtures.config(), store: secrets).config
        try secrets.delete(account: "opencodego/tokenAccount/\(ConfigSecretFixtures.firstID)")
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.saveEncodedData(migrated.encodedData())

        let loaded = try #require(try store.load())

        let provider = try #require(loaded.providerConfig(for: .opencodego))
        let account = try #require(provider.tokenAccounts?.accounts.first)
        #expect(account.id == ConfigSecretFixtures.firstID)
        #expect(account.label == "Fixture account 0")
        #expect(account.token.isEmpty)
        #expect(provider.tokenAccounts?.activeIndex == 1)
        #expect(provider.secretRefs["tokenAccounts.\(account.id)"] == "opencodego/tokenAccount/\(account.id)")
        #expect(loaded.loadIssues == ["missing-secret:providers.opencodego.tokenAccounts.\(account.id)"])
    }

    @Test
    func `refs hydrate authoritatively even when storage mode is file`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(values: ["opencodego/apiKey": "fixture-stored-value"])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        var provider = ProviderConfig(id: .opencodego, apiKey: "fixture-stale-plaintext")
        provider.secretRefs = ["apiKey": "opencodego/apiKey"]
        try store.saveEncodedData(CodexBarConfig(providers: [provider]).encodedData())

        let loaded = try #require(try store.load())

        #expect(loaded.secretStorage == .file)
        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == "fixture-stored-value")
        #expect(loaded.loadIssues.isEmpty)
    }

    @Test
    func `saving an edited secret updates the store and retains only its ref on disk`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.save(ConfigSecretFixtures.config())
        _ = try store.migrateSecrets()
        var edited = try #require(try store.load())
        var provider = try #require(edited.providerConfig(for: .opencodego))
        provider.apiKey = "fixture-edited-api-key"
        edited.setProviderConfig(provider)

        try store.save(edited)

        #expect(secrets.snapshot()["opencodego/apiKey"] == "fixture-edited-api-key")
        let bytes = try Data(contentsOf: store.fileURL)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(!text.contains("fixture-edited-api-key"))
        let disk = try CodexBarConfig.decode(from: bytes)
        #expect(disk.providerConfig(for: .opencodego)?.apiKey == nil)
        #expect(disk.providerConfig(for: .opencodego)?.secretRefs["apiKey"] == "opencodego/apiKey")
        #expect(try store.load()?.providerConfig(for: .opencodego)?.apiKey == "fixture-edited-api-key")
    }

    @Test
    func `save failure retains an edited secret instead of restoring the old referenced value`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(values: ["opencodego/apiKey": "fixture-old"])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        var provider = ProviderConfig(id: .opencodego, apiKey: "fixture-edited")
        provider.secretRefs = ["apiKey": "opencodego/apiKey"]
        secrets.writeFailures = ["opencodego/apiKey"]

        try store.save(CodexBarConfig(providers: [provider], secretStorage: .keychain))

        let disk = try CodexBarConfig.decode(from: Data(contentsOf: store.fileURL))
        #expect(disk.providerConfig(for: .opencodego)?.apiKey == "fixture-edited")
        #expect(disk.providerConfig(for: .opencodego)?.secretRefs["apiKey"] == nil)
        #expect(try store.load()?.providerConfig(for: .opencodego)?.apiKey == "fixture-edited")
    }

    @Test
    func `file storage preserves legacy encoded bytes and never writes the secret store`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(writeFailures: Set(ConfigSecretFixtures.values.keys))
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        let config = ConfigSecretFixtures.config()
        let expected = try config.normalized().encodedData()

        try store.save(config)

        #expect(try Data(contentsOf: store.fileURL) == expected)
        #expect(secrets.snapshot().isEmpty)
        #expect(try store.encodedData(for: config) == expected)
    }

    @Test
    func `absent secret store preserves references and reports unavailable fields`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: nil)
        var provider = ProviderConfig(id: .opencodego)
        provider.secretRefs = ["apiKey": "opencodego/apiKey"]
        try store.saveEncodedData(CodexBarConfig(providers: [provider], secretStorage: .keychain).encodedData())

        let loaded = try #require(try store.load())

        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == nil)
        #expect(loaded.providerConfig(for: .opencodego)?.secretRefs == provider.secretRefs)
        #expect(loaded.loadIssues == ["missing-secret:providers.opencodego.apiKey"])
    }

    @Test(arguments: [nil, ""] as [String?])
    func `explicitly clearing a hydrated secret prevents it returning on reload`(clearedValue: String?) throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.save(CodexBarConfig(providers: [ProviderConfig(id: .opencodego, apiKey: "fixture-original")]))
        _ = try store.migrateSecrets()
        var edited = try #require(try store.load())
        var provider = try #require(edited.providerConfig(for: .opencodego))
        #expect(provider.apiKey == "fixture-original")
        provider.apiKey = clearedValue
        edited.setProviderConfig(provider)

        try store.save(edited)

        let loaded = try #require(try store.load())
        let reloadedProvider = try #require(loaded.providerConfig(for: .opencodego))
        #expect(reloadedProvider.apiKey?.isEmpty ?? true)
        #expect(reloadedProvider.secretRefs["apiKey"] == nil)
        #expect(loaded.loadIssues.isEmpty)
        // Removing a reference does not delete an item that another config might still use.
        #expect(secrets.snapshot()["opencodego/apiKey"] == "fixture-original")
    }

    @Test
    func `foreign provider references never hydrate another providers secret`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(values: ["bedrock/apiKey": "fixture-foreign-secret"])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        var provider = ProviderConfig(id: .opencodego)
        provider.secretRefs = ["apiKey": "bedrock/apiKey"]
        try store.saveEncodedData(CodexBarConfig(providers: [provider], secretStorage: .keychain).encodedData())

        let loaded = try #require(try store.load())

        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == nil)
        #expect(loaded.providerConfig(for: .opencodego)?.secretRefs == provider.secretRefs)
        #expect(loaded.loadIssues == ["missing-secret:providers.opencodego.apiKey"])
        #expect(!loaded.loadIssues.joined().contains("fixture-foreign-secret"))
        #expect(secrets.snapshot() == ["bedrock/apiKey": "fixture-foreign-secret"])
    }

    @Test
    func `keychain save without a store keeps plaintext and removes stale refs`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: nil)
        var provider = ProviderConfig(id: .opencodego, apiKey: "fixture-edited-without-store")
        provider.secretRefs = ["apiKey": "opencodego/apiKey"]

        try store.save(CodexBarConfig(providers: [provider], secretStorage: .keychain))

        let disk = try CodexBarConfig.decode(from: Data(contentsOf: store.fileURL))
        #expect(disk.providerConfig(for: .opencodego)?.apiKey == "fixture-edited-without-store")
        #expect(disk.providerConfig(for: .opencodego)?.secretRefs["apiKey"] == nil)
        let loaded = try #require(try store.load())
        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == "fixture-edited-without-store")
        #expect(loaded.loadIssues.isEmpty)
    }
}

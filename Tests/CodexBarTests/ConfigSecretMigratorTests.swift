import Foundation
import Testing
@testable import CodexBarCore

struct ConfigSecretMigratorTests {
    @Test(arguments: ["fixture-first", ""])
    func `duplicate token account identities cannot overwrite each others secrets`(firstToken: String) {
        let first = ProviderTokenAccount(
            id: ConfigSecretFixtures.firstID, label: "First", token: firstToken, addedAt: 1, lastUsed: nil)
        let second = ProviderTokenAccount(
            id: first.id, label: "Second", token: "fixture-second", addedAt: 2, lastUsed: nil)
        let config = CodexBarConfig(providers: [ProviderConfig(
            id: .opencodego,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [first, second], activeIndex: 0))])
        let secrets = InMemoryConfigSecretStore()

        let result = ConfigSecretMigrator.apply(config, store: secrets)

        #expect(result.report.moved.isEmpty)
        #expect(result.report.failed == ["providers.opencodego.tokenAccounts.\(first.id)"])
        #expect(secrets.snapshot().isEmpty)
        #expect(result.config.secretStorage == .file)
        #expect(result.config.providers[0].tokenAccounts?.accounts.map(\.token) == [firstToken, "fixture-second"])
    }

    @Test
    func `plan lists six secret paths without values`() throws {
        let config = ConfigSecretFixtures.config()
        let plan = ConfigSecretMigrator.plan(config)
        #expect(Set(plan.map(\.path)) == ConfigSecretFixtures.paths)
        #expect(plan.count == 6)
        #expect(Set(plan.map(\.account)) == Set(ConfigSecretFixtures.values.keys))
        let output = try #require(String(data: JSONEncoder().encode(plan), encoding: .utf8))
        for value in ConfigSecretFixtures.values.values {
            #expect(!output.contains(value))
        }
    }

    @Test
    func `successful migration removes plaintext and reloads every secret`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        let original = ConfigSecretFixtures.config()
        try store.save(original)

        let report = try store.migrateSecrets()

        #expect(Set(report.moved) == ConfigSecretFixtures.paths)
        #expect(report.kept.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(secrets.snapshot() == ConfigSecretFixtures.values)
        let bytes = try Data(contentsOf: store.fileURL)
        let text = try #require(String(data: bytes, encoding: .utf8))
        for value in ConfigSecretFixtures.values.values {
            #expect(!text.contains(value))
        }
        let disk = try CodexBarConfig.decode(from: bytes)
        #expect(disk.secretStorage == .keychain)
        let diskProvider = try #require(disk.providerConfig(for: .opencodego))
        #expect(diskProvider.apiKey == nil)
        #expect(diskProvider.cookieHeader == nil)
        #expect(diskProvider.pluginSecrets?["credential"] == nil)
        #expect(diskProvider.tokenAccounts?.accounts.map(\.token) == ["", ""])
        #expect(diskProvider.secretRefs["apiKey"] == "opencodego/apiKey")
        #expect(diskProvider.secretRefs["pluginSecrets.credential"] == "opencodego/pluginSecret/credential")
        #expect(diskProvider.secretRefs["tokenAccounts.\(ConfigSecretFixtures.firstID)"]
            == "opencodego/tokenAccount/\(ConfigSecretFixtures.firstID)")
        let loaded = try #require(try store.load())
        #expect(loaded.loadIssues.isEmpty)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for provider in original.providers {
            let reloaded = try #require(loaded.providerConfig(for: provider.id))
            #expect(reloaded.apiKey == provider.apiKey)
            #expect(reloaded.cookieHeader == provider.cookieHeader)
            #expect(reloaded.region == provider.region)
            #expect(reloaded.pluginSecrets == provider.pluginSecrets)
            #expect(try encoder.encode(reloaded.tokenAccounts) == encoder.encode(provider.tokenAccounts))
        }
        let permissions = try FileManager.default
            .attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test
    func `executor keeps a failed field while moving verified fields`() {
        let config = ConfigSecretFixtures.config()
        let secrets = InMemoryConfigSecretStore(writeFailures: ["opencodego/apiKey"])

        let result = ConfigSecretMigrator.apply(config, store: secrets)

        let failed = "providers.opencodego.apiKey"
        #expect(result.report.failed == [failed])
        #expect(result.report.kept == [failed])
        #expect(Set(result.report.moved) == ConfigSecretFixtures.paths.subtracting([failed]))
        #expect(result.config.secretStorage == .file)
        let provider = result.config.providerConfig(for: .opencodego)
        #expect(provider?.apiKey == config.providerConfig(for: .opencodego)?.apiKey)
        #expect(provider?.secretRefs["apiKey"] == nil)
        #expect(provider?.cookieHeader == nil)
        #expect(provider?.secretRefs["cookieHeader"] == "opencodego/cookieHeader")
    }

    @Test
    func `file migration preserves original bytes after any store failure`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(writeFailures: ["opencodego/apiKey"])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.save(ConfigSecretFixtures.config())
        let originalBytes = try Data(contentsOf: store.fileURL)

        let report = try store.migrateSecrets()

        #expect(report.failed == ["providers.opencodego.apiKey"])
        #expect(report.moved.isEmpty)
        #expect(Set(report.kept) == ConfigSecretFixtures.paths)
        #expect(try Data(contentsOf: store.fileURL) == originalBytes)
        #expect(try store.load()?.secretStorage == .file)
    }

    @Test
    func `read back mismatch retains plaintext and rejects migration`() {
        let config = CodexBarConfig(providers: [ProviderConfig(id: .opencodego, apiKey: "fixture-original")])
        let secrets = InMemoryConfigSecretStore(readOverrides: ["opencodego/apiKey": "fixture-wrong-value"])

        let result = ConfigSecretMigrator.apply(config, store: secrets)

        #expect(result.report.failed == ["providers.opencodego.apiKey"])
        #expect(result.report.moved.isEmpty)
        #expect(result.config.secretStorage == .file)
        #expect(result.config.providerConfig(for: .opencodego)?.apiKey == "fixture-original")
        #expect(result.config.providerConfig(for: .opencodego)?.secretRefs.isEmpty == true)
    }

    @Test
    func `apply reloads changes made after the dry run plan`() throws {
        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.save(CodexBarConfig(providers: [ProviderConfig(id: .opencodego, apiKey: "fixture-old")]))
        #expect(try store.migrationPlan().map(\.path) == ["providers.opencodego.apiKey"])

        var edited = try #require(try store.load())
        edited.setProviderConfig(ProviderConfig(id: .opencodego, enabled: false, apiKey: "fixture-new"))
        try store.save(edited)
        let machine = Data(#"{"id":"edited-after-plan","future":1.0000000000000000001}"#.utf8)
        try store.updateRawJSON { $0["machine"] = machine }

        let report = try store.migrateSecrets()

        #expect(report.failed.isEmpty)
        #expect(secrets.snapshot()["opencodego/apiKey"] == "fixture-new")
        let loaded = try #require(try store.load())
        #expect(loaded.providerConfig(for: .opencodego)?.enabled == false)
        #expect(loaded.providerConfig(for: .opencodego)?.apiKey == "fixture-new")
        #expect(try OpaqueConfigJSON.objectValues(in: Data(contentsOf: store.fileURL))["machine"] == machine)
    }

    @Test
    func `secret keys migrate while ordinary provider regions stay in config`() {
        let config = CodexBarConfig(providers: [ProviderConfig(
            id: .bedrock,
            apiKey: "fixture-access-key",
            secretKey: "fixture-secret-key",
            region: "us-east-1")])
        let secrets = InMemoryConfigSecretStore()

        let result = ConfigSecretMigrator.apply(config, store: secrets)

        #expect(Set(result.report.moved) == ["providers.bedrock.apiKey", "providers.bedrock.secretKey"])
        #expect(result.config.providerConfig(for: .bedrock)?.region == "us-east-1")
        #expect(result.config.providerConfig(for: .bedrock)?.secretKey == nil)
        #expect(secrets.snapshot()["bedrock/secretKey"] == "fixture-secret-key")
        #expect(secrets.snapshot()["bedrock/region"] == nil)
    }

    @Test
    func `duplicate provider ids refuse migration before any secrets are written`() throws {
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .opencodego, apiKey: "fixture-first-secret"),
            ProviderConfig(id: .opencodego, apiKey: "fixture-second-secret"),
            ProviderConfig(id: .stepfun, region: "fixture-step-access...fixture-step-refresh"),
        ])
        let secrets = InMemoryConfigSecretStore()

        let result = ConfigSecretMigrator.apply(config, store: secrets)

        #expect(result.report.moved.isEmpty)
        #expect(Set(result.report.failed) == ["providers.opencodego.apiKey"])
        #expect(Set(result.report.kept) == Set(ConfigSecretMigrator.plan(config).map(\.path)))
        #expect(result.config.secretStorage == .file)
        #expect(result.config.providers.map(\.apiKey) == ["fixture-first-secret", "fixture-second-secret", nil])
        #expect(secrets.snapshot().isEmpty)

        let directory = ConfigSecretFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        let original = try config.encodedData()
        try store.saveEncodedData(original)
        let report = try store.migrateSecrets()
        #expect(report.moved.isEmpty)
        #expect(Set(report.failed) == ["providers.opencodego.apiKey"])
        #expect(secrets.snapshot().isEmpty)
        #expect(try Data(contentsOf: store.fileURL) == original)
    }
}

enum ConfigSecretFixtures {
    static let firstID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let secondID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let values = [
        "opencodego/apiKey": "fixture-api-secret",
        "opencodego/cookieHeader": "session=fixture-cookie-secret",
        "opencodego/tokenAccount/\(firstID)": "fixture-first-token",
        "opencodego/tokenAccount/\(secondID)": "fixture-second-token",
        "opencodego/pluginSecret/credential": "fixture-plugin-secret",
        "stepfun/region": "fixture-step-access...fixture-step-refresh",
    ]
    static let paths: Set<String> = [
        "providers.opencodego.apiKey",
        "providers.opencodego.cookieHeader",
        "providers.opencodego.tokenAccounts.\(firstID)",
        "providers.opencodego.tokenAccounts.\(secondID)",
        "providers.opencodego.pluginSecrets.credential",
        "providers.stepfun.region",
    ]

    static func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    static func config() -> CodexBarConfig {
        let accounts = [self.firstID, self.secondID].enumerated().map { index, id in
            ProviderTokenAccount(
                id: id,
                label: "Fixture account \(index)",
                token: self.values["opencodego/tokenAccount/\(id)"]!,
                addedAt: 100,
                lastUsed: 200,
                externalIdentifier: "fixture-owner-\(index)",
                usageScope: "team",
                organizationID: "fixture-org",
                workspaceID: "fixture-workspace",
                claudeConfigDirectory: "/synthetic/unused",
                seatCreditEntitlement: "500",
                modelRateLimits: [])
        }
        return CodexBarConfig(providers: [
            ProviderConfig(
                id: .opencodego,
                apiKey: self.values["opencodego/apiKey"],
                cookieHeader: self.values["opencodego/cookieHeader"],
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: accounts, activeIndex: 1),
                pluginSecrets: ["credential": self.values["opencodego/pluginSecret/credential"]!]),
            ProviderConfig(id: .stepfun, region: self.values["stepfun/region"]),
        ])
    }
}

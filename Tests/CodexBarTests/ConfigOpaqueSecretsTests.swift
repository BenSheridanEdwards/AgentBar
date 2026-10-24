import Foundation
import Testing
@testable import CodexBarCore

struct ConfigOpaqueSecretsTests {
    @Test
    func `unavailable providers without references do not produce hydration issues`() throws {
        let config = try CodexBarConfig.decode(from: Data(#"""
        {"version":1,"providers":[{"id":"future.invalid/id","enabled":false,"future":1e400}]}
        """#.utf8))
        let secrets = InMemoryConfigSecretStore()
        #expect(ConfigOpaqueSecrets.plan(config).isEmpty)
        #expect(ConfigOpaqueSecrets.hydrate(config, store: secrets).loadIssues.isEmpty)
        #expect(ConfigOpaqueSecrets.dehydrate(config, store: secrets).report.failed.isEmpty)
        #expect(secrets.snapshot().isEmpty)
    }

    @Test
    func `unavailable plugin secrets migrate without altering opaque numeric metadata`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore()
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.saveEncodedData(Self.fixture)
        let original = try CodexBarConfig.decode(from: Self.fixture)
        #expect(original.unavailableProviders.count == 1)
        let plan = try store.migrationPlan()
        #expect(plan.count == 5)
        #expect(plan.allSatisfy { $0.path.hasPrefix("providers.unavailable-fixture.") })
        let planOutput = try #require(String(data: JSONEncoder().encode(plan), encoding: .utf8))
        #expect(!planOutput.contains("fixture-api-secret"))

        let report = try store.migrateSecrets()

        #expect(report.failed.isEmpty)
        #expect(report.moved.count == 5)
        let bytes = try Data(contentsOf: store.fileURL)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(!text.contains("fixture-api-secret"))
        #expect(!text.contains("fixture-cookie-secret"))
        #expect(!text.contains("fixture-token-secret"))
        #expect(!text.contains("fixture-plugin-secret"))
        #expect(!text.contains("fixture-pair-secret"))
        let disk = try CodexBarConfig.decode(from: bytes)
        #expect(disk.secretStorage == .keychain)
        let originalValues = try self.values(original)
        let diskValues = try self.values(disk)
        #expect(diskValues["metadata"] == originalValues["metadata"])
        #expect(diskValues["pluginSettings"] == originalValues["pluginSettings"])
        #expect(diskValues["apiKey"] == nil)
        let refs = try JSONDecoder().decode([String: String].self, from: #require(diskValues["secretRefs"]))
        #expect(refs["apiKey"] == "unavailable-fixture/apiKey")
        #expect(refs["pluginSecrets.api_token"] == "unavailable-fixture/pluginSecret/api_token")
        let originalAccounts = try self.accounts(originalValues)
        let diskAccounts = try self.accounts(diskValues)
        #expect(diskAccounts[0]["precise"] == originalAccounts[0]["precise"])
        #expect(diskAccounts[0]["token"] == Data(#""""#.utf8))
        let loaded = try #require(try store.load())
        #expect(loaded.loadIssues.isEmpty)
        #expect(Set(plan.map(\.path)).isSubset(of: loaded.hydratedSecretPaths))
        let loadedValues = try self.values(loaded)
        for field in ["apiKey", "secretKey", "cookieHeader", "pluginSecrets"] {
            #expect(loadedValues[field] == originalValues[field])
        }
        #expect(try self.accounts(loadedValues)[0]["token"] == originalAccounts[0]["token"])
        #expect(loadedValues["metadata"] == originalValues["metadata"])
    }

    @Test
    func `opaque migration failures preserve original bytes and report only paths`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemoryConfigSecretStore(writeFailures: ["unavailable-fixture/apiKey"])
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"), secrets: secrets)
        try store.saveEncodedData(Self.fixture)

        let report = try store.migrateSecrets()

        #expect(report.failed == ["providers.unavailable-fixture.apiKey"])
        #expect(report.moved.isEmpty)
        #expect(report.kept.count == 5)
        #expect(try Data(contentsOf: store.fileURL) == Self.fixture)
    }

    @Test(arguments: [
        #"{"id":"unsafe/email@example.com","apiKey":"fixture-private-value"}"#,
        #"{"id":"unavailable-fixture","apiKey":{"future":"fixture-private-value"}}"#,
        #"{"id":"unavailable-fixture","pluginSecrets":{"unsafe/name":"fixture-private-value"}}"#,
        #"{"id":"unavailable-fixture","tokenAccounts":{"accounts":[{"token":"fixture-private-value"}]}}"#,
    ])
    func `unsupported opaque shapes fail closed without exposing untrusted metadata`(provider: String) throws {
        let data = Data("{\"version\":1,\"providers\":[\(provider)]}".utf8)
        let config = try CodexBarConfig.decode(from: data)
        let secrets = InMemoryConfigSecretStore()

        let plan = ConfigOpaqueSecrets.plan(config)
        let result = ConfigOpaqueSecrets.dehydrate(config, store: secrets)

        #expect(plan == [SecretMove(path: "providers[opaque-0].secret", account: "")])
        #expect(result.report.failed == ["providers[opaque-0].secret"])
        #expect(result.report.moved.isEmpty)
        #expect(secrets.snapshot().isEmpty)
        #expect(result.config.opaqueSecretProviders[0].data == config.opaqueSecretProviders[0].data)
        let output = try #require(String(data: JSONEncoder().encode(result.report), encoding: .utf8))
        #expect(!output.contains("fixture-private-value"))
        #expect(!output.contains("example.com"))
    }

    @Test
    func `opaque references are authoritative and cannot read another provider item`() throws {
        let config = try CodexBarConfig.decode(from: Data(#"""
        {"version":1,"providers":[{"id":"unavailable-fixture","apiKey":"fixture-shadow",
        "secretRefs":{"apiKey":"other-fixture/apiKey"},"precise":1.0000000000000000001}]}
        """#.utf8))
        let secrets = InMemoryConfigSecretStore(values: ["other-fixture/apiKey": "fixture-other-value"])

        let hydrated = ConfigOpaqueSecrets.hydrate(config, store: secrets)

        let values = try self.values(hydrated)
        #expect(values["apiKey"] == nil)
        #expect(values["secretRefs"] != nil)
        #expect(values["precise"] == Data("1.0000000000000000001".utf8))
        #expect(hydrated.loadIssues == ["missing-secret:providers.unavailable-fixture.apiKey"])
    }

    private func values(_ config: CodexBarConfig) throws -> [String: Data] {
        let entry = try #require(config.opaqueSecretProviders.first)
        return try OpaqueConfigJSON.objectValues(in: entry.data)
    }

    private func accounts(_ values: [String: Data]) throws -> [[String: Data]] {
        let tokens = try OpaqueConfigJSON.objectValues(in: #require(values["tokenAccounts"]))
        var wrapped = Data(#"{"providers":"#.utf8)
        try wrapped.append(#require(tokens["accounts"]))
        wrapped.append(Data("}".utf8))
        return try OpaqueConfigJSON.providers(in: wrapped).entries.map {
            try OpaqueConfigJSON.objectValues(in: wrapped.subdata(in: $0))
        }
    }

    private static let fixture = Data(#"""
    {"version":1,"providers":[{"id":"unavailable-fixture","enabled":false,
    "apiKey":"fixture-api-secret","secretKey":"fixture-pair-secret","cookieHeader":"fixture-cookie-secret",
    "pluginSecrets":{"api_token":"fixture-plugin-secret"},"pluginSettings":{"region":"fixture-region"},
    "metadata":{"huge":123456789012345678901234567890,"fraction":1.0000000000000000001},
    "tokenAccounts":{"version":1,"activeIndex":0,"precise":1.0000000000000000001,"accounts":[
    {"id":"00000000-0000-4000-8000-000000000001","token":"fixture-token-secret","label":"Fixture",
    "addedAt":100,"precise":1.0000000000000000001}]}}]}
    """#.utf8)
}

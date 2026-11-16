import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIConfigMigrateSecretsTests {
    @Test
    func `migration command defaults to dry run and parses apply and json`() throws {
        let dryRun = try Self.values([])
        #expect(!dryRun.flags.contains("apply"))
        let applied = try Self.values(["--apply", "--json", "--pretty"])
        #expect(applied.flags.contains("apply"))
        #expect(CLIOutputPreferences.from(values: applied).format == .json)
        #expect(CLIOutputPreferences.from(values: applied).pretty)
    }

    @Test
    func `dry run lists paths without reading or writing secrets or changing config`() throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        fixture.secrets.readFailures = ["opencodego/apiKey", "opencodego/cookieHeader"]
        fixture.secrets.writeFailures = ["opencodego/apiKey", "opencodego/cookieHeader"]
        let original = try Data(contentsOf: fixture.url)
        let result = try fixture.run(["--json"])
        #expect(result.exitCode == .success)
        let moves = try JSONDecoder().decode([SecretMove].self, from: Data(result.output.utf8))
        #expect(moves.count == 2)
        #expect(Set(moves.map(\.account)) == ["opencodego/apiKey", "opencodego/cookieHeader"])
        #expect(Set(moves.map(\.path)) == ["providers.opencodego.apiKey", "providers.opencodego.cookieHeader"])
        #expect(!result.output.contains(ConfigMigrationCLIFixture.apiKey))
        #expect(!result.output.contains(ConfigMigrationCLIFixture.cookie))
        #expect(fixture.secrets.snapshot().isEmpty)
        #expect(try Data(contentsOf: fixture.url) == original)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.appendingPathExtension("lock").path))
    }

    @Test
    func `apply outputs the report and publishes only verified secret references`() throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        let result = try fixture.run(["--apply", "--json"])
        let report = try JSONDecoder().decode(SecretMigrationReport.self, from: Data(result.output.utf8))
        #expect(result.exitCode == .success)
        #expect(report.moved.count == 2)
        #expect(report.kept.isEmpty)
        #expect(report.failed.isEmpty)
        let persisted = try String(contentsOf: fixture.url, encoding: .utf8)
        #expect(!persisted.contains(ConfigMigrationCLIFixture.apiKey))
        #expect(!persisted.contains(ConfigMigrationCLIFixture.cookie))
        #expect(persisted.contains("secretRefs"))
        let config = try #require(try fixture.store.load())
        #expect(config.secretStorage == .keychain)
        #expect(config.providerConfig(for: .opencodego)?.apiKey == ConfigMigrationCLIFixture.apiKey)
        #expect(config.providerConfig(for: .opencodego)?.cookieHeader == ConfigMigrationCLIFixture.cookie)
        let permissions = try FileManager.default.attributesOfItem(atPath: fixture.url.path)[.posixPermissions]
        #expect((permissions as? NSNumber)?.intValue == 0o600)
        #expect(!result.output.contains(ConfigMigrationCLIFixture.apiKey))
        #expect(!result.output.contains(ConfigMigrationCLIFixture.cookie))
    }

    @Test
    func `failed apply exits unsuccessfully and preserves original config bytes`() throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.url)
        fixture.secrets.writeFailures = ["opencodego/apiKey"]
        let result = try fixture.run(["--apply", "--json"])
        let report = try JSONDecoder().decode(SecretMigrationReport.self, from: Data(result.output.utf8))
        #expect(result.exitCode == .failure)
        #expect(report.moved.isEmpty)
        #expect(report.kept.count == 2)
        #expect(report.failed == ["providers.opencodego.apiKey"])
        #expect(try Data(contentsOf: fixture.url) == original)
        #expect(!result.output.contains(ConfigMigrationCLIFixture.apiKey))
        #expect(!result.output.contains(ConfigMigrationCLIFixture.cookie))
    }

    @Test
    func `apply reloads edits made after a dry run`() throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        _ = try fixture.run(["--json"])
        try fixture.store.updateRawJSON { values in
            values["machine"] = Data(#"{"id":"fixture-mac","label":"Edited after planning"}"#.utf8)
            values["shareUsageWithCLI"] = Data("true".utf8)
        }
        let result = try fixture.run(["--apply", "--json"])
        #expect(result.exitCode == .success)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.url)) as? [String: Any])
        #expect(object["shareUsageWithCLI"] as? Bool == true)
        #expect((object["machine"] as? [String: String])?["label"] == "Edited after planning")
    }

    @Test
    func `text migration output reports dry run success and failure without secrets`() throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        let planned = try fixture.run([])
        #expect(planned.output.contains("dry run"))
        #expect(planned.output.contains("--apply"))
        fixture.secrets.writeFailures = ["opencodego/apiKey"]
        let failed = try fixture.run(["--apply"])
        #expect(failed.output.contains("kept the config file unchanged"))
        #expect(failed.exitCode == .failure)
        fixture.secrets.writeFailures = []
        let applied = try fixture.run(["--apply"])
        #expect(applied.output.contains("migrated 2 config secret(s)"))
        #expect(applied.exitCode == .success)
        for result in [planned, failed, applied] {
            #expect(!result.output.contains(ConfigMigrationCLIFixture.apiKey))
            #expect(!result.output.contains(ConfigMigrationCLIFixture.cookie))
        }
    }

    @Test(arguments: [["unexpected"], ["--format", "sh"]])
    func `invalid migration arguments fail before config is loaded`(_ arguments: [String]) throws {
        let fixture = try ConfigMigrationCLIFixture()
        defer { fixture.remove() }
        let malformed = Data("malformed synthetic fixture".utf8)
        try malformed.write(to: fixture.url)
        if arguments == ["unexpected"] {
            #expect(throws: CommanderProgramError.self) { try fixture.run(arguments) }
        } else {
            #expect(throws: CLIArgumentError.self) { try fixture.run(arguments) }
        }
        #expect(try Data(contentsOf: fixture.url) == malformed)
        #expect(fixture.secrets.snapshot().isEmpty)
    }

    private static func values(_ arguments: [String]) throws -> ParsedValues {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["config", "migrate-secrets"] + arguments)
        #expect(invocation.path == ["config", "migrate-secrets"])
        return invocation.parsedValues
    }
}

private struct ConfigMigrationCLIFixture {
    static let apiKey = "synthetic-config-migration-api-key"
    static let cookie = "synthetic-session=fixture-cookie"
    let root: URL
    let url: URL
    let secrets: InMemoryConfigSecretStore
    let store: CodexBarConfigStore

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.url = self.root.appendingPathComponent("config.json")
        self.secrets = InMemoryConfigSecretStore()
        self.store = CodexBarConfigStore(fileURL: self.url, secrets: self.secrets)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let config = CodexBarConfig(providers: [ProviderConfig(
            id: .opencodego,
            apiKey: Self.apiKey,
            cookieHeader: Self.cookie)])
        try config.encodedData().write(to: self.url)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func run(_ arguments: [String]) throws -> ConfigMigrateSecretsResponse {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["config", "migrate-secrets"] + arguments)
        return try CodexBarCLI.executeConfigMigrateSecrets(values: invocation.parsedValues, store: self.store)
    }
}

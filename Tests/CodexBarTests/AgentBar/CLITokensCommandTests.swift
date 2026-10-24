import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLITokensCommandTests {
    @Test
    func `create prints one bearer token and persists only its read scoped digest`() async throws {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let result = try await fixture.run(["create", "--name", "fleet"])
        #expect(result.exitCode == 0)
        #expect(result.stdout.range(of: "^abt_[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil)
        #expect(!result.stderr.contains(result.stdout))
        let records = try fixture.store.loadRecords()
        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.name == "fleet")
        #expect(record.digest == SwiftCryptoTokenHasher().digest(of: result.stdout))
        #expect(record.scopes == [.read])
        #expect(record.createdAt == fixture.now)
        #expect(record.expiresAt == nil)
        #expect(try Data(contentsOf: fixture.paths.apiTokens).range(of: Data(result.stdout.utf8)) == nil)
    }

    @Test(arguments: [
        (["register"], Set<APIScope>([.read, .agentsWrite])),
        (["switch,register"], Set<APIScope>([.read, .accountsSwitch, .agentsWrite])),
        (["accounts:switch", "agents:write"], Set<APIScope>([.read, .accountsSwitch, .agentsWrite])),
        (["read", "read"], Set<APIScope>([.read])),
    ])
    func `scope aliases comma lists and repeated flags grant explicit scopes plus read`(
        arguments: ([String], Set<APIScope>)) async throws
    {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let options = arguments.0.flatMap { ["--scope", $0] }
        let result = try await fixture.run(["create", "--name", "operator"] + options)
        #expect(result.exitCode == 0)
        #expect(try fixture.store.loadRecords().first?.scopes == arguments.1)
    }

    @Test(arguments: [
        ["create", "--name", "fleet", "--scope", "peer"],
        ["create", "--name", "env"],
        ["create", "--name", "token-file"],
        ["create", "--name", "Bad Name"],
        ["create", "--name", String(repeating: "a", count: 49)],
        ["create", "--name", "fleet", "--scope", "read,"],
        ["create", "--name", "fleet", "--expires-in-days", "0"],
        ["create", "--name", "fleet", "--expires-in-days=-1"],
        ["create", "--name", "fleet", "--expires-in-days", "1.5"],
        ["create", "--name", "fleet", "--expires-in-days", "36501"],
        ["create", "--name", "fleet", "--name", "second"],
        ["revoke"], ["list", "--name", "fleet"],
        ["revoke", "--name", "fleet", "--scope", "switch"],
        ["list", "--format", "sh"], ["list", "unexpected"],
    ])
    func `invalid token arguments return usage before creating state`(_ arguments: [String]) async throws {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let result = try await fixture.run(arguments + ["--json"])
        #expect(result.exitCode == 64)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: Data(result.stdout.utf8))
        #expect(error.error == "invalid-request")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    }

    @Test
    func `create JSON reveals its token once with metadata and optional expiry`() async throws {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let result = try await fixture.run([
            "create", "--name", "fleet", "--expires-in-days", "2", "--json",
        ])
        #expect(result.exitCode == 0)
        let object = try Self.object(result)
        #expect(Set(object.keys) == ["schemaVersion", "name", "scopes", "createdAt", "expiresAt", "token"])
        let token = try #require(object["token"] as? String)
        #expect(token.hasPrefix("abt_"))
        #expect(result.stdout.components(separatedBy: token).count == 2)
        #expect(!result.stderr.contains(token))
        let stored = try #require(fixture.store.loadRecords().first)
        #expect(stored.digest == SwiftCryptoTokenHasher().digest(of: token))
        #expect(stored.expiresAt == fixture.now.addingTimeInterval(2 * 86400))
    }

    @Test
    func `list JSON exposes metadata without credentials and expiry follows the injected clock`() async throws {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let first = try await fixture.run(["create", "--name", "fleet"])
        let second = try await fixture.run(["create", "--name", "temporary", "--expires-in-days", "1"])
        #expect(first.exitCode == 0)
        #expect(second.exitCode == 0)
        for (offset, expired) in [(TimeInterval(86399), false), (TimeInterval(86400), true)] {
            let result = try await fixture.run(["list", "--json"], offset: offset)
            #expect(result.exitCode == 0)
            let object = try Self.object(result)
            #expect(Set(object.keys) == ["schemaVersion", "tokens"])
            let rows = try #require(object["tokens"] as? [[String: Any]])
            #expect(rows.count == 2)
            for row in rows {
                #expect(Set(row.keys) == ["name", "scopes", "createdAt", "expiresAt", "expired"])
            }
            #expect(rows.first { $0["name"] as? String == "fleet" }?["expired"] as? Bool == false)
            #expect(rows.first { $0["name"] as? String == "temporary" }?["expired"] as? Bool == expired)
            #expect(!result.stdout.contains("digest"))
            #expect(!result.stdout.contains("\"token\""))
            #expect(!result.stdout.contains("abt_"))
            #expect(!result.stdout.contains(fixture.root.path))
        }
    }

    @Test
    func `duplicate create and repeated revoke return stable failure codes without exposing credentials`()
        async throws
    {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let created = try await fixture.run(["create", "--name", "fleet"])
        #expect(created.exitCode == 0)
        let duplicate = try await fixture.run(["create", "--name", "fleet", "--json"])
        #expect(duplicate.exitCode == 1)
        #expect(try Self.object(duplicate)["error"] as? String == "token-exists")
        let revoked = try await fixture.run(["revoke", "--name", "fleet", "--json"])
        #expect(revoked.exitCode == 0)
        #expect(try fixture.store.loadRecords().isEmpty)
        let missing = try await fixture.run(["revoke", "--name", "fleet", "--json"])
        #expect(missing.exitCode == 1)
        #expect(try Self.object(missing)["error"] as? String == "unknown-token")
        for result in [duplicate, revoked, missing] {
            #expect(!result.stdout.contains(created.stdout))
            #expect(!result.stderr.contains(created.stdout))
        }
    }

    @Test
    func `unavailable stores produce a redacted error and unavailable exit code`() async throws {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let values = try TokenCLIFixture.values(["--json"])
        let result = await CodexBarCLI.tokensOutput(
            path: ["tokens", "list"], values: values, clock: TokenCLIClock(date: fixture.now))
        {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: "/Users/fixture-user/token-secret"])
        }
        #expect(result.exitCode == 69)
        #expect(try Self.object(result)["error"] as? String == "store-unavailable")
        #expect(!result.stdout.contains("fixture-user"))
        #expect(!result.stderr.contains("fixture-user"))
    }

    @Test(arguments: [
        (FileAPITokenStoreError.busy, "store-busy"),
        (FileAPITokenStoreError.full, "token-limit"),
    ])
    func `busy or full stores return a retryable exit without credentials`(
        failure: (FileAPITokenStoreError, String)) async throws
    {
        let fixture = TokenCLIFixture()
        defer { fixture.remove() }
        let result = try await CodexBarCLI.tokensOutput(
            path: ["tokens", "create"],
            values: TokenCLIFixture.values(["--name", "fleet", "--json"]),
            clock: TokenCLIClock(date: fixture.now))
        {
            throw failure.0
        }
        #expect(result.exitCode == 75)
        #expect(try Self.object(result)["error"] as? String == failure.1)
        #expect(!result.stdout.contains("abt_"))
        #expect(!result.stdout.contains("digest"))
    }

    private static func object(_ result: TokensCommandOutput) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    }
}

private struct TokenCLIFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let now = Date(timeIntervalSince1970: 1_792_842_000)
    var paths: AgentBarStatePaths {
        AgentBarStatePaths(root: self.root)
    }

    var store: FileAPITokenStore {
        FileAPITokenStore(paths: self.paths, hasher: SwiftCryptoTokenHasher())
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    static func values(_ arguments: [String]) throws -> ParsedValues {
        try CommandParser(signature: CommandSignature.describe(TokensOptions()).flattened()).parse(arguments: arguments)
    }

    func run(_ arguments: [String], offset: TimeInterval = 0) async throws -> TokensCommandOutput {
        let values: ParsedValues
        do {
            values = try Self.values(Array(arguments.dropFirst()))
        } catch {
            return CodexBarCLI.tokensParserError(output: .from(argv: ["tokens"] + arguments))
        }
        return await CodexBarCLI.tokensOutput(
            path: ["tokens", arguments[0]],
            values: values,
            clock: TokenCLIClock(date: self.now.addingTimeInterval(offset)),
            makeStore: { self.store })
    }
}

private struct TokenCLIClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct AccountConfigEditTests {
    @Test
    func `preview leaves bytes modification time and directory entries unchanged`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.url)
        let modified = try fixture.modified()
        let entries = try fixture.entries()
        let preview = try fixture.file.previewAnnotations(
            key: Self.key("codex-1"), patch: AccountAnnotationPatch(status: .disabled))
        #expect(!preview.applied)
        #expect(preview.changed)
        #expect(preview.before.status == .exhausted)
        #expect(preview.after.status == .disabled)
        #expect(preview.after.note == "private note")
        #expect(try Data(contentsOf: fixture.url) == before)
        #expect(try fixture.modified() == modified)
        #expect(try fixture.entries() == entries)
        #expect(!FileManager.default.fileExists(atPath: fixture.url.appendingPathExtension("lock").path))
    }

    @Test
    func `preview of a missing config creates nothing`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("config.json")
        let file = AgentBarConfigFile(url: url)
        #expect(throws: AccountConfigEditError.missingAccount) {
            try file.previewAnnotations(key: Self.key("codex-1"), patch: AccountAnnotationPatch(status: .disabled))
        }
        #expect(throws: AccountConfigEditError.invalidAnnotation) {
            try file.previewAnnotations(
                key: Self.key("codex-1"),
                patch: AccountAnnotationPatch(note: .set(String(repeating: "a", count: 513))))
        }
        #expect(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("lock").path))
    }

    @Test
    func `apply changes only requested account fields`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let change = try fixture.file.applyAnnotations(
            key: Self.key("codex-1"), patch: AccountAnnotationPatch(status: .disabled))
        #expect(change.applied)
        #expect(change.changed)
        #expect(change.before.status == .exhausted)
        #expect(change.before.expiresAt?.configText == "2026-10-24")
        #expect(change.before.note == "private note")
        #expect(change.after.status == .disabled)
        #expect(change.after.expiresAt?.configText == "2026-10-24")
        #expect(change.after.note == "private note")
        let saved = try fixture.text()
        #expect(saved.contains(#""status":"disabled""#))
        #expect(saved.contains(#""expiresAt":"2026-10-24""#))
        #expect(saved.contains(#""note":"private note""#))
        #expect(saved.contains(#""label":"One""#))
        #expect(saved.contains(#""desk":"a""#))
        #expect(saved.contains("not-a-date"))
        #expect(fixture.containsExactSecrets(saved))
        let active = try fixture.file.applyAnnotations(
            key: Self.key("codex-1"), patch: AccountAnnotationPatch(status: .active))
        #expect(active.after.status == .active)
        #expect(active.after.expiresAt?.configText == "2026-10-24")
        #expect(try fixture.text().contains(#""expiresAt":"2026-10-24""#))
    }

    @Test
    func `top level secrets and unknown values retain their exact bytes`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.file.applyAnnotations(
            key: Self.key("codex-2"), patch: AccountAnnotationPatch(note: .set("sibling note")))
        let saved = try fixture.text()
        #expect(fixture.containsExactSecrets(saved))
        #expect(saved.contains("sibling note"))
        #expect(saved.contains(#""note":"private note""#))
        #expect(saved.contains("1.000000000000000001"))
    }

    @Test
    func `unknown row source and credential values and sibling order survive`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.file.applyAnnotations(
            key: Self.key("codex-1"),
            patch: AccountAnnotationPatch(note: .set("updated note")))
        let saved = try fixture.text()
        #expect(saved.contains(#""region":"eu""#))
        #expect(saved.contains(#""future":[1,true,null]"#))
        #expect(saved.contains(#""desk":"a""#))
        #expect(saved.contains(#""hint":"not-secret""#))
        #expect(saved.contains("1.000000000000000001"))
        #expect(saved.contains(#""note":"updated note""#))
        let sibling = try #require(saved.range(of: "bbbbbbbb-0000-4000-8000-000000000002"))
        let edited = try #require(saved.range(of: "updated note"))
        #expect(sibling.lowerBound < edited.lowerBound)
        let rows = try fixture.accountRows()
        #expect(rows.map { $0["accountKey"] as? String } == ["codex-2", "codex-1"])
    }

    @Test
    func `clear removes the corresponding key`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let change = try fixture.file.applyAnnotations(
            key: Self.key("codex-1"),
            patch: AccountAnnotationPatch(expiresAt: .clear, note: .clear))
        #expect(change.applied)
        #expect(change.changed)
        #expect(change.after.status == .exhausted)
        #expect(change.after.expiresAt == nil)
        #expect(change.after.note == nil)
        let row = try #require(fixture.accountRows().first { $0["accountKey"] as? String == "codex-1" })
        #expect(row["expiresAt"] == nil)
        #expect(row["note"] == nil)
        #expect(row["status"] as? String == "exhausted")
        let source = try #require(row["source"] as? [String: Any])
        #expect(source["desk"] as? String == "a")
        let sibling = try #require(fixture.accountRows().first { $0["accountKey"] as? String == "codex-2" })
        #expect(sibling["expiresAt"] as? String == "not-a-date")
    }

    @Test
    func `a concurrent unrelated edit survives apply`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let patch = AccountAnnotationPatch(status: .disabled)
        let preview = try fixture.file.previewAnnotations(key: Self.key("codex-1"), patch: patch)
        #expect(preview.changed)
        #expect(!preview.applied)
        try fixture.file.update { $0["peers"] = Data(#"{"kept":true}"#.utf8) }
        _ = try fixture.file.applyAnnotations(
            key: Self.key("codex-2"), patch: AccountAnnotationPatch(note: .set("sibling note")))
        let committed = try fixture.file.applyAnnotations(key: Self.key("codex-1"), patch: patch)
        #expect(committed.applied)
        #expect(committed.changed)
        #expect(committed.before.status == .exhausted)
        #expect(committed.after.status == .disabled)
        let saved = try fixture.text()
        #expect(saved.contains(#"{"kept":true}"#))
        #expect(saved.contains("sibling note"))
        #expect(saved.contains(#""status":"disabled""#))
        #expect(fixture.containsExactSecrets(saved))
        let repeated = try fixture.file.applyAnnotations(key: Self.key("codex-1"), patch: patch)
        #expect(repeated.applied)
        #expect(!repeated.changed)
        #expect(repeated.before.status == .disabled)
        #expect(try fixture.text().contains(#"{"kept":true}"#))
    }

    @Test(arguments: Self.rejectedAccounts)
    func `missing duplicate and malformed account collections fail without writes`(_ accounts: String) throws {
        let fixture = try Fixture(accounts: accounts)
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.url)
        #expect(throws: AccountConfigEditError.self) {
            try fixture.file.applyAnnotations(
                key: Self.key("codex-1"), patch: AccountAnnotationPatch(status: .disabled))
        }
        #expect(try Data(contentsOf: fixture.url) == before)
    }

    @Test
    func `same key map edits and rebindings retain annotations`() throws {
        let fixture = try Fixture(accounts: Self.mapAccounts)
        defer { fixture.remove() }
        let rename = try Self.request([
            "map", "--key", "codex-1", "--account", "codex-managed:\(Self.codex1)", "--label", "Renamed",
        ])
        let mapped = try rename.mapping(in: fixture.file)
        #expect(mapped.status == .exhausted)
        #expect(mapped.note == "private note")
        #expect(mapped.expiresAt?.configText == "2026-10-24")
        #expect(mapped.credentialRef?.keychainAccount == "acct")
        try rename.apply(mapped, to: fixture.file)
        var saved = try fixture.text()
        #expect(saved.contains(#""label":"Renamed""#))
        #expect(saved.contains(#""status":"exhausted""#))
        #expect(saved.contains(#""expiresAt":"2026-10-24""#))
        #expect(saved.contains(#""note":"private note""#))
        #expect(saved.contains(#""desk":"a""#))
        #expect(saved.contains(#""hint":"not-secret""#))
        #expect(saved.contains(#""region":"eu""#))
        #expect(saved.contains("1.000000000000000001"))
        #expect(fixture.containsExactSecrets(saved))

        let rebind = try Self.request([
            "map", "--key", "codex-1", "--account", "claude-swap:2", "--label", "Claude",
        ])
        let rebound = try rebind.mapping(in: fixture.file)
        #expect(rebound.provider == .claude)
        #expect(rebound.status == .exhausted)
        #expect(rebound.note == "private note")
        #expect(rebound.expiresAt?.configText == "2026-10-24")
        #expect(rebound.credentialRef == nil)
        try rebind.apply(rebound, to: fixture.file)
        saved = try fixture.text()
        #expect(saved.contains(#""provider":"claude""#))
        #expect(saved.contains(#""kind":"claude-swap""#))
        #expect(saved.contains(#""id":"2""#))
        #expect(saved.contains(#""status":"exhausted""#))
        #expect(saved.contains(#""expiresAt":"2026-10-24""#))
        #expect(saved.contains(#""note":"private note""#))
        #expect(saved.contains(#""desk":"a""#))
        #expect(saved.contains(#""region":"eu""#))
        #expect(!saved.contains("keychainService"))
        #expect(!saved.contains("not-secret"))
        #expect(fixture.containsExactSecrets(saved))
        let loaded = try fixture.file.load()
        let account = try #require(loaded.config.accounts.first { $0.accountKey == Self.key("codex-1") })
        #expect(account.provider == .claude)
        #expect(account.source == AccountSourceRef(kind: .claudeSwap, id: "2"))
        #expect(account.status == .exhausted)
        #expect(account.note == "private note")
        #expect(account.credentialRef == nil)
    }

    @Test
    func `an identical patch reports changed false`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let expiry = try AccountExpiry(parsing: "2026-10-24")
        let patch = AccountAnnotationPatch(status: .exhausted, expiresAt: .set(expiry), note: .set("private note"))
        let change = try fixture.file.applyAnnotations(key: Self.key("codex-1"), patch: patch)
        #expect(change.applied)
        #expect(!change.changed)
        #expect(change.before.status == .exhausted)
        #expect(change.after.expiresAt?.wireText == expiry.wireText)
        #expect(change.after.note == "private note")
        let saved = try fixture.text()
        #expect(saved.contains(#""expiresAt":"2026-10-24""#))
        #expect(saved.contains(#""note":"private note""#))
        let rendered = try #require(String(bytes: AgentBarJSON.encoder().encode(change), encoding: .utf8))
        #expect(rendered.contains(#""note":"[redacted]""#))
        #expect(!rendered.contains("private note"))
        #expect(fixture.containsExactSecrets(saved))
    }

    @Test
    func `config persistence remains private`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        _ = try fixture.file.applyAnnotations(
            key: Self.key("codex-1"), patch: AccountAnnotationPatch(note: .set("zqx-private-note")))
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let saved = try fixture.text()
        #expect(saved.contains("zqx-private-note"))
        let loaded = try fixture.file.load().config.accounts.first { $0.accountKey == Self.key("codex-1") }
        #expect(loaded?.note == "zqx-private-note")
    }

    @Test
    func `invalid annotation input is rejected instead of repaired`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let before = try Data(contentsOf: fixture.url)
        let rejected = [
            String(repeating: "a", count: 513),
            "zqx-private-note\nmore",
            "   ",
            "zqx-private-note\u{202E}",
        ]
        for note in rejected {
            #expect(throws: AccountConfigEditError.invalidAnnotation) {
                try fixture.file.applyAnnotations(
                    key: Self.key("codex-1"), patch: AccountAnnotationPatch(note: .set(note)))
            }
        }
        #expect(try Data(contentsOf: fixture.url) == before)
        let loaded = try AgentBarConfigLoader.decode(before)
        #expect(loaded.config.accounts.first { $0.accountKey == Self.key("codex-1") }?.note == "private note")
    }

    private static let codex1 = "aaaaaaaa-0000-4000-8000-000000000001"

    /// Map reads through the config loader, which fail-closes an invalid sibling expiry.
    private static let mapAccounts = """
    [{"accountKey":"codex-2","provider":"codex","label":"Two",\
    "source":{"kind":"codex-managed","id":"bbbbbbbb-0000-4000-8000-000000000002","region":"eu"},\
    "future":[1,true,null]},\
    {"accountKey":"codex-1","provider":"codex","label":"One",\
    "source":{"kind":"codex-managed","id":"aaaaaaaa-0000-4000-8000-000000000001","desk":"a"},\
    "credentialRef":{"keychainService":"svc","keychainAccount":"acct","hint":"not-secret"},\
    "status":"exhausted","expiresAt":"2026-10-24","note":"private note",\
    "custom":{"n":1.000000000000000001}}]
    """

    private static let accounts = """
    [{"accountKey":"codex-2","provider":"codex","label":"Two",\
    "source":{"kind":"codex-managed","id":"bbbbbbbb-0000-4000-8000-000000000002","region":"eu"},\
    "expiresAt":"not-a-date","future":[1,true,null]},\
    {"accountKey":"codex-1","provider":"codex","label":"One",\
    "source":{"kind":"codex-managed","id":"aaaaaaaa-0000-4000-8000-000000000001","desk":"a"},\
    "credentialRef":{"keychainService":"svc","keychainAccount":"acct","hint":"not-secret"},\
    "status":"exhausted","expiresAt":"2026-10-24","note":"private note",\
    "custom":{"n":1.000000000000000001}}]
    """

    private static let rejectedAccounts = [
        "[]",
        #"{"accountKey":"codex-1"}"#,
        #"["codex-1"]"#,
        #"[{"provider":"codex"}]"#,
        #"[{"accountKey":"codex-1","provider":"codex","label":"One","source":{"kind":"codex-managed","id":"one"}},"#
            +
            #"{"accountKey":"codex-1","provider":"codex","label":"Two","source":{"kind":"codex-managed","id":"two"}}]"#,
    ]

    private static func key(_ raw: String) -> AccountKey {
        AccountKey(rawValue: raw)!
    }

    private static func request(_ arguments: [String]) throws -> AccountsCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts"] + arguments)
        return try AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }

    private struct Fixture {
        let root: URL
        let url: URL
        let providers = #"[{"id":"opencodego","apiKey":"fixture-secret","n":1.000000000000000001}]"#
        let unrelated = #"{"number":1.000000000000000001,"nested":[true,null]}"#

        init(accounts: String = AccountConfigEditTests.accounts) throws {
            self.root = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            self.url = self.root.appendingPathComponent("config.json")
            let json = """
            {"version":1,"providers":\(self.providers),"unrelated":\(self.unrelated),\
            "machine":{"id":"mini"},"accounts":\(accounts)}
            """
            try Data(json.utf8).write(to: self.url)
        }

        var file: AgentBarConfigFile {
            AgentBarConfigFile(url: self.url)
        }

        func remove() { try? FileManager.default.removeItem(at: self.root) }

        func text() throws -> String { try String(contentsOf: self.url, encoding: .utf8) }

        func modified() throws -> Date {
            let attributes = try FileManager.default.attributesOfItem(atPath: self.url.path)
            return try #require(attributes[.modificationDate] as? Date)
        }

        func entries() throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil)
                .map(\.lastPathComponent).sorted()
        }

        func accountRows() throws -> [[String: Any]] {
            let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: self.url)) as? [String: Any])
            return try #require(root["accounts"] as? [[String: Any]])
        }

        func containsExactSecrets(_ saved: String) -> Bool {
            saved.contains(self.providers) && saved.contains(self.unrelated)
        }
    }
}

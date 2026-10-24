import Foundation
import Testing
@testable import AgentBarKit

struct AccountAnnotationCodingTests {
    @Test
    func `old mappings decode with absent annotations`() throws {
        let loaded = try Self.load(Self.account())
        let account = try #require(loaded.config.accounts.first)
        #expect(Self.annotationIssues(loaded.issues).isEmpty)
        #expect(account.status == nil)
        #expect(account.expiresAt == nil)
        #expect(account.note == nil)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let accounts = try Self.accountsObject(encoded)
        #expect(accounts["status"] == nil)
        #expect(accounts["expiresAt"] == nil)
        #expect(accounts["note"] == nil)
        let again = try AgentBarConfigLoader.decode(encoded)
        #expect(again.config.accounts.first?.status == nil)
        #expect(again.config.accounts.first?.note == nil)
        #expect(Self.annotationIssues(again.issues).isEmpty)
    }

    @Test(arguments: [AccountStatus.active, .exhausted, .disabled])
    func `each valid status round trips`(_ status: AccountStatus) throws {
        let loaded = try Self.load(Self.account(status: "\"\(status.rawValue)\""))
        #expect(Self.annotationIssues(loaded.issues).isEmpty)
        #expect(loaded.config.accounts.first?.status == status)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let again = try AgentBarConfigLoader.decode(encoded)
        #expect(again.config.accounts.first?.status == status)
        #expect(Self.annotationIssues(again.issues).isEmpty)
        #expect(try Self.accountsObject(encoded)["status"] as? String == status.rawValue)
    }

    @Test
    func `missing and null annotations leave the account unrestricted`() throws {
        let missing = try Self.load(Self.account())
        let nulled = try Self.load(Self.account(status: "null", expires: "null", note: "null"))
        for loaded in [missing, nulled] {
            let account = try #require(loaded.config.accounts.first)
            #expect(account.status == nil)
            #expect(account.expiresAt == nil)
            #expect(account.note == nil)
            #expect(!loaded.issues.contains { $0.path.hasPrefix("accounts[0]") })
        }
        let trimmed = try Self.load(Self.account(note: "\"  kept note  \""))
        #expect(Self.annotationIssues(trimmed.issues).isEmpty)
        #expect(trimmed.config.accounts.first?.note == "kept note")
        #expect(trimmed.config.accounts.first?.status == nil)
    }

    @Test(arguments: Self.failures)
    func `invalid annotation fields keep stable paths and do not echo values`(_ failure: Failure) throws {
        let loaded = try Self.load(Self.account(
            status: failure.field == "status" ? failure.json : nil,
            expires: failure.field == "expiresAt" ? failure.json : nil,
            note: failure.field == "note" ? failure.json : nil))
        let account = try #require(loaded.config.accounts.first)
        #expect(loaded.config.accounts.count == 1)
        #expect(account.label == "Codex")
        let issue = try #require(loaded.issues.first { $0.path == "accounts[0].\(failure.field)" })
        #expect(issue.code == failure.code)
        #expect(issue.severity == (failure.disables ? .error : .warning))
        #expect(account.status == (failure.disables ? .disabled : nil))
        if failure.field == "note" {
            #expect(account.note == nil)
        }
        let rendered = try #require(String(bytes: AgentBarJSON.encoder().encode(loaded.issues), encoding: .utf8))
        #expect(!rendered.contains(failure.secret))
        #expect(!issue.detail.contains(failure.secret))
        #expect(!issue.path.contains(failure.secret))
    }

    @Test
    func `invalid status or expiry keeps the mapping and disables it`() throws {
        let status = try Self.load(Self.account(
            status: "\"zqx-status-secret\"", expires: "\"2026-10-24\""))
        #expect(status.config.accounts.count == 1)
        #expect(status.config.accounts.first?.status == .disabled)
        #expect(status.config.accounts.first?.expiresAt?.configText == "2026-10-24")
        #expect(status.issues.contains { $0.path == "accounts[0].status" && $0.code == .unknownValue })

        let expiry = try Self.load(Self.account(status: "\"exhausted\"", expires: "\"2026-02-30\""))
        #expect(expiry.config.accounts.count == 1)
        #expect(expiry.config.accounts.first?.status == .disabled)
        #expect(expiry.config.accounts.first?.expiresAt == nil)
        #expect(expiry.issues.contains {
            $0.path == "accounts[0].expiresAt" && $0.code == .invalidValue && $0.severity == .error
        })
        let rendered = try #require(String(bytes: AgentBarJSON.encoder().encode(expiry.issues), encoding: .utf8))
        #expect(!rendered.contains("2026-02-30"))

        let both = try Self.load(Self.account(status: "1", expires: "\"zqx-expiry-secret\""))
        #expect(both.config.accounts.first?.status == .disabled)
        #expect(both.issues.filter { $0.path.hasPrefix("accounts[0]") }.count == 2)
    }

    @Test
    func `invalid note is omitted without disabling an otherwise valid account`() throws {
        let loaded = try Self.load(Self.account(
            status: "\"exhausted\"",
            expires: "\"2026-10-24\"",
            note: "\"zqx-note-secret\\nmore\""))
        let account = try #require(loaded.config.accounts.first)
        #expect(account.status == .exhausted)
        #expect(account.expiresAt?.instant == Self.utc(2026, 10, 25))
        #expect(account.note == nil)
        #expect(loaded.issues.contains {
            $0.path == "accounts[0].note" && $0.code == .invalidValue && $0.severity == .warning
        })
        #expect(!loaded.issues.contains { $0.severity == .error })
        let rendered = try #require(String(bytes: AgentBarJSON.encoder().encode(loaded.issues), encoding: .utf8))
        #expect(!rendered.contains("zqx-note-secret"))
    }

    @Test
    func `programmatic validation agrees with JSON decoding`() throws {
        let note = String(repeating: "n", count: 513)
        let expiry = try AccountExpiry(parsing: "2026-10-24")
        var config = AgentBarConfig.default
        config.machine = try MachineConfig(id: #require(MachineID(rawValue: "mini")))
        config.accounts = [Self.mapping(status: .exhausted, expiresAt: expiry, note: note)]
        let validated = AgentBarConfigLoader.validate(config)
        let decoded = try Self.load(Self.account(
            status: "\"exhausted\"", expires: "\"2026-10-24\"", note: "\"\(note)\""))
        #expect(validated.config.accounts.first?.status == .exhausted)
        #expect(validated.config.accounts.first?.note == nil)
        #expect(validated.config.accounts.first?.expiresAt?.configText == "2026-10-24")
        #expect(decoded.config.accounts.first?.status == validated.config.accounts.first?.status)
        #expect(decoded.config.accounts.first?.note == nil)
        #expect(decoded.config.accounts.first?.expiresAt?.wireText == expiry.wireText)
        let validatedIssue = try #require(validated.issues.first { $0.path == "accounts[0].note" })
        let decodedIssue = try #require(decoded.issues.first { $0.path == "accounts[0].note" })
        #expect(validatedIssue.code == .outOfRange)
        #expect(decodedIssue.code == validatedIssue.code)
        #expect(decodedIssue.severity == validatedIssue.severity)
        #expect(decodedIssue.detail == validatedIssue.detail)
        #expect(!validatedIssue.detail.contains(note))

        let stable = AgentBarConfigLoader.validate(decoded.config)
        #expect(stable.config.accounts.first?.status == .exhausted)
        #expect(stable.config.accounts.first?.note == nil)
        #expect(!stable.issues.contains { $0.path.hasPrefix("accounts") })
    }

    @Test
    func `maximum note length and byte count succeed and one more fails`() throws {
        let scalars = String(repeating: "a", count: 512)
        let bytes = String(repeating: "\u{10000}", count: 512)
        #expect(bytes.unicodeScalars.count == 512)
        #expect(bytes.utf8.count == 2048)
        for note in [scalars, bytes] {
            let loaded = try Self.load(Self.account(status: "\"active\"", note: "\"\(note)\""))
            #expect(Self.annotationIssues(loaded.issues).isEmpty)
            #expect(loaded.config.accounts.first?.note == note)
            #expect(loaded.config.accounts.first?.status == .active)
        }
        let tooManyScalars = String(repeating: "a", count: 513)
        let tooManyBytes = String(repeating: "\u{10000}", count: 513)
        for note in [tooManyScalars, tooManyBytes] {
            let loaded = try Self.load(Self.account(note: "\"\(note)\""))
            #expect(loaded.config.accounts.first?.note == nil)
            #expect(loaded.config.accounts.first?.status == nil)
            #expect(loaded.issues.contains { $0.path == "accounts[0].note" && $0.code == .outOfRange })
            let rendered = try #require(String(bytes: AgentBarJSON.encoder().encode(loaded.issues), encoding: .utf8))
            #expect(!rendered.contains(note))
        }
    }

    @Test
    func `unknown nested keys survive account edits`() throws {
        let codex2 = "bbbbbbbb-0000-4000-8000-000000000002"
        let codex1 = "aaaaaaaa-0000-4000-8000-000000000001"
        let original = """
        [{"accountKey":"codex-2","provider":"codex","label":"Two",\
        "source":{"kind":"codex-managed","id":"\(codex2)","region":"eu"},"future":[1,true,null]},\
        {"accountKey":"codex-1","provider":"codex","label":"One",\
        "source":{"kind":"codex-managed","id":"\(codex1)","desk":"a"},\
        "credentialRef":{"keychainService":"svc","keychainAccount":"acct","hint":"not-secret"},\
        "status":"active","note":"keep me","custom":{"n":1.000000000000000001}}]
        """
        let data = Data(original.utf8)
        let renamed = try AccountConfigEditor.mapAccount(
            in: data,
            key: key("codex-1"),
            provider: .codex,
            source: AccountSourceRef(kind: .codexManaged, id: codex1),
            label: "Renamed")
        let text = try #require(String(bytes: renamed, encoding: .utf8))
        #expect(text.contains(#""region":"eu""#))
        #expect(text.contains(#""future":[1,true,null]"#))
        #expect(text.contains(#""desk":"a""#))
        #expect(text.contains(#""hint":"not-secret""#))
        #expect(text.contains("1.000000000000000001"))
        #expect(text.contains(#""note":"keep me""#))
        #expect(text.contains(#""status":"active""#))
        #expect(text.contains(#""label":"Renamed""#))
        let first = try #require(text.range(of: codex2))
        let second = try #require(text.range(of: "Renamed"))
        #expect(first.lowerBound < second.lowerBound)

        let annotated = try AccountConfigEditor.annotations(
            in: renamed,
            key: key("codex-1"),
            patch: AccountAnnotationPatch(status: .disabled),
            applied: true)
        let saved = try #require(String(bytes: annotated.accountsJSON, encoding: .utf8))
        #expect(saved.contains(#""status":"disabled""#))
        #expect(saved.contains("1.000000000000000001"))
        #expect(saved.contains(#""desk":"a""#))
        #expect(saved.contains(#""hint":"not-secret""#))
        #expect(saved.contains(#""note":"keep me""#))
        #expect(saved.contains(#""region":"eu""#))
        #expect(annotated.change.changed)
        #expect(annotated.change.after.status == .disabled)
        #expect(annotated.change.after.note == "keep me")
    }

    /// Default chains mention accounts this fixture does not map. Those warnings are not annotation issues.
    private static func annotationIssues(_ issues: [PolicyIssue]) -> [PolicyIssue] {
        issues.filter { $0.path.hasPrefix("accounts") }
    }

    private static func load(_ json: String) throws -> AgentBarConfigLoader.Loaded {
        try AgentBarConfigLoader.decode(Data(json.utf8))
    }

    private static func account(status: String? = nil, expires: String? = nil, note: String? = nil) -> String {
        var fields = [
            #""accountKey":"codex-1""#,
            #""provider":"codex""#,
            #""label":"Codex""#,
            #""source":{"kind":"codex-managed","id":"account-1"}"#,
        ]
        if let status { fields.append("\"status\":\(status)") }
        if let expires { fields.append("\"expiresAt\":\(expires)") }
        if let note { fields.append("\"note\":\(note)") }
        return #"{"machine":{"id":"mini"},"accounts":[{\#(fields.joined(separator: ","))}]}"#
    }

    private static func accountsObject(_ data: Data) throws -> [String: Any] {
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let accounts = try #require(root["accounts"] as? [[String: Any]])
        return try #require(accounts.first)
    }

    private static func mapping(
        status: AccountStatus?, expiresAt: AccountExpiry?, note: String?) -> AccountMapping
    {
        AccountMapping(
            accountKey: key("codex-1"),
            provider: .codex,
            label: "Codex",
            source: AccountSourceRef(kind: .codexManaged, id: "account-1"),
            status: status,
            expiresAt: expiresAt,
            note: note)
    }

    private static func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    struct Failure: Sendable {
        let field: String
        let json: String
        let code: PolicyIssueCode
        let disables: Bool
        let secret: String
    }

    static let failures: [Failure] = [
        Failure(
            field: "status",
            json: "\"zqx-status-secret\"",
            code: .unknownValue,
            disables: true,
            secret: "zqx-status-secret"),
        Failure(
            field: "status",
            json: "{\"leak\":\"zqx-status-secret\"}",
            code: .invalidType,
            disables: true,
            secret: "zqx-status-secret"),
        Failure(
            field: "expiresAt",
            json: "\"zqx-expiry-secret\"",
            code: .invalidValue,
            disables: true,
            secret: "zqx-expiry-secret"),
        Failure(
            field: "expiresAt",
            json: "{\"leak\":\"zqx-expiry-secret\"}",
            code: .invalidType,
            disables: true,
            secret: "zqx-expiry-secret"),
        Failure(
            field: "note",
            json: "\"zqx-note-secret\\nmore\"",
            code: .invalidValue,
            disables: false,
            secret: "zqx-note-secret"),
        Failure(
            field: "note",
            json: "\"zqx-bidi-secret\\u202E\"",
            code: .invalidValue,
            disables: false,
            secret: "zqx-bidi-secret"),
        Failure(
            field: "note",
            json: "\"zqx-line-secret\\u2028\"",
            code: .invalidValue,
            disables: false,
            secret: "zqx-line-secret"),
        Failure(
            field: "note",
            json: "{\"leak\":\"zqx-note-secret\"}",
            code: .invalidType,
            disables: false,
            secret: "zqx-note-secret"),
    ]
}

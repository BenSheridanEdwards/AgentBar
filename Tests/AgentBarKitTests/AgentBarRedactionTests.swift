import AgentBarKit
import Foundation
import Testing

struct AgentBarRedactionTests {
    static let uuid = "a12b3456-7890-4abc-8def-1234567890ab"
    static let scrubCases: [(String, String)] = [
        ("fixture.person@example.test", "[redacted-email]"),
        ("Contact fixture+bot@example.test today", "Contact [redacted-email] today"),
        ("/Users/fixture-user/x", "~/x"),
        ("/Users/fixture user/x", "~/x"),
        ("/Users/fixture user", "~"),
        ("/home/fixture'user/x", "~/x"),
        ("/Users/fixture.person@example.test/x", "~/x"),
        ("file:///Users/fixture-user", "~"),
        ("/home/fixture-user", "~"),
        ("file:///home/fixture-user/x", "~/x"),
        ("/var/root", "~"),
        ("file:///var/root/x", "~/x"),
        ("Read /Users/fixture-user/x then /home/another/y", "Read ~/x then ~/y"),
        ("abt_" + String(repeating: "a", count: 43), "[redacted-token]"),
        ("abt_" + String(repeating: "a", count: 20), "[redacted-token]"),
        ("sk-ant-fixture-secret", "[redacted-token]"),
        ("sk-" + String(repeating: "a", count: 16), "[redacted-token]"),
        ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.fixture-signature", "[redacted-token]"),
        ("Bearer xyz", "[redacted-token]"),
        ("Authorization: Bearer\txyz", "Authorization: [redacted-token]"),
        ("🤖 Bearer xyz and abt_" + String(repeating: "a", count: 20), "🤖 [redacted-token] and [redacted-token]"),
        (String(repeating: "A", count: 32), "[redacted-token]"),
        (String(repeating: "aB0+/=_-", count: 4), "[redacted-token]"),
        ("before " + String(repeating: "A", count: 40) + " after", "before [redacted-token] after"),
    ]

    @Test(arguments: Self.scrubCases)
    func `identity and token patterns are scrubbed`(input: String, expected: String) {
        #expect(AgentBarRedaction.scrub(input) == expected)
    }

    @Test(arguments: [
        "Agent Bar fixture",
        "abt_" + String(repeating: "a", count: 19),
        "sk-" + String(repeating: "a", count: 15),
        String(repeating: "A", count: 31),
        Self.uuid,
        Self.uuid.uppercased(),
        "id (" + Self.uuid + ")",
        "codex-managed:" + Self.uuid,
        "claude-swap:2",
        "grok-system:live",
        "opencodego-ambient:default",
    ])
    func `ordinary text short token fragments and canonical identifiers survive`(_ value: String) {
        #expect(AgentBarRedaction.scrub(value) == value)
    }

    @Test func `native opaque account ID survives only its structured identity field`() {
        let identifier = "claude-code:" + String(repeating: "a", count: 64)
        #expect(AgentBarRedaction.accountID(identifier) == identifier)
        #expect(AgentBarRedaction.scrub(identifier) == "claude-code:[redacted-token]")
    }

    @Test(arguments: AccountSourceKind.allCases, [Self.uuid, "2", "9999", "live", "default"])
    func `canonical account identifiers survive at any depth`(_ source: AccountSourceKind, _ suffix: String) throws {
        let identifier = "\(source.rawValue):\(suffix)"
        #expect(AgentBarRedaction.accountID(identifier) == identifier)
        let json = ["future": [["current": ["accountId": identifier]]]]
        let data = try AgentBarJSON.encodeRedacted(json)
        #expect(try AgentBarJSON.decoder().decode([String: [[String: [String: String]]]].self, from: data) == json)
    }

    @Test(arguments: [
        "ben@x.io", "chatgpt-acct-123", "", Self.uuid, "codex-managed:fixture", "claude-swap:12345",
        "token-account:" + String(repeating: "a", count: 64),
        "codex-managed:" + String(repeating: "b", count: 64),
        "unknown:live", "codex-system:LIVE", "codex-system:live\n", " codex-system:live",
        "codex-managed:" + Self.uuid.uppercased(),
        "codex-managed:" + Self.uuid + "/extra",
    ])
    func `noncanonical account identifiers are replaced at any depth`(_ value: String) throws {
        #expect(AgentBarRedaction.accountID(value) == "redacted")
        let data = try AgentBarJSON.encodeRedacted(["future": [["current": ["accountId": value]]]])
        let decoded = try AgentBarJSON.decoder().decode([String: [[String: [String: String]]]].self, from: data)
        #expect(decoded == ["future": [["current": ["accountId": "redacted"]]]])
    }

    @Test(arguments: [
        "🤖",
        "https://example.test/avatar.png",
        "data:image/png;base64," + String(repeating: "A", count: 64),
    ])
    func `validated avatars are preserved without token scrubbing`(_ avatar: String) throws {
        let value = ["agents": [["avatar": avatar]]]
        let data = try AgentBarJSON.encodeRedacted(value)
        #expect(try AgentBarJSON.decoder().decode([String: [[String: String]]].self, from: data) == value)
    }

    @Test(arguments: [false, true])
    func `only switch environment home fields have an explicit preservation exception`(_ preserves: Bool) throws {
        let path = "/Users/fixture-user/x"
        let value = [
            "env": ["CODEX_HOME": path, "GROK_HOME": path, "HOME": path],
            "future": ["CODEX_HOME": path, "detail": path],
        ]
        let data = try AgentBarJSON.encodeRedacted(
            value,
            policy: .init(preservesSwitchEnvironment: preserves))
        let decoded = try AgentBarJSON.decoder().decode([String: [String: String]].self, from: data)
        #expect(decoded["env"]?["CODEX_HOME"] == (preserves ? path : "~/x"))
        #expect(decoded["env"]?["GROK_HOME"] == (preserves ? path : "~/x"))
        #expect(decoded["env"]?["HOME"] == "~/x")
        #expect(decoded["future"] == ["CODEX_HOME": "~/x", "detail": "~/x"])
    }

    @Test func `switch preservation does not exempt nested lookalike fields`() throws {
        let value = ["future": ["env": ["CODEX_HOME": "/Users/fixture-user/x"]]]
        let data = try AgentBarJSON.encodeRedacted(value, policy: .init(preservesSwitchEnvironment: true))
        let decoded = try AgentBarJSON.decoder().decode([String: [String: [String: String]]].self, from: data)
        #expect(decoded == ["future": ["env": ["CODEX_HOME": "~/x"]]])
    }

    @Test func `all free text and future fields share the same recursive scrubber`() throws {
        let text = "fixture.person@example.test /Users/fixture-user/x Bearer xyz"
        let expected = "[redacted-email] ~/x [redacted-token]"
        let value = ["future": [["label": text, "error": text, "currentTask": text, "handoffFrom": text]]]
        let data = try AgentBarJSON.encodeRedacted(value)
        let decoded = try AgentBarJSON.decoder().decode([String: [[String: String]]].self, from: data)
        #expect(decoded == [
            "future": [["label": expected, "error": expected, "currentTask": expected, "handoffFrom": expected]],
        ])
    }

    @Test func `root arrays and scalar string values are redacted`() throws {
        let array = try AgentBarJSON.encodeRedacted(["fixture.person@example.test", "/home/fixture-user/x"])
        #expect(try AgentBarJSON.decoder().decode([String].self, from: array) == ["[redacted-email]", "~/x"])
        let scalar = try AgentBarJSON.encodeRedacted("fixture.person@example.test")
        #expect(try AgentBarJSON.decoder().decode(String.self, from: scalar) == "[redacted-email]")
    }

    @Test func `redaction leaves object keys intact and is idempotent`() throws {
        let data = try AgentBarJSON.encoder().encode(["fixture.person@example.test": "fixture.person@example.test"])
        let first = try AgentBarRedaction.redact(json: data)
        #expect(try AgentBarJSON.decoder().decode([String: String].self, from: first) == [
            "fixture.person@example.test": "[redacted-email]",
        ])
        #expect(try AgentBarRedaction.redact(json: first) == first)
    }

    @Test func `malformed JSON fails without producing a partial document`() {
        #expect(throws: (any Error).self) {
            try AgentBarRedaction.redact(json: Data(#"{"detail":"fixture.person@example.test""#.utf8))
        }
    }
}

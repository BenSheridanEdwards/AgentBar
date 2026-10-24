import Foundation

/// The shared identity policy for Agent Bar JSON, independent of its transport.
public enum AgentBarRedaction: Sendable {
    public struct Policy: Sendable {
        public var preservesSwitchEnvironment: Bool

        public init(preservesSwitchEnvironment: Bool = false) {
            self.preservesSwitchEnvironment = preservesSwitchEnvironment
        }

        public static let standard = Policy()
    }

    private static let uuidPattern = #"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#
    private static let canonicalUUID = Self.expression("(?i)\\A" + Self.uuidPattern + "\\z")
    private static let canonicalAccount = Self.expression(
        #"\A(?:codex-managed|codex-system|claude-swap|token-account|grok-managed|grok-system|opencodego-ambient):"#
            + "(?:" + Self.uuidPattern + #"|[0-9]{1,4}|live|default)\z"#)
    private static let email = Self.expression(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    private static let home = Self.expression(
        #"(?:file://)?(?:/(?:Users|home)/[^/\r\n]+|/var/root(?=/|$|[\s"'<>:,;()\[\]{}]))"#)
    private static let token = Self.expression(
        #"(?i:Bearer)\s+\S+|abt_[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9_-]{16,}"#
            + #"|eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|[A-Za-z0-9+/=_-]{32,}"#)

    /// Scrubs free text while retaining canonical UUIDs and the suffix of a home path.
    public static func scrub(_ text: String) -> String {
        // A home component may contain spaces, quotes or an email. Consume it before the email rule;
        // conservatively remove a terminal component through the end of its line rather than leak a suffix.
        let withoutHomes = Self.replace(Self.home, in: text, with: "~")
        let withoutEmails = Self.replace(Self.email, in: withoutHomes, with: "[redacted-email]")
        var result = withoutEmails
        // Work backwards so ranges remain valid as tokens change length. UUIDs are opaque Agent Bar identifiers.
        for match in Self.token.matches(
            in: withoutEmails,
            range: NSRange(withoutEmails.startIndex..., in: withoutEmails))
            .reversed()
        {
            guard let range = Range(match.range, in: result) else { continue }
            let candidate = String(result[range])
            guard !Self.matches(Self.canonicalUUID, candidate) else { continue }
            result.replaceSubrange(range, with: "[redacted-token]")
        }
        return result
    }

    /// Only generated Agent Bar account identifiers may cross the JSON boundary.
    public static func accountID(_ raw: String) -> String {
        self.matches(self.canonicalAccount, raw) ? raw : "redacted"
    }

    /// Walk every string value, including fields added by future DTOs. Schema keys remain unchanged.
    public static func redact(json: Data, policy: Policy = .standard) throws -> Data {
        let tree = try AgentBarJSON.decoder().decode(ConfigJSON.self, from: json)
        return try AgentBarJSON.encoder().encode(Self.redact(tree, path: [], policy: policy))
    }

    private static func redact(_ value: ConfigJSON, path: [String], policy: Policy) -> ConfigJSON {
        switch value {
        case let .string(text):
            if path.last == "accountId" { return .string(Self.accountID(text)) }
            if path.last == "avatar" { return value }
            if policy.preservesSwitchEnvironment,
               path == ["env", "CODEX_HOME"] || path == ["env", "GROK_HOME"]
            {
                return value
            }
            return .string(Self.scrub(text))
        case let .array(values):
            // An array element is not an env object, even if a future field reuses its name.
            return .array(values.map { Self.redact($0, path: path + ["[]"], policy: policy) })
        case let .object(values):
            return .object(Dictionary(uniqueKeysWithValues: values.map { key, child in
                (key, Self.redact(child, path: path + [key], policy: policy))
            }))
        default:
            return value
        }
    }

    private static func expression(_ pattern: String) -> NSRegularExpression {
        // Patterns are constants owned by this policy; an invalid one must never silently disable redaction.
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            preconditionFailure("Invalid Agent Bar redaction pattern")
        }
        return expression
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replace(
        _ expression: NSRegularExpression,
        in text: String,
        with replacement: String) -> String
    {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }
}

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
        #"\A(?:(?:codex-managed|codex-system|claude-swap|claude-code|token-account|"#
            + #"grok-managed|grok-system|opencodego-ambient):"#
            + "(?:" + Self.uuidPattern + #"|[0-9]{1,4}|live|default)|claude-code:[0-9a-f]{64})\z"#)
    private static let email = Self.expression(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    private static let home = Self.expression(
        #"(?:file://)?(?:/(?:Users|home)/[^/\r\n]+|/var/root(?=/|$|[\s"'<>:,;()\[\]{}]))"#)
    private static let explicitTokenPattern =
        #"(?i:Bearer)\s+\S+|abt_[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9_-]{16,}"#
            + #"|eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#
    private static let explicitToken = Self.expression(Self.explicitTokenPattern)
    private static let token = Self.expression(Self.explicitTokenPattern + #"|[A-Za-z0-9+/=_-]{32,}"#)

    private enum IdentifierKind {
        case machine, account, agent, qualifiedAgent
    }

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

    private static func redact(
        _ value: ConfigJSON,
        path: [String],
        policy: Policy,
        identifier: IdentifierKind? = nil) -> ConfigJSON
    {
        switch value {
        case let .string(text):
            if path.last == "accountId" { return .string(Self.accountID(text)) }
            if path.last == "avatar" { return value }
            if policy.preservesSwitchEnvironment,
               path == ["env", "CODEX_HOME"] || path == ["env", "GROK_HOME"]
            {
                return value
            }
            if let identifier, let preserved = Self.identifier(text, kind: identifier) {
                return .string(preserved)
            }
            return .string(Self.scrub(text))
        case let .array(values):
            // An array element is not an env object, even if a future field reuses its name.
            return .array(values.map {
                Self.redact($0, path: path + ["[]"], policy: policy, identifier: identifier)
            })
        case let .object(values):
            return .object(Dictionary(uniqueKeysWithValues: values.map { key, child in
                (key, Self.redact(
                    child,
                    path: path + [key],
                    policy: policy,
                    identifier: Self.identifierKind(for: key, in: values)))
            }))
        default:
            return value
        }
    }

    private static func identifierKind(for key: String, in object: [String: ConfigJSON]) -> IdentifierKind? {
        switch key {
        case "machine", "measuredBy": .machine
        case "accountKey": .account
        case "agentId": .agent
        case "inUseBy": .qualifiedAgent
        case "id":
            // A generic provider id is not an Agent Bar identifier. Only the Agent DTO owns this exception.
            ["name", "origin", "machine", "role", "executor", "lastHeartbeat", "expiresAt"]
                .allSatisfy { object[$0] != nil } ? .agent : nil
        default: nil
        }
    }

    /// Valid typed identifiers can exceed the free-text heuristic's 32-character threshold.
    /// Explicit secret formats still become a schema-valid placeholder, including within qualified references.
    private static func identifier(_ text: String, kind: IdentifierKind) -> String? {
        if case .qualifiedAgent = kind {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let machine = Self.identifier(String(parts[0]), kind: .machine),
                  let agent = Self.identifier(String(parts[1]), kind: .agent)
            else { return nil }
            return "\(machine)/\(agent)"
        }
        let valid = switch kind {
        case .machine: MachineID(rawValue: text) != nil
        case .account: AccountKey(rawValue: text) != nil
        case .agent: AgentID(rawValue: text) != nil
        case .qualifiedAgent: false
        }
        guard valid else { return nil }
        return Self.matches(Self.explicitToken, text) ? "redacted" : text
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

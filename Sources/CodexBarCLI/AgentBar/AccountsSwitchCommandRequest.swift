import AgentBarKit
import Commander
import Foundation

enum AccountsSwitchFormat: String, Sendable {
    case json, sh, text

    static func requested(values: ParsedValues) -> Self? {
        if let raw = values.options["format"]?.last { return Self(rawValue: raw.lowercased()) }
        return CLIOutputPreferences.from(values: values).usesJSONOutput ? .json : .text
    }

    /// Parser failures must also keep stdout safe for shell command substitution.
    static func isShell(argv: [String]) -> Bool {
        guard argv.starts(with: ["accounts", "switch"]) else { return false }
        var format: String?
        for (index, argument) in argv.enumerated() {
            if argument == "--format", index + 1 < argv.count { format = argv[index + 1] }
            if argument.hasPrefix("--format=") { format = String(argument.dropFirst("--format=".count)) }
        }
        return format?.lowercased() == "sh"
    }
}

struct AccountsSwitchCommandRequest: Sendable {
    let request: SwitchRequest
    let current: AccountKey?
    let cached: Bool
    let format: AccountsSwitchFormat
    let pretty: Bool

    init(path: [String], values: ParsedValues) throws {
        guard path == ["accounts", "switch"], values.positional.isEmpty,
              let agent = values.options["agent"]?.last, AgentID(rawValue: agent) != nil,
              let format = AccountsSwitchFormat.requested(values: values)
        else { throw AccountsCommandError.invalidArguments }
        let target = values.options["target"]?.last
        if let target, target != "recommended", AccountKey(rawValue: target) == nil {
            throw AccountsCommandError.invalidArguments
        }
        let reason = values.options["reason"]?.last
        if let reason, reason.unicodeScalars.count > 200 {
            throw AccountsCommandError.invalidArguments
        }
        self.current = try Self.option("current", values: values, parse: AccountKey.init(rawValue:))
        self.request = try SwitchRequest(
            agentId: agent,
            target: target,
            provider: Self.option("provider", values: values, parse: AccountProvider.init(rawValue:)),
            role: Self.option("role", values: values, parse: AgentRole.init(rawValue:)),
            scope: Self.option("scope", values: values, parse: SwitchScope.init(rawValue:)),
            apply: values.flags.contains("apply") ? true : nil,
            overrideFloor: values.flags.contains("overrideFloor"),
            reason: reason,
            allowInUse: values.flags.contains("allowInUse"))
        self.cached = values.flags.contains("cached")
        self.format = format
        self.pretty = values.flags.contains("pretty")
    }

    private static func option<T>(_ name: String, values: ParsedValues, parse: (String) -> T?) throws -> T? {
        guard let raw = values.options[name]?.last else { return nil }
        guard let value = parse(raw) else { throw AccountsCommandError.invalidArguments }
        return value
    }
}

struct AccountsSwitchOptions: CommanderParsable {
    @OptionGroup var logging: CLILoggingOptions
    @Option(
        name: .long("format"),
        help: "Output format: text | json | sh (json/sh resolve the target env even for no-ops)") var format: String?
    @Flag(name: .long("json"), help: "Emit the shared switch result as JSON") var jsonShortcut: Bool = false
    @Flag(name: .long("json-only"), help: "Emit JSON only") var jsonOnly: Bool = false
    @Flag(name: .long("pretty"), help: "Pretty-print JSON output") var pretty: Bool = false
    @Option(name: .long("agent"), help: "Requesting agent ID (required)") var agent: String?
    @Option(name: .long("target"), help: "Account key or recommended (default)") var target: String?
    @Option(name: .long("provider"), help: "Require the target provider") var provider: String?
    @Option(name: .long("role"), help: "plan | build | review | verify | experiment | subagent") var role: String?
    @Option(name: .long("current"), help: "Current account key") var current: String?
    @Option(name: .long("scope"), help: "agent | machine (default from policy)") var scope: String?
    @Option(name: .long("reason"), help: "Reason for overriding the floor (up to 200 characters)") var reason: String?
    @Flag(name: .long("override-floor"), help: "Override the floor with --reason") var overrideFloor: Bool = false
    @Flag(name: .long("allow-in-use"), help: "Allow a machine switch while the live account is in use")
    var allowInUse: Bool = false
    @Flag(name: .long("apply"), help: "Apply the switch; otherwise follow the dry-run policy") var apply: Bool = false
    @Flag(name: .long("cached"), help: "Use saved snapshots only; never fetch live usage") var cached: Bool = false
}

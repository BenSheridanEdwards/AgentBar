import AgentBarKit
import Commander
import Foundation

struct AgentsCommandRequest: Sendable {
    let command: String
    let cached: Bool
    let includeStale: Bool
    let usesStdin: Bool
    private let values: ParsedValues

    private static let slotOptions: Set<String> = [
        "plannerProvider", "plannerModel", "plannerAccount", "executorProvider", "executorModel", "executorAccount",
    ]
    private static let registerOptions: Set<String> = [
        "name", "origin", "role", "id", "avatar", "task", "current", "pid", "handoffFrom",
    ]
    private static let clearFlags: Set<String> = ["clearTask", "clearCurrent", "clearPlanner", "clearExecutor"]
    private static let commonOptions: Set<String> = ["format", "logLevel"]
    private static let commonFlags: Set<String> = [
        "jsonShortcut",
        "json",
        "jsonOnly",
        "pretty",
        "verbose",
        "jsonOutput",
    ]

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path.first == "agents",
              ["register", "heartbeat", "list", "unregister"].contains(path[1]), values.positional.isEmpty
        else { throw Self.invalid("arguments") }
        self.command = path[1]
        self.cached = !values.flags.contains("live")
        self.includeStale = values.flags.contains("includeStale")
        self.usesStdin = values.flags.contains("stdin")
        self.values = values
        try self.validateOptions()
        try self.validateFields()
    }

    func registration(config: AgentBarConfig, stdin: Data? = nil) throws -> RegisterAgentRequest {
        guard self.command == "register" else { throw Self.invalid("arguments") }
        let request: RegisterAgentRequest = if self.usesStdin {
            try Self.decode(RegisterAgentRequest.self, stdin: stdin)
        } else {
            try RegisterAgentRequest(
                name: self.required("name"),
                origin: self.required("origin"),
                role: self.role(),
                executor: self.slot("executor"),
                id: self.option("id"),
                avatar: self.option("avatar"),
                currentTask: self.option("task"),
                planner: self.slot("planner"),
                current: self.current(config: config),
                pid: self.pid(),
                handoffFrom: self.option("handoffFrom"))
        }
        do {
            _ = try AgentRegistrationValidator.validate(request)
        } catch let .invalid(field, code) {
            throw Self.invalid(field, code: code)
        }
        return request
    }

    func heartbeat(config: AgentBarConfig, stdin: Data? = nil) throws -> HeartbeatRequest {
        guard self.command == "heartbeat" else { throw Self.invalid("arguments") }
        let request: HeartbeatRequest = if self.usesStdin {
            try Self.decode(HeartbeatRequest.self, stdin: stdin)
        } else {
            try HeartbeatRequest(
                agentId: self.required("agent"),
                currentTask: self.update(self.option("task"), clear: "clearTask"),
                current: self.update(self.current(config: config), clear: "clearCurrent"),
                planner: self.update(self.slot("planner"), clear: "clearPlanner"),
                executor: self.update(self.slot("executor"), clear: "clearExecutor"))
        }
        do {
            _ = try AgentRegistrationValidator.validate(request)
        } catch let .invalid(field, code) {
            throw Self.invalid(field, code: code)
        }
        return request
    }

    func unregister() throws -> UnregisterAgentRequest {
        guard self.command == "unregister" else { throw Self.invalid("arguments") }
        let agent = try self.required("agent")
        do {
            _ = try AgentRegistrationValidator.validate(HeartbeatRequest(agentId: agent))
        } catch let .invalid(field, code) {
            throw Self.invalid(field, code: code)
        }
        return UnregisterAgentRequest(agentId: agent)
    }

    private func validateOptions() throws {
        let fields: Set<String>
        let flags: Set<String>
        switch self.command {
        case "register":
            fields = Self.registerOptions.union(Self.slotOptions)
            flags = ["stdin", "live"]
        case "heartbeat":
            fields = Set(["agent", "task", "current"]).union(Self.slotOptions)
            flags = Self.clearFlags.union(["stdin", "live"])
        case "list":
            fields = []
            flags = ["includeStale", "live"]
        default:
            fields = ["agent"]
            flags = []
        }
        guard Set(self.values.options.keys).isSubset(of: fields.union(Self.commonOptions)),
              self.values.flags.isSubset(of: flags.union(Self.commonFlags))
        else { throw Self.invalid("arguments") }
        if self.usesStdin {
            guard Set(self.values.options.keys).isDisjoint(with: fields),
                  self.values.flags.isDisjoint(with: Self.clearFlags)
            else { throw Self.invalid("stdin", code: "conflict") }
        }
        for (key, options) in self.values.options {
            guard options.count == 1, let raw = options.first else { throw Self.invalid("arguments") }
            let limit = switch key {
            case "avatar": AgentRegistryLimits.rawAvatarBytes
            case "task": AgentRegistryLimits.rawTaskBytes
            default: AgentRegistryLimits.rawShortTextBytes
            }
            guard raw.utf8.prefix(limit + 1).count <= limit else {
                throw Self.invalid(key, code: key == "avatar" ? "avatar-too-long" : "too-long")
            }
        }
        if let format = self.option("format"), OutputFormat(argument: format) == nil {
            throw Self.invalid("format")
        }
    }

    private func validateFields() throws {
        guard !self.usesStdin else { return }
        if self.command == "register" {
            _ = try self.required("name")
            _ = try self.required("origin")
            _ = try self.role()
            _ = try self.pid()
        }
        if ["heartbeat", "unregister"].contains(self.command) {
            _ = try self.required("agent")
        }
        for slot in ["planner", "executor"] {
            _ = try self.slot(slot)
            let key = slot == "planner" ? "clearPlanner" : "clearExecutor"
            if self.values.flags.contains(key),
               Self.slotOptions.filter({ $0.hasPrefix(slot) }).contains(where: { self.option($0) != nil })
            {
                throw Self.invalid(slot, code: "conflict")
            }
        }
        for (field, clear) in [("task", "clearTask"), ("current", "clearCurrent")] {
            if self.option(field) != nil, self.values.flags.contains(clear) {
                throw Self.invalid(field, code: "conflict")
            }
        }
    }

    private func option(_ name: String) -> String? {
        self.values.options[name]?.last
    }

    private func required(_ name: String) throws -> String {
        guard let value = self.option(name) else { throw Self.invalid(name, code: "required") }
        return value
    }

    private func role() throws -> AgentRole {
        guard let role = try AgentRole(rawValue: self.required("role")) else { throw Self.invalid("role") }
        return role
    }

    private func pid() throws -> Int32? {
        guard let raw = self.option("pid") else { return nil }
        guard let pid = Int32(raw), AgentRegistryLimits.pidRange.contains(pid) else {
            throw Self.invalid("pid", code: "range")
        }
        return pid
    }

    private func slot(_ name: String) throws -> ModelSlotRequest? {
        let provider = self.option("\(name)Provider")
        let model = self.option("\(name)Model")
        let account = self.option("\(name)Account")
        guard provider != nil || model != nil || account != nil else { return nil }
        guard let provider, let model else { throw Self.invalid(name, code: "incomplete") }
        guard let parsed = AccountProvider(rawValue: provider) else { throw Self.invalid("\(name).provider") }
        return ModelSlotRequest(model: model, provider: parsed, accountKey: account)
    }

    private func current(config: AgentBarConfig) throws -> CurrentAccountRequest? {
        guard let raw = self.option("current") else { return nil }
        guard let key = AccountKey(rawValue: raw),
              let mapping = config.accounts.first(where: { $0.accountKey == key })
        else { throw Self.invalid("current", code: "unknown-account") }
        return CurrentAccountRequest(
            provider: mapping.provider, accountKey: key.rawValue, accountId: mapping.ref.accountId)
    }

    private func update<Value>(_ value: Value?, clear: String) -> Value?? {
        if self.values.flags.contains(clear) { return .some(nil) }
        return value.map { .some($0) }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, stdin: Data?) throws -> Value {
        guard let stdin else { throw self.invalid("stdin", code: "required") }
        guard stdin.count <= AgentRegistryLimits.maxStdinRequestBytes else {
            throw Self.invalid("stdin", code: "too-large")
        }
        do {
            return try AgentBarJSON.decoder().decode(type, from: stdin)
        } catch {
            throw Self.invalid("stdin", code: "invalid-json")
        }
    }

    private static func invalid(_ field: String, code: String = "invalid") -> AgentBarServiceError {
        .invalidRequest(field: field, code: code)
    }
}

struct AgentsOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("name"), help: "Agent display name (required for register)") var name: String?
    @Option(name: .long("origin"), help: "Origin label, such as GrokBot or Claude Code") var origin: String?
    @Option(name: .long("role"), help: "planner | reviewer | executor | subagent") var role: String?
    @Option(name: .long("id"), help: "Agent ID to register; generated when omitted") var id: String?
    @Option(name: .long("agent"), help: "Agent ID for heartbeat or unregister") var agent: String?
    @Option(name: .long("avatar"), help: "HTTPS URL, small inline image data URI, or one emoji; never a file path")
    var avatar: String?
    @Option(name: .long("task"), help: "Current task; truncated to 140 characters") var task: String?
    @Option(name: .long("current"), help: "Mapped current account key") var current: String?
    @Option(name: .long("pid"), help: "Local process ID (2 through 2147483647)") var pid: String?
    @Option(name: .long("handoff-from"), help: "Previous agent ID, optionally prefixed by machine/")
    var handoffFrom: String?
    @Option(name: .long("planner-provider"), help: "Planner provider; requires --planner-model")
    var plannerProvider: String?
    @Option(name: .long("planner-model"), help: "Planner model; requires --planner-provider") var plannerModel: String?
    @Option(name: .long("planner-account"), help: "Optional planner account key") var plannerAccount: String?
    @Option(name: .long("executor-provider"), help: "Executor provider; requires --executor-model")
    var executorProvider: String?
    @Option(
        name: .long("executor-model"),
        help: "Executor model; requires --executor-provider") var executorModel: String?
    @Option(name: .long("executor-account"), help: "Optional executor account key") var executorAccount: String?
    @Flag(name: .long("clear-task"), help: "Clear the current task on heartbeat") var clearTask: Bool = false
    @Flag(name: .long("clear-current"), help: "Clear the current account on heartbeat") var clearCurrent: Bool = false
    @Flag(name: .long("clear-planner"), help: "Clear the planner slot on heartbeat") var clearPlanner: Bool = false
    @Flag(name: .long("clear-executor"), help: "Clear the executor slot on heartbeat") var clearExecutor: Bool = false
    @Flag(name: .long("stdin"), help: "Read a registration or heartbeat JSON request (at most 96 KiB)")
    var stdin: Bool = false
    @Flag(name: .long("include-stale"), help: "Include stale agents in list output") var includeStale: Bool = false
    @Flag(name: .long("live"), help: "Fetch live usage; saved usage is the default") var live: Bool = false
}

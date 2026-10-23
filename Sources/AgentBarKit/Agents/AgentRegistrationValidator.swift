import Foundation

public enum RegistrationIssue: Error, Hashable, Sendable {
    case invalid(field: String, code: String)
}

public enum AgentRegistrationValidator {
    public static func sanitize(_ string: String) -> String {
        let normalized = string.precomposedStringWithCanonicalMapping
        let scalars = normalized.unicodeScalars.filter { scalar in
            scalar.properties.generalCategory != .control && !Self.isBidiControl(scalar.value)
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
    }

    public static func truncateTask(_ string: String) -> String {
        let sanitized = Self.sanitize(string)
        guard sanitized.unicodeScalars.count > 140 else { return sanitized }
        return String(String.UnicodeScalarView(sanitized.unicodeScalars.prefix(139))) + "…"
    }

    public static func validate(_ request: RegisterAgentRequest) throws(RegistrationIssue) -> AgentRegistration {
        let id: AgentID? = if let raw = request.id {
            try Self.agentID(raw, field: "id")
        } else {
            nil
        }
        let avatar = request.avatar.map(Self.sanitize)
        if let avatar { _ = try AvatarValidator.validate(avatar) }
        return try AgentRegistration(
            name: Self.text(request.name, field: "name", max: 64),
            origin: Self.text(request.origin, field: "origin", max: 32),
            role: request.role,
            id: id,
            avatar: avatar,
            currentTask: request.currentTask.map(Self.truncateTask),
            planner: Self.model(request.planner, field: "planner.model"),
            executor: Self.model(request.executor, field: "executor.model"),
            current: Self.current(request.current),
            pid: request.pid,
            handoffFrom: Self.handoff(request.handoffFrom))
    }

    public static func validate(_ request: HeartbeatRequest) throws(RegistrationIssue) -> AgentHeartbeat {
        let id = try Self.agentID(request.agentId, field: "agentId")
        let current: CurrentAccount??
        let planner: ModelSlot??
        let executor: ModelSlot??
        if let update = request.current {
            current = try .some(Self.current(update))
        } else {
            current = nil
        }
        if let update = request.planner {
            planner = try .some(Self.model(update, field: "planner.model"))
        } else {
            planner = nil
        }
        if let update = request.executor {
            executor = try .some(Self.model(update, field: "executor.model"))
        } else {
            executor = nil
        }
        return AgentHeartbeat(
            agentID: id,
            currentTask: request.currentTask.map { $0.map(Self.truncateTask) },
            current: current,
            planner: planner,
            executor: executor)
    }

    private static func text(_ raw: String, field: String, max: Int) throws(RegistrationIssue) -> String {
        let value = Self.sanitize(raw)
        guard !value.isEmpty else { throw .invalid(field: field, code: "empty") }
        guard value.unicodeScalars.count <= max else { throw .invalid(field: field, code: "too-long") }
        return value
    }

    private static func agentID(_ raw: String, field: String) throws(RegistrationIssue) -> AgentID {
        guard let id = AgentID(rawValue: sanitize(raw)) else {
            throw .invalid(field: field, code: "pattern")
        }
        return id
    }

    private static func model(_ slot: ModelSlot?, field: String) throws(RegistrationIssue) -> ModelSlot? {
        guard let slot else { return nil }
        return try ModelSlot(model: Self.text(slot.model, field: field, max: 64), provider: slot.provider)
    }

    private static func current(_ input: CurrentAccountRequest?) throws(RegistrationIssue) -> CurrentAccount? {
        guard let input else { return nil }
        let key: AccountKey?
        if let raw = input.accountKey {
            guard let value = AccountKey(rawValue: Self.sanitize(raw)) else {
                throw .invalid(field: "current.accountKey", code: "pattern")
            }
            key = value
        } else {
            key = nil
        }
        return CurrentAccount(
            provider: input.provider,
            accountKey: key,
            accountId: input.accountId.map(Self.sanitize))
    }

    private static func handoff(_ raw: String?) throws(RegistrationIssue) -> String? {
        guard let raw else { return nil }
        let value = Self.sanitize(raw)
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        let valid: Bool = if parts.count == 1 {
            AgentID(rawValue: value) != nil
        } else if parts.count == 2 {
            MachineID(rawValue: String(parts[0])) != nil && AgentID(rawValue: String(parts[1])) != nil
        } else {
            false
        }
        guard valid else { throw .invalid(field: "handoffFrom", code: "pattern") }
        return value
    }

    private static func isBidiControl(_ value: UInt32) -> Bool {
        value == 0x061C || (0x200E...0x200F).contains(value) || (0x202A...0x202E).contains(value)
            || (0x2066...0x206F).contains(value)
    }
}

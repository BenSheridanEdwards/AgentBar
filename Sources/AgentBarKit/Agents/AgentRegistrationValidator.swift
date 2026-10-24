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
        if let raw = request.avatar {
            try Self.checkRaw(raw, field: "avatar", max: AgentRegistryLimits.rawAvatarBytes, code: "avatar-too-long")
        }
        let avatar = request.avatar.map(Self.sanitize)
        if let avatar { _ = try AvatarValidator.validate(avatar) }
        if let pid = request.pid, !AgentRegistryLimits.pidRange.contains(pid) {
            throw .invalid(field: "pid", code: "range")
        }
        return try AgentRegistration(
            name: Self.text(request.name, field: "name", max: 64),
            origin: Self.text(request.origin, field: "origin", max: 32),
            role: request.role,
            id: id,
            avatar: avatar,
            currentTask: Self.task(request.currentTask),
            planner: Self.model(request.planner, field: "planner"),
            executor: Self.model(request.executor, field: "executor"),
            current: Self.current(request.current),
            pid: request.pid,
            handoffFrom: Self.handoff(request.handoffFrom))
    }

    public static func validate(_ request: HeartbeatRequest) throws(RegistrationIssue) -> AgentHeartbeat {
        let id = try Self.agentID(request.agentId, field: "agentId")
        let current: CurrentAccount??
        let currentTask: String??
        let planner: ModelSlot??
        let executor: ModelSlot??
        if let update = request.current {
            current = try .some(Self.current(update))
        } else {
            current = nil
        }
        if let update = request.planner {
            planner = try .some(Self.model(update, field: "planner"))
        } else {
            planner = nil
        }
        if let update = request.executor {
            executor = try .some(Self.model(update, field: "executor"))
        } else {
            executor = nil
        }
        if let update = request.currentTask {
            currentTask = try .some(Self.task(update))
        } else {
            currentTask = nil
        }
        return AgentHeartbeat(
            agentID: id,
            currentTask: currentTask,
            current: current,
            planner: planner,
            executor: executor)
    }

    private static func text(_ raw: String, field: String, max: Int) throws(RegistrationIssue) -> String {
        try self.checkRaw(raw, field: field)
        let value = Self.sanitize(raw)
        guard !value.isEmpty else { throw .invalid(field: field, code: "empty") }
        guard value.unicodeScalars.count <= max else { throw .invalid(field: field, code: "too-long") }
        return value
    }

    private static func agentID(_ raw: String, field: String) throws(RegistrationIssue) -> AgentID {
        try self.checkRaw(raw, field: field)
        guard let id = AgentID(rawValue: sanitize(raw)) else {
            throw .invalid(field: field, code: "pattern")
        }
        return id
    }

    private static func model(_ slot: ModelSlotRequest?, field: String) throws(RegistrationIssue) -> ModelSlot? {
        guard let slot else { return nil }
        return try ModelSlot(
            model: Self.text(slot.model, field: "\(field).model", max: 64),
            provider: slot.provider,
            accountKey: Self.accountKey(slot.accountKey, field: "\(field).accountKey"))
    }

    private static func current(_ input: CurrentAccountRequest?) throws(RegistrationIssue) -> CurrentAccount? {
        guard let input else { return nil }
        return try CurrentAccount(
            provider: input.provider,
            accountKey: Self.accountKey(input.accountKey, field: "current.accountKey"),
            accountId: Self.accountID(input.accountId))
    }

    private static func accountKey(_ raw: String?, field: String) throws(RegistrationIssue) -> AccountKey? {
        guard let raw else { return nil }
        try Self.checkRaw(raw, field: field)
        guard let key = AccountKey(rawValue: Self.sanitize(raw)) else {
            throw .invalid(field: field, code: "pattern")
        }
        return key
    }

    private static func accountID(_ raw: String?) throws(RegistrationIssue) -> String? {
        guard let raw else { return nil }
        try Self.checkRaw(raw, field: "current.accountId")
        guard raw.unicodeScalars.count <= AgentRegistryLimits.accountIdMaxScalars else {
            throw .invalid(field: "current.accountId", code: "too-long")
        }
        // Identifiers must not silently change when controls or whitespace are stripped.
        guard !raw.isEmpty, raw.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
            throw .invalid(field: "current.accountId", code: "pattern")
        }
        return Self.sanitize(raw)
    }

    private static func task(_ raw: String?) throws(RegistrationIssue) -> String? {
        guard let raw else { return nil }
        try Self.checkRaw(raw, field: "currentTask", max: AgentRegistryLimits.rawTaskBytes)
        return Self.truncateTask(raw)
    }

    private static func checkRaw(
        _ raw: String,
        field: String,
        max: Int = AgentRegistryLimits.rawShortTextBytes,
        code: String = "too-long") throws(RegistrationIssue)
    {
        guard raw.utf8.prefix(max + 1).count <= max else { throw .invalid(field: field, code: code) }
    }

    private static func handoff(_ raw: String?) throws(RegistrationIssue) -> String? {
        guard let raw else { return nil }
        try Self.checkRaw(raw, field: "handoffFrom")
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

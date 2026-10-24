import Foundation

/// Raw account key input is kept until registration validation can report its field and issue code.
public struct CurrentAccountRequest: Codable, Hashable, Sendable {
    public var provider: AccountProvider
    public var accountKey: String?
    public var accountId: String?

    public init(provider: AccountProvider, accountKey: String? = nil, accountId: String? = nil) {
        self.provider = provider
        self.accountKey = accountKey
        self.accountId = accountId
    }
}

/// Raw slot keys retain field-specific validation errors instead of failing Codable decoding.
public struct ModelSlotRequest: Codable, Hashable, Sendable {
    public var model: String
    public var provider: AccountProvider
    public var accountKey: String?

    public init(model: String, provider: AccountProvider, accountKey: String? = nil) {
        self.model = model
        self.provider = provider
        self.accountKey = accountKey
    }
}

/// Request inputs live with validation so the registry does not depend on the service or response DTOs.
public struct RegisterAgentRequest: Codable, Hashable, Sendable {
    public var id: String?
    public var avatar: String?
    public var name: String
    public var origin: String
    public var role: AgentRole
    public var currentTask: String?
    public var planner: ModelSlotRequest?
    public var executor: ModelSlotRequest?
    public var current: CurrentAccountRequest?
    public var pid: Int32?
    public var handoffFrom: String?

    public init(
        name: String,
        origin: String,
        role: AgentRole,
        executor: ModelSlotRequest?,
        id: String? = nil,
        avatar: String? = nil,
        currentTask: String? = nil,
        planner: ModelSlotRequest? = nil,
        current: CurrentAccountRequest? = nil,
        pid: Int32? = nil,
        handoffFrom: String? = nil)
    {
        self.id = id
        self.avatar = avatar
        self.name = name
        self.origin = origin
        self.role = role
        self.currentTask = currentTask
        self.planner = planner
        self.executor = executor
        self.current = current
        self.pid = pid
        self.handoffFrom = handoffFrom
    }

    private enum CodingKeys: String, CodingKey {
        case id, avatar, name, origin, role, currentTask, planner, executor, current, pid, handoffFrom
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeNonNullIfPresent(String.self, forKey: .id)
        self.avatar = try container.decodeIfPresent(String.self, forKey: .avatar)
        self.name = try container.decode(String.self, forKey: .name)
        self.origin = try container.decode(String.self, forKey: .origin)
        self.role = try container.decode(AgentRole.self, forKey: .role)
        self.currentTask = try container.decodeIfPresent(String.self, forKey: .currentTask)
        self.planner = try container.decodeIfPresent(ModelSlotRequest.self, forKey: .planner)
        // Executor is required by the schema, but its value may explicitly be null.
        self.executor = try container.decode(ModelSlotRequest?.self, forKey: .executor)
        self.current = try container.decodeIfPresent(CurrentAccountRequest.self, forKey: .current)
        self.pid = try container.decodeNonNullIfPresent(Int32.self, forKey: .pid)
        self.handoffFrom = try container.decodeNonNullIfPresent(String.self, forKey: .handoffFrom)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(self.id, forKey: .id)
        try container.encodeIfPresent(self.avatar, forKey: .avatar)
        try container.encode(self.name, forKey: .name)
        try container.encode(self.origin, forKey: .origin)
        try container.encode(self.role, forKey: .role)
        try container.encodeIfPresent(self.currentTask, forKey: .currentTask)
        try container.encodeIfPresent(self.planner, forKey: .planner)
        try container.encodeNullable(self.executor, forKey: .executor)
        try container.encodeIfPresent(self.current, forKey: .current)
        try container.encodeIfPresent(self.pid, forKey: .pid)
        try container.encodeIfPresent(self.handoffFrom, forKey: .handoffFrom)
    }
}

public struct HeartbeatRequest: Codable, Hashable, Sendable {
    public var agentId: String
    public var currentTask: String??
    public var current: CurrentAccountRequest??
    public var planner: ModelSlotRequest??
    public var executor: ModelSlotRequest??

    public init(
        agentId: String,
        currentTask: String?? = nil,
        current: CurrentAccountRequest?? = nil,
        planner: ModelSlotRequest?? = nil,
        executor: ModelSlotRequest?? = nil)
    {
        self.agentId = agentId
        self.currentTask = currentTask
        self.current = current
        self.planner = planner
        self.executor = executor
    }

    private enum CodingKeys: String, CodingKey {
        case agentId, currentTask, current, planner, executor
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.agentId = try container.decode(String.self, forKey: .agentId)
        self.currentTask = try Self.decodeUpdate(String.self, forKey: .currentTask, in: container)
        self.current = try Self.decodeUpdate(CurrentAccountRequest.self, forKey: .current, in: container)
        self.planner = try Self.decodeUpdate(ModelSlotRequest.self, forKey: .planner, in: container)
        self.executor = try Self.decodeUpdate(ModelSlotRequest.self, forKey: .executor, in: container)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.agentId, forKey: .agentId)
        if let value = self.currentTask { try container.encodeNullable(value, forKey: .currentTask) }
        if let value = self.current { try container.encodeNullable(value, forKey: .current) }
        if let value = self.planner { try container.encodeNullable(value, forKey: .planner) }
        if let value = self.executor { try container.encodeNullable(value, forKey: .executor) }
    }

    private static func decodeUpdate<Value: Decodable>(
        _ type: Value.Type,
        forKey key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>) throws -> Value??
    {
        guard container.contains(key) else { return nil }
        return try .some(container.decodeIfPresent(type, forKey: key))
    }
}

public struct UnregisterAgentRequest: Codable, Hashable, Sendable {
    public var agentId: String

    public init(agentId: String) {
        self.agentId = agentId
    }
}

extension RegisterAgentRequest: StrictRequest {
    public static var shape: StrictShape {
        .agentRequest(keys: [
            "id", "avatar", "name", "origin", "role", "currentTask", "planner", "executor", "current", "pid",
            "handoffFrom",
        ])
    }

    public func validateRequest() throws(AgentBarServiceError) {
        do {
            _ = try AgentRegistrationValidator.validate(self)
        } catch {
            throw AgentBarServiceError(error)
        }
    }
}

extension HeartbeatRequest: StrictRequest {
    public static var shape: StrictShape {
        .agentRequest(keys: ["agentId", "currentTask", "current", "planner", "executor"])
    }

    public func validateRequest() throws(AgentBarServiceError) {
        do {
            _ = try AgentRegistrationValidator.validate(self)
        } catch {
            throw AgentBarServiceError(error)
        }
    }
}

extension UnregisterAgentRequest: StrictRequest {
    public static var shape: StrictShape {
        StrictShape(objects: ["": ["agentId"]])
    }

    public func validateRequest() throws(AgentBarServiceError) {
        _ = try AgentBarService.agentID(self.agentId)
    }
}

extension StrictShape {
    fileprivate static func agentRequest(keys: Set<String>) -> Self {
        Self(objects: [
            "": keys,
            "planner": ["model", "provider", "accountKey"],
            "executor": ["model", "provider", "accountKey"],
            "current": ["provider", "accountKey", "accountId"],
        ])
    }
}

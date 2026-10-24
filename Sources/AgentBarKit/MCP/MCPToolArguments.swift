import Foundation

enum MCPToolArguments {
    static func decodeRead(_ name: String, from body: Data) throws(AgentBarServiceError) -> AgentBarOperation? {
        switch name {
        case "get_usage": try self.decode(UsageArguments.self, from: body)
        case "list_accounts": try self.decode(AccountsArguments.self, from: body)
        case "recommend_account": try self.decode(RecommendArguments.self, from: body)
        case "guard": try self.decode(GuardArguments.self, from: body)
        default: nil
        }
    }

    private static func decode(
        _ type: (some MCPReadArguments).Type, from body: Data) throws(AgentBarServiceError) -> AgentBarOperation
    {
        try APIRequestDecoder.decode(type, from: body, maxBytes: 16 * 1024).operation()
    }
}

private protocol MCPReadArguments: StrictRequest {
    func operation() throws(AgentBarServiceError) -> AgentBarOperation
}

extension MCPReadArguments {
    func validateRequest() throws(AgentBarServiceError) { _ = try self.operation() }
}

private struct UsageArguments: MCPReadArguments {
    let role: String?
    let agentId: String?
    let provider: String?
    let include: [String]?

    static let shape = StrictShape(objects: ["": ["role", "agentId", "provider", "include"]])
    private enum CodingKeys: String, CodingKey { case role, agentId, provider, include }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decodeNonNullIfPresent(String.self, forKey: .role)
        self.agentId = try container.decodeNonNullIfPresent(String.self, forKey: .agentId)
        self.provider = try container.decodeNonNullIfPresent(String.self, forKey: .provider)
        self.include = try container.decodeNonNullIfPresent([String].self, forKey: .include)
    }

    func operation() throws(AgentBarServiceError) -> AgentBarOperation {
        let role = try AgentBarArgument.parse(self.role, field: "role", parse: AgentRole.init(rawValue:))
        let agent = try AgentBarArgument.parse(self.agentId, field: "agentId", parse: AgentID.init(rawValue:))
        let provider = try AgentBarArgument.parse(
            self.provider,
            field: "provider",
            parse: AccountProvider.init(rawValue:))
        let rawInclude = self.include ?? []
        guard rawInclude.count <= 4, Set(rawInclude).count == rawInclude.count else {
            throw .invalidRequest(field: "include", code: "invalid-value")
        }
        var include: Set<UsageInclude> = []
        for raw in rawInclude {
            if let value = try AgentBarArgument.parse(raw, field: "include", parse: UsageInclude.init(rawValue:)) {
                include.insert(value)
            }
        }
        return .usage(role: role, agentID: agent, provider: provider, include: include)
    }
}

private struct AccountsArguments: MCPReadArguments {
    let provider: String?

    static let shape = StrictShape(objects: ["": ["provider"]])
    private enum CodingKeys: String, CodingKey { case provider }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decodeNonNullIfPresent(String.self, forKey: .provider)
    }

    func operation() throws(AgentBarServiceError) -> AgentBarOperation {
        try .accounts(provider: AgentBarArgument.parse(
            self.provider, field: "provider", parse: AccountProvider.init(rawValue:)))
    }
}

private struct RecommendArguments: MCPReadArguments {
    let role: String?
    let agentId: String?
    let current: String?

    static let shape = StrictShape(objects: ["": ["role", "agentId", "current"]])
    private enum CodingKeys: String, CodingKey { case role, agentId, current }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decodeNonNullIfPresent(String.self, forKey: .role)
        self.agentId = try container.decodeNonNullIfPresent(String.self, forKey: .agentId)
        self.current = try container.decodeNonNullIfPresent(String.self, forKey: .current)
    }

    func operation() throws(AgentBarServiceError) -> AgentBarOperation {
        try .recommend(
            role: AgentBarArgument.parse(self.role, field: "role", parse: AgentRole.init(rawValue:)),
            agentID: AgentBarArgument.parse(self.agentId, field: "agentId", parse: AgentID.init(rawValue:)),
            current: AgentBarArgument.parse(self.current, field: "current", parse: AccountKey.init(rawValue:)))
    }
}

private struct GuardArguments: MCPReadArguments {
    let agentId: String
    let role: String?
    let current: String?

    static let shape = StrictShape(objects: ["": ["agentId", "role", "current"]])
    private enum CodingKeys: String, CodingKey { case agentId, role, current }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.agentId = try container.decode(String.self, forKey: .agentId)
        self.role = try container.decodeNonNullIfPresent(String.self, forKey: .role)
        self.current = try container.decodeNonNullIfPresent(String.self, forKey: .current)
    }

    func operation() throws(AgentBarServiceError) -> AgentBarOperation {
        guard let agent = try AgentBarArgument.parse(self.agentId, field: "agentId", parse: AgentID.init(rawValue:))
        else {
            throw .invalidRequest(field: "agentId", code: "invalid-value")
        }
        return try .guardCheck(
            agentID: agent,
            role: AgentBarArgument.parse(self.role, field: "role", parse: AgentRole.init(rawValue:)),
            current: AgentBarArgument.parse(self.current, field: "current", parse: AccountKey.init(rawValue:)))
    }
}

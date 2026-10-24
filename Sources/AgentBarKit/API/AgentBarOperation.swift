import Foundation

/// Shared service selection and argument decoding for transport adapters.
/// Each adapter must authorize the operation before execution or any backend access.
public enum AgentBarOperation: Sendable {
    case version
    case accounts(provider: AccountProvider?)
    case usage(role: AgentRole?, agentID: AgentID?, provider: AccountProvider?, include: Set<UsageInclude>)
    case chain(role: AgentRole?)
    case recommend(role: AgentRole?, agentID: AgentID?, current: AccountKey?)
    case guardCheck(agentID: AgentID, role: AgentRole?, current: AccountKey?)
    case agents(includeStale: Bool)
    case leases
    case register(RegisterAgentRequest)
    case heartbeat(HeartbeatRequest)
    case unregister(UnregisterAgentRequest)
    case switchAccount(SwitchRequest)

    public enum WriteKind: Sendable {
        case register, heartbeat, unregister, switchAccount

        public var maxBytes: Int {
            switch self {
            case .register, .heartbeat: APIRequestLimits.maxBodyBytes
            case .unregister, .switchAccount: 16 * 1024
            }
        }
    }

    /// Validation completes before configuration or state access on either transport.
    public static func decodeWrite(_ kind: WriteKind, from body: Data) throws(AgentBarServiceError) -> Self {
        switch kind {
        case .register:
            return try .register(APIRequestDecoder.decode(
                RegisterAgentRequest.self,
                from: body,
                maxBytes: kind.maxBytes))
        case .heartbeat:
            return try .heartbeat(APIRequestDecoder.decode(HeartbeatRequest.self, from: body, maxBytes: kind.maxBytes))
        case .unregister:
            return try .unregister(APIRequestDecoder.decode(
                UnregisterAgentRequest.self,
                from: body,
                maxBytes: kind.maxBytes))
        case .switchAccount:
            let request = try APIRequestDecoder.decode(SwitchRequest.self, from: body, maxBytes: kind.maxBytes)
            return .switchAccount(Self.explicitApply(request))
        }
    }

    public var purpose: APIServicePurpose {
        if self.isRead { return .read }
        if case let .switchAccount(request) = self, request.apply == true { return .applySwitch }
        return .write
    }

    public var isRead: Bool {
        switch self {
        case .register, .heartbeat, .unregister, .switchAccount: false
        case .version, .accounts, .usage, .chain, .recommend, .guardCheck, .agents, .leases: true
        }
    }

    static func explicitApply(_ request: SwitchRequest) -> SwitchRequest {
        var request = request
        // Transport callers must opt in to applying, independent of the CLI's configured default.
        request.apply = request.apply ?? false
        return request
    }
}

/// Both query and tool arguments use the same typed parsing and non-reflective error detail.
enum AgentBarArgument {
    static func parse<T>(
        _ raw: String?, field: String, parse: (String) -> T?) throws(AgentBarServiceError) -> T?
    {
        guard let raw else { return nil }
        guard let result = parse(raw) else { throw .invalidRequest(field: field, code: "invalid-value") }
        return result
    }
}

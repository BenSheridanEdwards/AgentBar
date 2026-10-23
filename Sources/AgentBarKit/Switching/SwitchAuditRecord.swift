import Foundation

public enum SwitchSurface: String, Codable, CaseIterable, Sendable {
    case cli, mcp, http, menu
}

public struct SwitchAuditActor: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case agent, user, cli
    }

    public let kind: Kind
    public let agentId: AgentID?
    public let role: AgentRole?

    public init(kind: Kind, agentId: AgentID? = nil, role: AgentRole? = nil) {
        self.kind = kind
        self.agentId = agentId
        self.role = role
    }
}

public enum SwitchAuditResult: Hashable, Sendable, Codable {
    case ok
    case refused(SwitchRefusalCode)
    case reverted
    case diverged

    public var rawValue: String {
        switch self {
        case .ok: "ok"
        case let .refused(code): code.rawValue
        case .reverted: "switch-reverted"
        case .diverged: "switch-diverged"
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "ok": self = .ok
        case "switch-reverted": self = .reverted
        case "switch-diverged": self = .diverged
        default:
            guard let code = SwitchRefusalCode(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown switch audit result")
            }
            self = .refused(code)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}

/// Deliberately excludes environment values, labels, refusal details, and free-form override reasons.
public struct SwitchAuditRecord: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable {
        case `switch`
        case postCheck = "post-check"
        case leaseRelease = "lease-release"
    }

    public struct Policy: Codable, Hashable, Sendable {
        public let fromBinding: Double?
        public let toBinding: Double?
        public let floor: Double?
        public let override: Bool

        public init(
            fromBinding: Double? = nil,
            toBinding: Double? = nil,
            floor: Double? = nil,
            override: Bool = false)
        {
            self.fromBinding = fromBinding
            self.toBinding = toBinding
            self.floor = floor
            self.override = override
        }
    }

    public struct InUse: Codable, Hashable, Sendable {
        public let blocking: Bool

        public init(blocking: Bool) {
            self.blocking = blocking
        }
    }

    public let ts: Date
    public let machine: MachineID
    public let actor: SwitchAuditActor
    public let surface: SwitchSurface
    public let action: Action
    public let scope: SwitchScope
    public let scopeSource: ScopeSource
    public let applied: Bool
    public let provider: AccountProvider
    public let from: AccountKey?
    public let to: AccountKey?
    public let policy: Policy
    public let lease: LeaseID?
    public let inUse: InUse
    public let result: SwitchAuditResult
    /// Warning codes only; adapters must never supply raw provider errors here.
    public let warnings: [String]

    public init(
        ts: Date,
        machine: MachineID,
        actor: SwitchAuditActor,
        surface: SwitchSurface,
        action: Action,
        scope: SwitchScope,
        scopeSource: ScopeSource,
        applied: Bool,
        provider: AccountProvider,
        from: AccountKey? = nil,
        to: AccountKey? = nil,
        policy: Policy = .init(),
        lease: LeaseID? = nil,
        inUse: InUse = .init(blocking: false),
        result: SwitchAuditResult,
        warnings: [String] = [])
    {
        self.ts = ts
        self.machine = machine
        self.actor = actor
        self.surface = surface
        self.action = action
        self.scope = scope
        self.scopeSource = scopeSource
        self.applied = applied
        self.provider = provider
        self.from = from
        self.to = to
        self.policy = policy
        self.lease = lease
        self.inUse = inUse
        self.result = result
        self.warnings = warnings.filter(Self.isWarningCode)
    }

    private static func isWarningCode(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= 64, !value.hasPrefix("sk-") else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}

public protocol SwitchAuditing: Sendable {
    /// Audit failures must never turn a completed credential switch into a failed switch.
    func append(_ record: SwitchAuditRecord) async
}

public actor InMemorySwitchAuditLog: SwitchAuditing {
    public private(set) var records: [SwitchAuditRecord] = []

    public init() {}

    public func append(_ record: SwitchAuditRecord) {
        self.records.append(record)
    }
}

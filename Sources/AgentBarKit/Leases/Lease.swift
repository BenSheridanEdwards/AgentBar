import Foundation

/// Opaque lease identity: `lse_` followed by six uppercase Crockford base32 characters.
public struct LeaseID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard rawValue.hasPrefix("lse_"), rawValue.utf8.count == 10,
              rawValue.dropFirst(4).allSatisfy({ Self.alphabet.contains($0) })
        else { return nil }
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid lease ID")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }

    fileprivate static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
}

public protocol LeaseIDGenerating: Sendable {
    func next() -> LeaseID
}

public struct RandomLeaseIDGenerator: LeaseIDGenerating {
    public init() {}

    public func next() -> LeaseID {
        let suffix = String((0..<6).map { _ in LeaseID.alphabet[Int.random(in: 0..<LeaseID.alphabet.count)] })
        return LeaseID(rawValue: "lse_" + suffix)!
    }
}

public struct Lease: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case claim
    }

    public let leaseId: LeaseID
    public let accountKey: AccountKey
    public let machine: MachineID
    public let agentId: AgentID
    public let kind: Kind
    public let scope: SwitchScope
    public let claimedAt: Date
    public var expiresAt: Date

    public init(
        leaseId: LeaseID,
        accountKey: AccountKey,
        machine: MachineID,
        agentId: AgentID,
        kind: Kind = .claim,
        scope: SwitchScope,
        claimedAt: Date,
        expiresAt: Date)
    {
        self.leaseId = leaseId
        self.accountKey = accountKey
        self.machine = machine
        self.agentId = agentId
        self.kind = kind
        self.scope = scope
        self.claimedAt = claimedAt
        self.expiresAt = expiresAt
    }
}

public struct LeaseClaim: Hashable, Sendable {
    public let accountKey: AccountKey
    public let machine: MachineID
    public let agentId: AgentID
    public let scope: SwitchScope

    public init(accountKey: AccountKey, machine: MachineID, agentId: AgentID, scope: SwitchScope) {
        self.accountKey = accountKey
        self.machine = machine
        self.agentId = agentId
        self.scope = scope
    }
}

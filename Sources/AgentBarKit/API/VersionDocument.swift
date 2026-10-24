import Foundation

public struct VersionDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let version: String?
    public let apiVersion: String

    public init(machine: MachineID, version: String?) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.version = version
        self.apiVersion = AgentBarKit.apiVersion
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, machine, version, apiVersion
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.schemaVersion, forKey: .schemaVersion)
        try container.encode(self.machine, forKey: .machine)
        try container.encodeNullable(self.version, forKey: .version)
        try container.encode(self.apiVersion, forKey: .apiVersion)
    }
}

public struct HealthDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let ok: Bool
    public let status: String
    public let version: String?

    public init(version: String?) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.ok = true
        self.status = "ok"
        self.version = version
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, ok, status, version
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.schemaVersion, forKey: .schemaVersion)
        try container.encode(self.ok, forKey: .ok)
        try container.encode(self.status, forKey: .status)
        try container.encodeNullable(self.version, forKey: .version)
    }
}

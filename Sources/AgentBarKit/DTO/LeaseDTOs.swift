import Foundation

/// Lease uses the same opaque fields in storage and on the wire.
public typealias LeaseDTO = Lease

public struct LeasesDocument: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let leases: [Lease]
    public let revision: Int?
    public let cursor: String?
    public let removed: [LeaseID]?

    public init(
        machine: MachineID,
        leases: [Lease],
        revision: Int? = nil,
        cursor: String? = nil,
        removed: [LeaseID]? = nil)
    {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.leases = leases
        self.revision = revision
        self.cursor = cursor
        self.removed = removed
    }
}

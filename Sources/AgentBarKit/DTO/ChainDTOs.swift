import Foundation

public struct ChainDocument: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let machine: MachineID
    public let role: AgentRole?
    public let fallbackChain: [ChainEntry]?
    public let fallbackChains: [AgentRole: [ChainEntry]]?

    public init(
        machine: MachineID,
        role: AgentRole? = nil,
        fallbackChain: [ChainEntry]? = nil,
        fallbackChains: [AgentRole: [ChainEntry]]? = nil)
    {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.machine = machine
        self.role = role
        self.fallbackChain = fallbackChain
        self.fallbackChains = fallbackChains
    }
}

import Foundation

extension AgentBarService {
    public func leases(
        agentID: AgentID? = nil,
        accountKey: AccountKey? = nil) async throws(AgentBarServiceError) -> LeasesDocument
    {
        let machine = self.config.machine.id
        let leases: [Lease]
        do {
            leases = try await self.dependencies.leases.leases(now: self.dependencies.clock.now())
        } catch {
            throw .registryUnavailable
        }
        return LeasesDocument(machine: machine, leases: leases.filter {
            (agentID == nil || $0.agentId == agentID) && (accountKey == nil || $0.accountKey == accountKey)
        })
    }
}

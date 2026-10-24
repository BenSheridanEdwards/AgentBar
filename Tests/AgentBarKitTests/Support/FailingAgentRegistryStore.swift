import AgentBarKit

/// Allows lookup to succeed independently so tests can fail the in-use read inside the switch lock.
struct FailingAgentRegistryStore: AgentRegistryStoring {
    let error: RegistryError
    var failLookup = true
    var failPrune = true
    var lookupResult: AgentRecord?

    init(
        _ error: RegistryError,
        failLookup: Bool = true,
        failPrune: Bool = true,
        lookupResult: AgentRecord? = nil)
    {
        self.error = error
        self.failLookup = failLookup
        self.failPrune = failPrune
        self.lookupResult = lookupResult
    }

    func register(_: AgentRegistration) async throws(RegistryError) -> AgentRecord {
        throw self.error
    }

    func heartbeat(_: AgentHeartbeat) async throws(RegistryError) -> AgentRecord {
        throw self.error
    }

    func unregister(_: AgentID) async throws(RegistryError) -> Bool {
        throw self.error
    }

    func agent(_: AgentID) async throws(RegistryError) -> AgentRecord? {
        if self.failLookup { throw self.error }
        return self.lookupResult
    }

    func list(includeStale _: Bool) async throws(RegistryError) -> [AgentRecord] {
        throw self.error
    }

    func prune() async throws(RegistryError) -> [AgentID] {
        if self.failPrune { throw self.error }
        return []
    }
}

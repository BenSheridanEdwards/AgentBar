import Foundation

public protocol UsageSource: Sendable {
    func observations() async throws -> [AccountUsageObservation]
}

public protocol ClaimSource: Sendable {
    func claims(now: Date, caller: AgentID?) async -> ClaimSnapshot
    func readOnlyClaims(now: Date, caller: AgentID?) async -> ClaimSnapshot
}

extension ClaimSource {
    public func readOnlyClaims(now: Date, caller: AgentID?) async -> ClaimSnapshot {
        await self.claims(now: now, caller: caller)
    }
}

public struct NoClaims: ClaimSource {
    public init() {}

    public func claims(now _: Date, caller _: AgentID?) async -> ClaimSnapshot { .none }
}

/// Adapters are injected; the core never discovers accounts, reads credentials or performs real switches.
public struct AgentBarServiceDependencies: Sendable {
    public var usage: any UsageSource
    public var registry: any AgentRegistryStoring
    public var claims: any ClaimSource
    public var switcher: any AccountSwitcher
    public var clock: any AgentBarClock
    public var capabilities: SwitchCapabilities
    public var locks: any SwitchLocking
    public var leases: any LeaseStoring
    public var audit: any SwitchAuditing
    public var latchStore: any FloorLatchStoring
    public var postChecks: any PostCheckStoring
    public var liveAccounts: any LiveAccountSource
    public var inUse: any InUseSource
    public var idGenerator: any LeaseIDGenerating
    public var floorBreachRecorder: (@Sendable ([AccountUsageView], AccountPolicy, Date) async -> Void)?
    public var engineOptions: AccountPolicyEngine.Options

    public init(
        usage: any UsageSource,
        registry: any AgentRegistryStoring,
        claims: (any ClaimSource)? = nil,
        switcher: any AccountSwitcher = UnavailableAccountSwitcher(),
        clock: any AgentBarClock = SystemClock(),
        capabilities: SwitchCapabilities = .current,
        engineOptions: AccountPolicyEngine.Options = .init(),
        locks: any SwitchLocking = InMemorySwitchLock(),
        leases: any LeaseStoring = InMemoryLeaseStore(),
        audit: any SwitchAuditing = InMemorySwitchAuditLog(),
        latchStore: any FloorLatchStoring = InMemoryFloorLatchStore(),
        postChecks: any PostCheckStoring = InMemoryPostCheckStore(),
        liveAccounts: any LiveAccountSource = NoLiveAccounts(),
        inUse: any InUseSource = NoInUseProcesses(),
        idGenerator: any LeaseIDGenerating = RandomLeaseIDGenerator())
    {
        self.usage = usage
        self.registry = registry
        self.claims = claims ?? LeaseStoreClaimSource(store: leases)
        self.switcher = switcher
        self.clock = clock
        self.capabilities = capabilities
        self.engineOptions = engineOptions
        self.locks = locks
        self.leases = leases
        self.audit = audit
        self.latchStore = latchStore
        self.postChecks = postChecks
        self.liveAccounts = liveAccounts
        self.inUse = inUse
        self.idGenerator = idGenerator
    }
}

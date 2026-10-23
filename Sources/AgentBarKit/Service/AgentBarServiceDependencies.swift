import Foundation

public protocol UsageSource: Sendable {
    func observations() async throws -> [AccountUsageObservation]
}

public protocol ClaimSource: Sendable {
    func claims(now: Date) async -> ClaimSnapshot
}

public struct NoClaims: ClaimSource {
    public init() {}

    public func claims(now _: Date) async -> ClaimSnapshot { .none }
}

/// Adapters are injected; the core never discovers accounts, reads credentials or performs real switches.
public struct AgentBarServiceDependencies: Sendable {
    public var usage: any UsageSource
    public var registry: any AgentRegistryStoring
    public var claims: any ClaimSource
    public var switcher: any AccountSwitcher
    public var clock: any AgentBarClock
    public var capabilities: SwitchCapabilities
    public var engineOptions: AccountPolicyEngine.Options

    public init(
        usage: any UsageSource,
        registry: any AgentRegistryStoring,
        claims: any ClaimSource = NoClaims(),
        switcher: any AccountSwitcher = UnavailableAccountSwitcher(),
        clock: any AgentBarClock = SystemClock(),
        capabilities: SwitchCapabilities = .current,
        engineOptions: AccountPolicyEngine.Options = .init())
    {
        self.usage = usage
        self.registry = registry
        self.claims = claims
        self.switcher = switcher
        self.clock = clock
        self.capabilities = capabilities
        self.engineOptions = engineOptions
    }
}

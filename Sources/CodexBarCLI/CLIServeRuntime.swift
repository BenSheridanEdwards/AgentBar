import AgentBarKit
import CodexBarCore
import Foundation

struct ServeRuntime {
    let configStore: CodexBarConfigStore
    let cache: CLIServeResponseCache
    let providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>
    let costOperations: CLIServeOperationCoordinator<CostPayload>
    let refreshInterval: TimeInterval
    let requestTimeout: TimeInterval
    let healthVersion: String?
    let gate: APIGate
    let api: AgentBarAPIHandler
    let webUIEnabled: Bool
    /// Identity detail for serve responses. `nil` means no `--identity` startup
    /// option was given: expanded snapshots are private, while ordinary snapshots
    /// follow the app's "Hide personal information" setting. An explicit `--identity redacted` hides email local
    /// parts from authorized dashboard clients and ignores the app setting.
    let dashboardIdentityMode: DashboardIdentityMode?
    let dashboardAllAccounts: Bool
    let preferences: @Sendable () -> CLIServePreferences
    let loadManagedAccounts: @Sendable () throws -> [ManagedCodexAccount]

    init(
        configStore: CodexBarConfigStore,
        cache: CLIServeResponseCache,
        providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>,
        costOperations: CLIServeOperationCoordinator<CostPayload>,
        refreshInterval: TimeInterval,
        requestTimeout: TimeInterval,
        healthVersion: String?,
        authorizer: APIAuthorizer,
        tokenSource: CLIServeTokenSource? = nil,
        apiBackend: (any AgentBarAPIBackend)? = nil,
        preferences: @escaping @Sendable () -> CLIServePreferences = { .init() },
        loadManagedAccounts: @escaping @Sendable () throws -> [ManagedCodexAccount] = { [] },
        dashboardIdentityMode: DashboardIdentityMode? = nil,
        dashboardAllAccounts: Bool = false,
        webUIEnabled: Bool = false,
        clock: any AgentBarClock = SystemClock())
    {
        self.preferences = preferences
        self.loadManagedAccounts = loadManagedAccounts
        self.configStore = configStore
        self.cache = cache
        self.providerOperations = providerOperations
        self.costOperations = costOperations
        self.refreshInterval = refreshInterval
        self.requestTimeout = requestTimeout
        self.healthVersion = healthVersion
        let authorize: @Sendable () -> APIAuthorizer = { tokenSource?.authorizer() ?? authorizer }
        self.gate = APIGate(
            authorizer: authorize,
            limiters: APILimiters(clock: clock))
        self.api = AgentBarAPIHandler(
            gate: self.gate,
            backend: apiBackend ?? CLIServeUnavailableAPIBackend(appVersion: healthVersion),
            hasher: SwiftCryptoTokenHasher(),
            requestTimeout: requestTimeout)
        self.webUIEnabled = webUIEnabled
        self.dashboardIdentityMode = dashboardIdentityMode
        self.dashboardAllAccounts = dashboardAllAccounts
    }
}

/// An injected snapshot keeps request handlers independent of app preference domains.
struct CLIServePreferences: Sendable {
    var hidesPersonalInfo = false
    var usageBarsShowUsed = false
    var costReportingPeriod: CostReportingPeriod = .rolling(days: 30)
    var costTimeZone: String?

    static func appDefaults() -> Self {
        Self(
            hidesPersonalInfo: CodexBarCLI.hidePersonalInfoFromDefaults(),
            usageBarsShowUsed: CodexBarCLI.usageBarsShowUsedFromDefaults(),
            costReportingPeriod: CodexBarCLI.costReportingPeriodFromDefaults(),
            costTimeZone: CodexBarCLI.stringFromAppDefaults("tokenCostUsageBucketTimeZone"))
    }
}

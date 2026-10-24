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
    let authorizer: APIAuthorizer
    let tokenSource: CLIServeTokenSource?
    let webUIEnabled: Bool
    let authenticatedLimiters: [APIScope: TokenBucketRateLimiter]
    let failedAuthLimiter: TokenBucketRateLimiter
    /// Identity detail for serve responses. `nil` means no `--identity` startup
    /// option was given: expanded snapshots are private, while ordinary snapshots
    /// follow the app's "Hide personal information" setting. An explicit `--identity redacted` hides email local
    /// parts from authorized dashboard clients and ignores the app setting.
    let dashboardIdentityMode: DashboardIdentityMode?
    let dashboardAllAccounts: Bool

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
        dashboardIdentityMode: DashboardIdentityMode? = nil,
        dashboardAllAccounts: Bool = false,
        webUIEnabled: Bool = false,
        clock: any AgentBarClock = SystemClock())
    {
        self.configStore = configStore
        self.cache = cache
        self.providerOperations = providerOperations
        self.costOperations = costOperations
        self.refreshInterval = refreshInterval
        self.requestTimeout = requestTimeout
        self.healthVersion = healthVersion
        self.authorizer = authorizer
        self.tokenSource = tokenSource
        self.webUIEnabled = webUIEnabled
        self.authenticatedLimiters = Self.makeAuthenticatedLimiters(clock: clock)
        self.failedAuthLimiter = TokenBucketRateLimiter(capacity: 10, refillPerSecond: 1.0 / 6, clock: clock)
        self.dashboardIdentityMode = dashboardIdentityMode
        self.dashboardAllAccounts = dashboardAllAccounts
    }
}

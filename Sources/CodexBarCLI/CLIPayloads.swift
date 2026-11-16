import AgentBarKit
import CodexBarCore
import Foundation

struct ProviderPayload: Encodable {
    let provider: String
    var localLoginState: ClaudeNativeLoginState?
    var usageRetryAt: Date?
    var account: String?
    let cacheAccountKey: String?
    /// Transport-private metadata; never encoded in the usage contract.
    var dashboardAccount: DashboardUsageAccount?
    var dashboardAccountsIncomplete = false
    let version: String?
    let source: String
    let status: ProviderStatusPayload?
    let usageFreshness: UsageFreshness?
    var usage: UsageSnapshot?
    let rateWindowLabels: ProviderWindowLabelsPayload?
    let credits: CreditsSnapshot?
    let resetCredits: ProviderResetCreditsPayload?
    let antigravityPlanInfo: AntigravityPlanInfoSummary?
    var openaiDashboard: OpenAIDashboardSnapshot?
    var diagnostic: String?
    var error: ProviderErrorPayload?
    let pace: ProviderPacePayload?
    /// Seconds since the menu bar app fetched this usage; set only when `source` is `agentbar-app`.
    var ageSeconds: Int?
    /// Present only when a typed source identity matches a mapping that has an annotation.
    var accountAnnotations: UsageAccountAnnotationPayload?

    private enum CodingKeys: String, CodingKey {
        case provider
        case localLoginState, usageRetryAt
        case account
        case version
        case source
        case status
        case usage
        case usageFreshness
        case rateWindowLabels
        case credits
        case resetCredits
        case antigravityPlanInfo
        case openaiDashboard
        case diagnostic
        case error
        case pace
        case ageSeconds
        case accountAnnotations
    }

    init(
        provider: UsageProvider,
        account: String?,
        cacheAccountKey: String? = nil,
        version: String?,
        source: String,
        status: ProviderStatusPayload?,
        usage: UsageSnapshot?,
        credits: CreditsSnapshot?,
        antigravityPlanInfo: AntigravityPlanInfoSummary?,
        openaiDashboard: OpenAIDashboardSnapshot?,
        error: ProviderErrorPayload?,
        diagnostic: String? = nil,
        pace: ProviderPacePayload? = nil,
        now: Date)
    {
        self.init(
            providerID: provider.rawValue,
            account: account,
            cacheAccountKey: cacheAccountKey,
            version: version,
            source: source,
            status: status,
            usage: usage,
            credits: credits,
            antigravityPlanInfo: antigravityPlanInfo,
            openaiDashboard: openaiDashboard,
            error: error,
            diagnostic: diagnostic,
            pace: pace,
            now: now)
    }

    init(
        providerID: String,
        account: String?,
        cacheAccountKey: String? = nil,
        version: String?,
        source: String,
        status: ProviderStatusPayload?,
        usage: UsageSnapshot?,
        credits: CreditsSnapshot?,
        antigravityPlanInfo: AntigravityPlanInfoSummary?,
        openaiDashboard: OpenAIDashboardSnapshot?,
        error: ProviderErrorPayload?,
        diagnostic: String? = nil,
        pace: ProviderPacePayload? = nil,
        now: Date)
    {
        self.provider = providerID
        self.account = account
        self.cacheAccountKey = cacheAccountKey
        self.version = version
        self.source = source
        self.status = status
        self.usageFreshness = usage.map { CLIUsagePresentation.freshness($0, now: now) }
        self.usage = self.usageFreshness == .stale ? usage?.withDataConfidence(.unknown) : usage
        self.rateWindowLabels = Self.makeRateWindowLabels(providerID: providerID, usage: usage)
        self.credits = credits
        self.resetCredits = usage?.codexResetCredits.map { ProviderResetCreditsPayload($0, now: now) }
        self.antigravityPlanInfo = antigravityPlanInfo
        self.openaiDashboard = openaiDashboard
        self.diagnostic = diagnostic
        self.error = error
        self.pace = pace
    }

    private static func makeRateWindowLabels(
        providerID: String,
        usage: UsageSnapshot?) -> ProviderWindowLabelsPayload?
    {
        guard let usage, let provider = UsageProvider(rawValue: providerID),
              usage.primary != nil || usage.secondary != nil || usage.tertiary != nil else { return nil }
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let labels = descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: usage)
        // Provider-specific by design: preserve legacy Claude weekly-primary storage with a weekly JSON label.
        return ProviderWindowLabelsPayload(
            primary: usage.primary == nil ? nil :
                (provider == .claude && usage.primary?.windowMinutes == 10080 ? labels.secondary : labels.primary),
            secondary: usage.secondary == nil ? nil : labels.secondary,
            tertiary: usage.tertiary == nil ? nil : labels.tertiary)
    }
}

struct ProviderResetCreditsPayload: Encodable {
    let available: Int
    let nextExpiresAt: Date?

    init(_ snapshot: CodexRateLimitResetCreditsSnapshot, now: Date) {
        let inventory = snapshot.availableInventory(at: now)
        self.available = inventory.count
        self.nextExpiresAt = inventory.nextExpiringCredit?.expiresAt
    }
}

struct ProviderWindowLabelsPayload: Encodable, Equatable {
    let primary: String?
    let secondary: String?
    let tertiary: String?
}

struct ProviderPacePayload: Encodable {
    let primary: PacePayload?
    let secondary: PacePayload?
    let tertiary: PacePayload?
}

struct PacePayload: Encodable {
    let stage: String
    /// Rounded (used − expected); positive = deficit, negative = reserve.
    let deltaPercent: Double
    let expectedUsedPercent: Double
    let willLastToReset: Bool
    let etaSeconds: TimeInterval?
    /// Always absent in CLI output; kept for schema parity.
    let runOutProbability: Double?
    let summary: String
}

struct ProviderStatusPayload: Encodable {
    let indicator: ProviderStatusIndicator
    let description: String?
    let updatedAt: Date?
    let url: String

    var descriptionSuffix: String {
        guard let description, !description.isEmpty else { return "" }
        return " – \(description)"
    }
}

extension ProviderStatusIndicator {
    var cliLabel: String {
        switch self {
        case .none: "Operational"
        case .minor: "Partial outage"
        case .major: "Major outage"
        case .critical: "Critical issue"
        case .maintenance: "Maintenance"
        case .unknown: "Status unknown"
        }
    }
}

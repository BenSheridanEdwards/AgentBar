import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeOAuthRateLimitResilienceTests {
    @MainActor
    @Test(arguments: [true, false])
    func `typed OAuth backoff is neutral on the card and Overview`(hasUsage: Bool) async throws {
        if hasUsage {
            ClaudeNativeCLIUsageTests()
                .`native card text keeps login state separate from retained age and retry deadline`()
        } else {
            ClaudeNativeCLIUsageTests()
                .`native card without a measurement shows neutral retry and separate signed in state`()
        }
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @Test
    func `classifier accepts only the canonical O auth rate limit`() {
        let canonical = ClaudeOAuthFetchError.usageRateLimitDescription

        #expect(ClaudeUsageError.isClaudeOAuthUsageRateLimit(ClaudeOAuthFetchError.rateLimited(retryAfter: nil)))
        #expect(ClaudeUsageError.isClaudeOAuthUsageRateLimit(ClaudeUsageError.oauthFailed(canonical)))
        #expect(!ClaudeUsageError.isClaudeOAuthUsageRateLimit(ClaudeUsageError.oauthFailed(canonical + " extra")))
        #expect(!ClaudeUsageError.isClaudeOAuthUsageRateLimit(ClaudeUsageError.oauthFailed("rate limited")))
        #expect(!ClaudeUsageError.isClaudeOAuthUsageRateLimit(ClaudeUsageError.oauthFailed("HTTP 429")))
        #expect(!ClaudeUsageError.isClaudeOAuthUsageRateLimit(NSError(
            domain: "test",
            code: 429,
            userInfo: [NSLocalizedDescriptionKey: canonical])))
    }

    @MainActor
    @Test
    func `stable unscoped O auth refresh keeps the prior card on rate limit`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @MainActor
    @Test
    func `missing prior card surfaces the O auth rate limit`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @MainActor
    @Test
    func `segmented account keeps only its exact O auth cache without recording history`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @MainActor
    @Test
    func `edited account cannot reuse its previous O auth cache`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @MainActor
    @Test
    func `stacked accounts keep exact O auth caches without recording cached history`() async throws {
        try await ClaudeNativeRefreshTests()
            .`app manual refresh discovers identity during backoff and retains the measured age`()
    }

    @MainActor
    @Test
    func `equally named fixtures keep preferences and config independent`() throws {
        let first = try self.makeStore(suite: "ClaudeOAuthRateLimit-shared", layout: .stacked)
        let second = try self.makeStore(suite: "ClaudeOAuthRateLimit-shared", layout: .segmented)
        #expect(first.settings.multiAccountMenuLayout == .stacked)
        #expect(second.settings.multiAccountMenuLayout == .segmented)
        #expect(first.settings.configStore.fileURL != second.settings.configStore.fileURL)
        first.settings.userDefaults.set("first", forKey: "fixture-owner")
        second.settings.userDefaults.set("second", forKey: "fixture-owner")
        #expect(first.settings.userDefaults.string(forKey: "fixture-owner") == "first")
    }

    @MainActor
    private func makeStore(
        suite: String,
        layout: MultiAccountMenuLayout = .segmented) throws -> UsageStore
    {
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.claudeOAuthKeychainPromptMode = .never
        settings.multiAccountMenuLayout = layout
        let metadata = try #require(ProviderRegistry.shared.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: metadata, enabled: true)
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }

    @MainActor
    private func installRateLimitDescriptor(_ store: UsageStore, retryAt: Date? = nil) throws {
        let baseSpec = try #require(store.providerSpecs[.claude])
        let descriptor = ProviderDescriptor(
            id: .claude,
            metadata: baseSpec.descriptor.metadata,
            branding: baseSpec.descriptor.branding,
            tokenCost: baseSpec.descriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .oauth],
                pipeline: ProviderFetchPipeline { _ in [ClaudeOAuthRateLimitStrategy(retryAt: retryAt)] }),
            cli: baseSpec.descriptor.cli)
        store.providerSpecs[.claude] = ProviderSpec(
            style: baseSpec.style,
            isEnabled: baseSpec.isEnabled,
            descriptor: descriptor,
            makeFetchContext: baseSpec.makeFetchContext)
    }

    private func refreshWithStableClaudeCredentials(_ store: UsageStore) async {
        await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let missingCredentialsURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(missingCredentialsURL) {
                await store.refreshProvider(.claude)
            }
        }
    }

    @MainActor
    private func seedAccountSnapshot(
        store: UsageStore,
        account: ProviderTokenAccount,
        snapshot: UsageSnapshot)
    {
        self.seedAccountSnapshots(store: store, values: [(account, snapshot)])
    }

    @MainActor
    private func seedAccountSnapshots(
        store: UsageStore,
        values: [(ProviderTokenAccount, UsageSnapshot)])
    {
        store.accountSnapshots[.claude] = values.map { account, snapshot in
            TokenAccountUsageSnapshot(
                account: account,
                snapshot: snapshot,
                error: nil,
                sourceLabel: "oauth",
                cacheKey: store.tokenAccountSnapshotCacheKey(provider: .claude, account: account))
        }
    }

    private func snapshot(usedPercent: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: usedPercent,
                windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 1_900_000_000 + usedPercent),
                resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000 + usedPercent),
            identity: ProviderIdentitySnapshot(
                providerID: .claude,
                accountEmail: "test@example.com",
                accountOrganization: nil,
                loginMethod: "OAuth"))
    }
}

private struct ClaudeOAuthRateLimitStrategy: ProviderFetchStrategy {
    let id = "test.claude-oauth-rate-limit"
    let kind: ProviderFetchKind = .oauth
    var retryAt: Date?

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        if let retryAt { throw ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt) }
        throw ClaudeUsageError.oauthFailed(ClaudeOAuthFetchError.usageRateLimitDescription)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

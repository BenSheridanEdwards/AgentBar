import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeResilienceTests {
    @Test
    func `cancelled Claude refresh never publishes an error`() async throws {
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                let store = try await MainActor.run {
                    let settings = Self.makeSettingsStore(suite: "ClaudeResilienceTests-cancellation")
                    settings.refreshFrequency = .manual
                    settings.statusChecksEnabled = false
                    settings.claudeUsageDataSource = .cli
                    settings.claudeOAuthKeychainPromptMode = .never

                    let metadata = ProviderRegistry.shared.metadata
                    for provider in UsageProvider.allCases {
                        try settings.setProviderEnabled(
                            provider: provider,
                            metadata: #require(metadata[provider]),
                            enabled: provider == .claude)
                    }

                    let store = UsageStore(
                        fetcher: UsageFetcher(environment: [:]),
                        browserDetection: BrowserDetection(cacheTTL: 0),
                        settings: settings,
                        startupBehavior: .testing,
                        environmentBase: [:])
                    let baseSpec = try #require(store.providerSpecs[.claude])
                    let descriptor = ProviderDescriptor(
                        id: .claude,
                        metadata: baseSpec.descriptor.metadata,
                        branding: baseSpec.descriptor.branding,
                        tokenCost: baseSpec.descriptor.tokenCost,
                        fetchPlan: ProviderFetchPlan(
                            sourceModes: [.cli],
                            pipeline: ProviderFetchPipeline { _ in [CancellationFetchStrategy()] }),
                        cli: baseSpec.descriptor.cli)
                    store.providerSpecs[.claude] = ProviderSpec(
                        style: baseSpec.style,
                        isEnabled: baseSpec.isEnabled,
                        descriptor: descriptor,
                        makeFetchContext: baseSpec.makeFetchContext)
                    store._test_providerFetchOutcomeOverride = { [weak store] provider in
                        guard let store else {
                            return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
                        }
                        return await descriptor.fetchOutcome(context: store.makeFetchContext(
                            provider: provider, override: nil))
                    }
                    return store
                }

                try await Self.refreshWithinDeadline(store)
                let result = await MainActor.run {
                    (
                        hasSnapshot: store.snapshot(for: .claude) != nil,
                        error: store.error(for: .claude))
                }

                #expect(!result.hasSnapshot)
                #expect(result.error == nil)
            }
        }
    }

    @Test
    func `superseded credential change clears prior Claude state after cancellation`() async throws {
        try await KeychainCacheStore.withServiceOverrideForTesting("com.steipete.codexbar.cache.tests.\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }

            try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                let fileURL = tempDir.appendingPathComponent("credentials.json")
                try Data("{}".utf8).write(to: fileURL)

                try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                    #expect(ClaudeOAuthCredentialsStore.invalidateCacheIfCredentialsFileChanged())
                    let cancellations = CredentialSwapCancellationSequence(credentialsFileURL: fileURL)

                    let store = try await MainActor.run {
                        let settings = Self.makeSettingsStore(suite: "ClaudeResilienceTests-cancelled-auth-change")
                        settings.refreshFrequency = .manual
                        settings.statusChecksEnabled = false
                        settings.claudeUsageDataSource = .cli
                        settings.claudeOAuthKeychainPromptMode = .never

                        let metadata = ProviderRegistry.shared.metadata
                        for provider in UsageProvider.allCases {
                            try settings.setProviderEnabled(
                                provider: provider,
                                metadata: #require(metadata[provider]),
                                enabled: provider == .claude)
                        }

                        let store = UsageStore(
                            fetcher: UsageFetcher(environment: [:]),
                            browserDetection: BrowserDetection(cacheTTL: 0),
                            settings: settings,
                            startupBehavior: .testing,
                            environmentBase: [:])
                        store._setSnapshotForTesting(
                            UsageSnapshot(
                                primary: RateWindow(
                                    usedPercent: 12,
                                    windowMinutes: 300,
                                    resetsAt: nil,
                                    resetDescription: nil),
                                secondary: nil,
                                updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                identity: ProviderIdentitySnapshot(
                                    providerID: .claude,
                                    accountEmail: "old@example.com",
                                    accountOrganization: nil,
                                    loginMethod: "Pro")),
                            provider: .claude)
                        store._setTokenSnapshotForTesting(
                            CostUsageTokenSnapshot(
                                sessionTokens: 4200,
                                sessionCostUSD: 1.25,
                                last30DaysTokens: 42000,
                                last30DaysCostUSD: 12.50,
                                daily: [],
                                updatedAt: Date(timeIntervalSince1970: 1_800_000_001)),
                            provider: .claude)

                        let baseSpec = try #require(store.providerSpecs[.claude])
                        let descriptor = ProviderDescriptor(
                            id: .claude,
                            metadata: baseSpec.descriptor.metadata,
                            branding: baseSpec.descriptor.branding,
                            tokenCost: baseSpec.descriptor.tokenCost,
                            fetchPlan: ProviderFetchPlan(
                                sourceModes: [.cli],
                                pipeline: ProviderFetchPipeline { _ in
                                    [CancellationAfterCredentialSwapFetchStrategy(cancellations: cancellations)]
                                }),
                            cli: baseSpec.descriptor.cli)
                        store.providerSpecs[.claude] = ProviderSpec(
                            style: baseSpec.style,
                            isEnabled: baseSpec.isEnabled,
                            descriptor: descriptor,
                            makeFetchContext: baseSpec.makeFetchContext)
                        store._test_providerFetchOutcomeOverride = { [weak store] provider in
                            guard let store else {
                                return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
                            }
                            return await descriptor.fetchOutcome(context: store.makeFetchContext(
                                provider: provider, override: nil))
                        }
                        return store
                    }

                    let olderRefresh = Task {
                        try await Self.refreshWithinDeadline(store)
                    }
                    try await cancellations.waitUntilStarted(count: 1)
                    let newerRefresh = Task {
                        try await Self.refreshWithinDeadline(store)
                    }
                    try await newerRefresh.value
                    try await olderRefresh.value
                    let result = await MainActor.run {
                        (
                            hasSnapshot: store.snapshot(for: .claude) != nil,
                            hasTokenSnapshot: store.tokenSnapshot(for: .claude) != nil,
                            error: store.error(for: .claude))
                    }

                    #expect(!result.hasSnapshot)
                    #expect(!result.hasTokenSnapshot)
                    #expect(result.error == nil)
                }
            }
        }
    }

    @Test
    func `suppresses single flake when prior data exists`() {
        var gate = ConsecutiveFailureGate()
        let firstFailure = gate.shouldSurfaceError(onFailureWithPriorData: true)
        let secondFailure = gate.shouldSurfaceError(onFailureWithPriorData: true)
        #expect(firstFailure == false)
        #expect(secondFailure == true)
    }

    @Test
    func `surfaces failure without prior data`() {
        var gate = ConsecutiveFailureGate()
        let shouldSurface = gate.shouldSurfaceError(onFailureWithPriorData: false)
        #expect(shouldSurface)
    }

    @Test
    func `resets after success`() {
        var gate = ConsecutiveFailureGate()
        _ = gate.shouldSurfaceError(onFailureWithPriorData: true)
        gate.recordSuccess()
        let shouldSurface = gate.shouldSurfaceError(onFailureWithPriorData: true)
        #expect(shouldSurface == false)
    }

    @Test
    func `timeout keeps prior Claude snapshot without surfacing repeated failure`() async throws {
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                let (store, prior) = try await MainActor.run {
                    let settings = Self.makeSettingsStore(suite: "ClaudeResilienceTests-timeout-cache")
                    settings.refreshFrequency = .manual
                    settings.statusChecksEnabled = false
                    settings.claudeUsageDataSource = .cli

                    let metadata = ProviderRegistry.shared.metadata
                    for provider in UsageProvider.allCases {
                        try settings.setProviderEnabled(
                            provider: provider,
                            metadata: #require(metadata[provider]),
                            enabled: provider == .claude)
                    }

                    let store = UsageStore(
                        fetcher: UsageFetcher(environment: [:]),
                        browserDetection: BrowserDetection(cacheTTL: 0),
                        settings: settings,
                        startupBehavior: .testing,
                        environmentBase: [:])
                    let prior = UsageSnapshot(
                        primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                        secondary: RateWindow(
                            usedPercent: 34,
                            windowMinutes: 10080,
                            resetsAt: nil,
                            resetDescription: nil),
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                        identity: ProviderIdentitySnapshot(
                            providerID: .claude,
                            accountEmail: "claude@example.com",
                            accountOrganization: nil,
                            loginMethod: "Pro"))
                    store._setSnapshotForTesting(prior, provider: .claude)

                    let baseSpec = try #require(store.providerSpecs[.claude])
                    let descriptor = ProviderDescriptor(
                        id: .claude,
                        metadata: baseSpec.descriptor.metadata,
                        branding: baseSpec.descriptor.branding,
                        tokenCost: baseSpec.descriptor.tokenCost,
                        fetchPlan: ProviderFetchPlan(
                            sourceModes: [.cli],
                            pipeline: ProviderFetchPipeline { _ in [TimeoutFetchStrategy()] }),
                        cli: baseSpec.descriptor.cli)
                    store.providerSpecs[.claude] = ProviderSpec(
                        style: baseSpec.style,
                        isEnabled: baseSpec.isEnabled,
                        descriptor: descriptor,
                        makeFetchContext: baseSpec.makeFetchContext)
                    store._test_providerFetchOutcomeOverride = { [weak store] provider in
                        guard let store else {
                            return ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
                        }
                        return await descriptor.fetchOutcome(context: store.makeFetchContext(
                            provider: provider, override: nil))
                    }
                    return (store, prior)
                }

                try await Self.refreshWithinDeadline(store)
                let firstResult = await MainActor.run {
                    (
                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                        hasError: store.error(for: .claude) != nil)
                }

                #expect(firstResult.updatedAt == prior.updatedAt)
                #expect(!firstResult.hasError)

                try await Self.refreshWithinDeadline(store)
                let secondResult = await MainActor.run {
                    (
                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                        hasError: store.error(for: .claude) != nil)
                }

                #expect(secondResult.updatedAt == prior.updatedAt)
                #expect(!secondResult.hasError)
            }
        }
    }

    @Test
    func `keychain change does not affect normal Claude refresh`() async throws {
        try await KeychainCacheStore.withServiceOverrideForTesting("com.steipete.codexbar.cache.tests.\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }

            let storedFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 1,
                createdAt: 1,
                persistentRefHash: "old")
            let currentFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 2,
                createdAt: 1,
                persistentRefHash: "new")
            let fingerprintStore = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprintStore(
                fingerprint: storedFingerprint)

            try await ClaudeOAuthCredentialsStore.withClaudeKeychainFingerprintStoreOverrideForTesting(
                fingerprintStore)
            {
                try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    try await ClaudeOAuthCredentialsStore.withKeychainAccessOverrideForTesting(false) {
                        try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                            try await ClaudeOAuthKeychainAccessGate.withShouldAllowPromptOverrideForTesting(true) {
                                try await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                                    data: nil,
                                    fingerprint: currentFingerprint)
                                {
                                    try await ClaudeOAuthCredentialsStore
                                        .withIsolatedCredentialsFileTrackingForTesting {
                                            let tempDir = FileManager.default.temporaryDirectory
                                                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                                            try FileManager.default.createDirectory(
                                                at: tempDir,
                                                withIntermediateDirectories: true)
                                            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

                                            try await ClaudeOAuthCredentialsStore
                                                .withCredentialsURLOverrideForTesting(fileURL) {
                                                    let store = try await MainActor.run {
                                                        let settings = Self.makeSettingsStore(
                                                            suite: "ClaudeResilienceTests-keychain-auth-change")
                                                        settings.refreshFrequency = .manual
                                                        settings.statusChecksEnabled = false
                                                        settings.claudeUsageDataSource = .cli

                                                        let metadata = ProviderRegistry.shared.metadata
                                                        for provider in UsageProvider.allCases {
                                                            try settings.setProviderEnabled(
                                                                provider: provider,
                                                                metadata: #require(metadata[provider]),
                                                                enabled: provider == .claude)
                                                        }

                                                        let store = UsageStore(
                                                            fetcher: UsageFetcher(environment: [:]),
                                                            browserDetection: BrowserDetection(cacheTTL: 0),
                                                            settings: settings,
                                                            startupBehavior: .testing,
                                                            environmentBase: [:])
                                                        let prior = UsageSnapshot(
                                                            primary: RateWindow(
                                                                usedPercent: 12,
                                                                windowMinutes: 300,
                                                                resetsAt: nil,
                                                                resetDescription: nil),
                                                            secondary: nil,
                                                            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                            identity: ProviderIdentitySnapshot(
                                                                providerID: .claude,
                                                                accountEmail: "old@example.com",
                                                                accountOrganization: nil,
                                                                loginMethod: "Pro"))
                                                        store._setSnapshotForTesting(prior, provider: .claude)

                                                        let baseSpec = try #require(store.providerSpecs[.claude])
                                                        let descriptor = ProviderDescriptor(
                                                            id: .claude,
                                                            metadata: baseSpec.descriptor.metadata,
                                                            branding: baseSpec.descriptor.branding,
                                                            tokenCost: baseSpec.descriptor.tokenCost,
                                                            fetchPlan: ProviderFetchPlan(
                                                                sourceModes: [.cli],
                                                                pipeline: ProviderFetchPipeline { _ in
                                                                    [TimeoutFetchStrategy()]
                                                                }),
                                                            cli: baseSpec.descriptor.cli)
                                                        store.providerSpecs[.claude] = ProviderSpec(
                                                            style: baseSpec.style,
                                                            isEnabled: baseSpec.isEnabled,
                                                            descriptor: descriptor,
                                                            makeFetchContext: baseSpec.makeFetchContext)
                                                        store
                                                            ._test_providerFetchOutcomeOverride =
                                                            { [weak store] provider in
                                                                guard let store else {
                                                                    return ProviderFetchOutcome(
                                                                        result: .failure(CancellationError()),
                                                                        attempts: [])
                                                                }
                                                                return await descriptor
                                                                    .fetchOutcome(context: store.makeFetchContext(
                                                                        provider: provider,
                                                                        override: nil))
                                                            }
                                                        return store
                                                    }

                                                    try await Self.refreshWithinDeadline(store)
                                                    let result = await MainActor.run {
                                                        (
                                                            hasSnapshot: store.snapshot(for: .claude) != nil,
                                                            hasError: store.error(for: .claude) != nil,
                                                            storedFingerprint: fingerprintStore.fingerprint)
                                                    }

                                                    #expect(result.hasSnapshot)
                                                    #expect(!result.hasError)
                                                    #expect(result.storedFingerprint == storedFingerprint)
                                                }
                                        }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test
    func `keychain removal does not affect normal Claude refresh`() async throws {
        try await KeychainCacheStore.withServiceOverrideForTesting("com.steipete.codexbar.cache.tests.\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }

            let storedFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 1,
                createdAt: 1,
                persistentRefHash: "old")
            let fingerprintStore = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprintStore(
                fingerprint: storedFingerprint)
            let keychainStore = ClaudeOAuthCredentialsStore.ClaudeKeychainOverrideStore(data: nil, fingerprint: nil)

            try await ClaudeOAuthCredentialsStore.withClaudeKeychainFingerprintStoreOverrideForTesting(
                fingerprintStore)
            {
                try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    try await ClaudeOAuthCredentialsStore.withKeychainAccessOverrideForTesting(false) {
                        try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                            try await ClaudeOAuthKeychainAccessGate.withShouldAllowPromptOverrideForTesting(true) {
                                try await ClaudeOAuthCredentialsStore.withMutableClaudeKeychainOverrideStoreForTesting(
                                    keychainStore)
                                {
                                    try await ClaudeOAuthCredentialsStore
                                        .withIsolatedCredentialsFileTrackingForTesting {
                                            let tempDir = FileManager.default.temporaryDirectory
                                                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                                            try FileManager.default.createDirectory(
                                                at: tempDir,
                                                withIntermediateDirectories: true)
                                            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

                                            try await ClaudeOAuthCredentialsStore
                                                .withCredentialsURLOverrideForTesting(fileURL) {
                                                    let store = try await MainActor.run {
                                                        let settings = Self.makeSettingsStore(
                                                            suite: "ClaudeResilienceTests-keychain-auth-removal")
                                                        settings.refreshFrequency = .manual
                                                        settings.statusChecksEnabled = false
                                                        settings.claudeUsageDataSource = .cli

                                                        let metadata = ProviderRegistry.shared.metadata
                                                        for provider in UsageProvider.allCases {
                                                            try settings.setProviderEnabled(
                                                                provider: provider,
                                                                metadata: #require(metadata[provider]),
                                                                enabled: provider == .claude)
                                                        }

                                                        let store = UsageStore(
                                                            fetcher: UsageFetcher(environment: [:]),
                                                            browserDetection: BrowserDetection(cacheTTL: 0),
                                                            settings: settings,
                                                            startupBehavior: .testing,
                                                            environmentBase: [:])
                                                        let prior = UsageSnapshot(
                                                            primary: RateWindow(
                                                                usedPercent: 12,
                                                                windowMinutes: 300,
                                                                resetsAt: nil,
                                                                resetDescription: nil),
                                                            secondary: nil,
                                                            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                            identity: ProviderIdentitySnapshot(
                                                                providerID: .claude,
                                                                accountEmail: "old@example.com",
                                                                accountOrganization: nil,
                                                                loginMethod: "Pro"))
                                                        store._setSnapshotForTesting(prior, provider: .claude)

                                                        let baseSpec = try #require(store.providerSpecs[.claude])
                                                        let descriptor = ProviderDescriptor(
                                                            id: .claude,
                                                            metadata: baseSpec.descriptor.metadata,
                                                            branding: baseSpec.descriptor.branding,
                                                            tokenCost: baseSpec.descriptor.tokenCost,
                                                            fetchPlan: ProviderFetchPlan(
                                                                sourceModes: [.cli],
                                                                pipeline: ProviderFetchPipeline { _ in
                                                                    [TimeoutFetchStrategy()]
                                                                }),
                                                            cli: baseSpec.descriptor.cli)
                                                        store.providerSpecs[.claude] = ProviderSpec(
                                                            style: baseSpec.style,
                                                            isEnabled: baseSpec.isEnabled,
                                                            descriptor: descriptor,
                                                            makeFetchContext: baseSpec.makeFetchContext)
                                                        store
                                                            ._test_providerFetchOutcomeOverride =
                                                            { [weak store] provider in
                                                                guard let store else {
                                                                    return ProviderFetchOutcome(
                                                                        result: .failure(CancellationError()),
                                                                        attempts: [])
                                                                }
                                                                return await descriptor
                                                                    .fetchOutcome(context: store.makeFetchContext(
                                                                        provider: provider,
                                                                        override: nil))
                                                            }
                                                        return store
                                                    }

                                                    try await Self.refreshWithinDeadline(store)
                                                    let result = await MainActor.run {
                                                        (
                                                            hasSnapshot: store.snapshot(for: .claude) != nil,
                                                            hasError: store.error(for: .claude) != nil,
                                                            storedFingerprint: fingerprintStore.fingerprint)
                                                    }

                                                    #expect(result.hasSnapshot)
                                                    #expect(!result.hasError)
                                                    #expect(result.storedFingerprint == storedFingerprint)
                                                }
                                        }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension ClaudeResilienceTests {
    @Test
    func `keychain probe denial preserves prior Claude snapshot for transient failure`() async throws {
        try await KeychainCacheStore.withServiceOverrideForTesting("com.steipete.codexbar.cache.tests.\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }

            let storedFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 1,
                createdAt: 1,
                persistentRefHash: "old")
            let fingerprintStore = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprintStore(
                fingerprint: storedFingerprint)
            let deniedStore = ClaudeOAuthKeychainAccessGate.DeniedUntilStore()
            deniedStore.deniedUntil = Date(timeIntervalSinceNow: 3600)

            try await ClaudeOAuthCredentialsStore.withClaudeKeychainFingerprintStoreOverrideForTesting(
                fingerprintStore)
            {
                try await ClaudeOAuthKeychainAccessGate.withDeniedUntilStoreOverrideForTesting(deniedStore) {
                    try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
                            let tempDir = FileManager.default.temporaryDirectory
                                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

                            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                                let (store, prior) = try await MainActor.run {
                                    let settings = Self.makeSettingsStore(
                                        suite: "ClaudeResilienceTests-keychain-denial")
                                    settings.refreshFrequency = .manual
                                    settings.statusChecksEnabled = false
                                    settings.claudeUsageDataSource = .cli

                                    let metadata = ProviderRegistry.shared.metadata
                                    for provider in UsageProvider.allCases {
                                        try settings.setProviderEnabled(
                                            provider: provider,
                                            metadata: #require(metadata[provider]),
                                            enabled: provider == .claude)
                                    }

                                    let store = UsageStore(
                                        fetcher: UsageFetcher(environment: [:]),
                                        browserDetection: BrowserDetection(cacheTTL: 0),
                                        settings: settings,
                                        startupBehavior: .testing,
                                        environmentBase: [:])
                                    let prior = UsageSnapshot(
                                        primary: RateWindow(
                                            usedPercent: 12,
                                            windowMinutes: 300,
                                            resetsAt: nil,
                                            resetDescription: nil),
                                        secondary: nil,
                                        updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                        identity: ProviderIdentitySnapshot(
                                            providerID: .claude,
                                            accountEmail: "old@example.com",
                                            accountOrganization: nil,
                                            loginMethod: "Pro"))
                                    store._setSnapshotForTesting(prior, provider: .claude)

                                    let baseSpec = try #require(store.providerSpecs[.claude])
                                    let descriptor = ProviderDescriptor(
                                        id: .claude,
                                        metadata: baseSpec.descriptor.metadata,
                                        branding: baseSpec.descriptor.branding,
                                        tokenCost: baseSpec.descriptor.tokenCost,
                                        fetchPlan: ProviderFetchPlan(
                                            sourceModes: [.cli],
                                            pipeline: ProviderFetchPipeline { _ in [TimeoutFetchStrategy()] }),
                                        cli: baseSpec.descriptor.cli)
                                    store.providerSpecs[.claude] = ProviderSpec(
                                        style: baseSpec.style,
                                        isEnabled: baseSpec.isEnabled,
                                        descriptor: descriptor,
                                        makeFetchContext: baseSpec.makeFetchContext)
                                    store._test_providerFetchOutcomeOverride = { [weak store] provider in
                                        guard let store else {
                                            return ProviderFetchOutcome(
                                                result: .failure(CancellationError()),
                                                attempts: [])
                                        }
                                        return await descriptor.fetchOutcome(context: store.makeFetchContext(
                                            provider: provider, override: nil))
                                    }
                                    return (store, prior)
                                }

                                try await Self.refreshWithinDeadline(store)
                                let result = await MainActor.run {
                                    (
                                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                                        hasError: store.error(for: .claude) != nil,
                                        storedFingerprint: fingerprintStore.fingerprint)
                                }

                                #expect(result.updatedAt == prior.updatedAt)
                                #expect(!result.hasError)
                                #expect(result.storedFingerprint == storedFingerprint)
                            }
                        }
                    }
                }
            }
        }
    }

    @Test
    func `keychain change does not affect reset backfill`() async throws {
        try await KeychainCacheStore.withServiceOverrideForTesting("com.steipete.codexbar.cache.tests.\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }

            let resetDate = Date(timeIntervalSince1970: 1_900_000_000)
            let storedFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 1,
                createdAt: 1,
                persistentRefHash: "old")
            let currentFingerprint = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprint(
                modifiedAt: 2,
                createdAt: 1,
                persistentRefHash: "new")
            let fingerprintStore = ClaudeOAuthCredentialsStore.ClaudeKeychainFingerprintStore(
                fingerprint: storedFingerprint)

            try await ClaudeOAuthCredentialsStore.withClaudeKeychainFingerprintStoreOverrideForTesting(
                fingerprintStore)
            {
                try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    try await ClaudeOAuthCredentialsStore.withKeychainAccessOverrideForTesting(false) {
                        try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                            try await ClaudeOAuthKeychainAccessGate.withShouldAllowPromptOverrideForTesting(true) {
                                try await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                                    data: nil,
                                    fingerprint: currentFingerprint)
                                {
                                    try await ClaudeOAuthCredentialsStore
                                        .withIsolatedCredentialsFileTrackingForTesting {
                                            let tempDir = FileManager.default.temporaryDirectory
                                                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                                            try FileManager.default.createDirectory(
                                                at: tempDir,
                                                withIntermediateDirectories: true)
                                            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

                                            try await ClaudeOAuthCredentialsStore
                                                .withCredentialsURLOverrideForTesting(fileURL) {
                                                    let store = try await MainActor.run {
                                                        let settings = Self.makeSettingsStore(
                                                            suite: "ClaudeResilienceTests-keychain-auth-consumed")
                                                        settings.refreshFrequency = .manual
                                                        settings.statusChecksEnabled = false
                                                        settings.claudeUsageDataSource = .cli

                                                        let metadata = ProviderRegistry.shared.metadata
                                                        for provider in UsageProvider.allCases {
                                                            try settings.setProviderEnabled(
                                                                provider: provider,
                                                                metadata: #require(metadata[provider]),
                                                                enabled: provider == .claude)
                                                        }

                                                        let store = UsageStore(
                                                            fetcher: UsageFetcher(environment: [:]),
                                                            browserDetection: BrowserDetection(cacheTTL: 0),
                                                            settings: settings,
                                                            startupBehavior: .testing,
                                                            environmentBase: [:])
                                                        let prior = UsageSnapshot(
                                                            primary: RateWindow(
                                                                usedPercent: 12,
                                                                windowMinutes: 300,
                                                                resetsAt: resetDate,
                                                                resetDescription: "old reset"),
                                                            secondary: nil,
                                                            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                            identity: nil)
                                                        store._setSnapshotForTesting(prior, provider: .claude)
                                                        store.lastKnownResetSnapshots[.claude] = prior

                                                        let baseSpec = try #require(store.providerSpecs[.claude])
                                                        let descriptor = ProviderDescriptor(
                                                            id: .claude,
                                                            metadata: baseSpec.descriptor.metadata,
                                                            branding: baseSpec.descriptor.branding,
                                                            tokenCost: baseSpec.descriptor.tokenCost,
                                                            fetchPlan: ProviderFetchPlan(
                                                                sourceModes: [.cli],
                                                                pipeline: ProviderFetchPipeline { _ in
                                                                    [SuccessfulFetchStrategy()]
                                                                }),
                                                            cli: baseSpec.descriptor.cli)
                                                        store.providerSpecs[.claude] = ProviderSpec(
                                                            style: baseSpec.style,
                                                            isEnabled: baseSpec.isEnabled,
                                                            descriptor: descriptor,
                                                            makeFetchContext: baseSpec.makeFetchContext)
                                                        store
                                                            ._test_providerFetchOutcomeOverride =
                                                            { [weak store] provider in
                                                                guard let store else {
                                                                    return ProviderFetchOutcome(
                                                                        result: .failure(CancellationError()),
                                                                        attempts: [])
                                                                }
                                                                return await descriptor
                                                                    .fetchOutcome(context: store.makeFetchContext(
                                                                        provider: provider,
                                                                        override: nil))
                                                            }
                                                        return store
                                                    }

                                                    try await Self.refreshWithinDeadline(store)
                                                    let firstReset = await MainActor.run {
                                                        store.snapshot(for: .claude)?.primary?.resetsAt
                                                    }
                                                    #expect(firstReset == resetDate)
                                                    #expect(fingerprintStore.fingerprint == storedFingerprint)

                                                    await MainActor.run {
                                                        let seed = UsageSnapshot(
                                                            primary: RateWindow(
                                                                usedPercent: 10,
                                                                windowMinutes: 300,
                                                                resetsAt: resetDate,
                                                                resetDescription: "fresh reset"),
                                                            secondary: nil,
                                                            updatedAt: Date(timeIntervalSince1970: 1_800_000_050),
                                                            identity: nil)
                                                        store.lastKnownResetSnapshots[.claude] = seed
                                                    }

                                                    try await Self.refreshWithinDeadline(store)
                                                    let secondReset = await MainActor.run {
                                                        store.snapshot(for: .claude)?.primary?.resetsAt
                                                    }

                                                    #expect(secondReset == resetDate)
                                                    #expect(fingerprintStore.fingerprint == storedFingerprint)
                                                }
                                        }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private static func refreshWithinDeadline(_ store: UsageStore) async throws {
        var finished = false
        let refresh = Task { @MainActor in
            await store.refreshProvider(.claude)
            finished = true
        }
        defer { refresh.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !finished {
            try #require(ContinuousClock.now < deadline, "Claude refresh did not return")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private static func makeSettingsStore(suite: String) -> SettingsStore {
        let defaults = UserDefaults(suiteName: testDefaultsDomain(suite))!
        defaults.removePersistentDomain(forName: testDefaultsDomain(suite))
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore(),
            codexCookieStore: InMemoryCookieHeaderStore(),
            claudeCookieStore: InMemoryCookieHeaderStore(),
            cursorCookieStore: InMemoryCookieHeaderStore(),
            opencodeCookieStore: InMemoryCookieHeaderStore(),
            factoryCookieStore: InMemoryCookieHeaderStore(),
            minimaxCookieStore: InMemoryMiniMaxCookieStore(),
            minimaxAPITokenStore: InMemoryMiniMaxAPITokenStore(),
            kimiTokenStore: InMemoryKimiTokenStore(),
            augmentCookieStore: InMemoryCookieHeaderStore(),
            ampCookieStore: InMemoryCookieHeaderStore(),
            copilotTokenStore: InMemoryCopilotTokenStore(),
            tokenAccountStore: InMemoryTokenAccountStore())
        settings.providerDetectionCompleted = true
        return settings
    }
}

private struct TimeoutFetchStrategy: ProviderFetchStrategy {
    let id = "test.timeout"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw ClaudeStatusProbeError.timedOut
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private struct CancellationFetchStrategy: ProviderFetchStrategy {
    let id = "test.cancellation"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw CancellationError()
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private struct CancellationAfterCredentialSwapFetchStrategy: ProviderFetchStrategy {
    let id = "test.cancelled-credential-swap"
    let kind: ProviderFetchKind = .cli
    let cancellations: CredentialSwapCancellationSequence

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        try await self.cancellations.fetch()
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private actor CredentialSwapCancellationSequence {
    private let credentialsFileURL: URL
    private var starts = 0

    init(credentialsFileURL: URL) {
        self.credentialsFileURL = credentialsFileURL
    }

    func fetch() async throws -> ProviderFetchResult {
        self.starts += 1
        let call = self.starts
        if call == 1 {
            try Data("{\"updated\":true}".utf8).write(to: self.credentialsFileURL)
            try await Task.sleep(for: .seconds(60))
        }
        throw CancellationError()
    }

    func waitUntilStarted(count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while self.starts < count {
            try #require(ContinuousClock.now < deadline, "Injected strategy never started")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private struct SuccessfulFetchStrategy: ProviderFetchStrategy {
    let id = "test.successful"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        self.makeResult(
            usage: UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_800_000_100),
                identity: nil),
            sourceLabel: "CLI")
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

extension ClaudeResilienceTests {
    @MainActor
    private func nativeFixture(
        root: URL,
        email: ClaudeNativeFixtureBox<String>,
        clock: ClaudeNativeFixtureBox<Date> = .init(Date()),
        refresh: @escaping ClaudeNativeAccountCollector.Refresh) -> UsageStore
    {
        let settings = testSettingsStore(
            suiteName: "ClaudeResilienceTests-native",
            userDefaults: InMemoryUserDefaults(),
            config: CodexBarConfig(providers: [ProviderConfig(id: .claude, enabled: true)]))
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.costUsageEnabled = false
        let store = UsageStore(
            fetcher: .init(environment: ["HOME": root.path]),
            browserDetection: .init(homeDirectory: root.path),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": root.path])
        store._test_widgetSnapshotSaveOverride = { _ in }
        store.claudeNativeCollectorOverride = .init(
            mappings: ClaudeNativeAccountBindingTests.mappings,
            environment: ["HOME": root.path],
            store: .init(root: root),
            reader: .init(readFile: { _ in
                Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}".utf8)
            }),
            refresh: refresh,
            now: { clock.read() })
        return store
    }

    @MainActor
    private func nativeRefreshWithinDeadline(_ store: UsageStore) async throws {
        try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await Self.refreshWithinDeadline(store)
        }
    }

    @Test @MainActor
    func `native parse failure keeps only an owned stale row and authentication loss clears live usage`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let email = ClaudeNativeFixtureBox("fixture@gmail.com")
        let clock = ClaudeNativeFixtureBox(Date())
        let phase = ClaudeNativeFixtureBox(0)
        let now = Date()
        let store = self.nativeFixture(root: root, email: email, clock: clock) {
            switch phase.read() {
            case 0:
                .init(
                    identity: .init(email: email.read()),
                    state: .signedIn,
                    usage: ClaudeNativePresentationTests.usage(email: email.read(), now: now),
                    attested: true)
            case 1:
                .init(identity: .init(email: email.read()), state: .signedIn, issue: .usageUnavailable)
            default:
                .init(identity: .init(email: email.read()), state: .signedInAwaitingRefresh)
            }
        }
        try await self.nativeRefreshWithinDeadline(store)
        phase.update { $0 = 1 }
        clock.update { $0 = $0.addingTimeInterval(61) }
        try await self.nativeRefreshWithinDeadline(store)
        let stale = store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(stale?.snapshot?.updatedAt == now)
        #expect(stale?.accountEmail == email.read())
        #expect(stale?.usesLastKnownUsage == true)
        #expect(store.snapshot(for: .claude) == nil)
        #expect(store.errors[.claude] != nil)
        phase.update { $0 = 2 }
        clock.update { $0 = $0.addingTimeInterval(61) }
        try await self.nativeRefreshWithinDeadline(store)
        #expect(store.snapshot(for: .claude) == nil)
        #expect(store.claudeSwapMenuBarSnapshotOverride(for: .claude) == nil)
        #expect(store.errors[.claude] != nil)
    }

    @Test @MainActor
    func `repeated non probe transient failure still surfaces for selected account`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = self.nativeFixture(root: root, email: .init("fixture@gmail.com")) {
            Issue.record("Selected login must never use native collection")
            return .init(identity: nil, state: .unavailable)
        }
        store.settings.addTokenAccount(provider: .claude, label: "Selected", token: "sk-ant-oat-fixture")
        let account = try #require(store.settings.effectiveSelectedTokenAccount(for: .claude))
        let prior = ClaudeNativePresentationTests.usage(email: "selected@example.com", now: Date())
        store.snapshots[.claude] = prior
        store.lastKnownResetSnapshots[.claude] = prior
        store.cacheTokenAccountSnapshot(provider: .claude, account: account, snapshot: prior, sourceLabel: "oauth")
        store._test_providerFetchOutcomeOverride = { _ in
            .init(result: .failure(URLError(.networkConnectionLost)), attempts: [])
        }
        for _ in 0..<2 {
            try await Self.refreshWithinDeadline(store)
            #expect(store.errors[.claude] != nil)
            #expect(store.snapshot(for: .claude) == nil)
            #expect(store.lastKnownResetSnapshots[.claude] == nil)
            #expect(store.accountSnapshots[.claude]?.first?.snapshot == nil)
            #expect(store.accountSnapshots[.claude]?.first?.error != nil)
        }
    }

    @Test(arguments: [false, true]) @MainActor
    func `credentials change clears prior Claude snapshot for transient and non transient failure`(
        transient: Bool) async throws
    {
        try await self.checkNativeIdentityChange(transient: transient, success: false, duringFetch: false)
    }

    @Test @MainActor
    func `credentials change before fetch clears stale reset backfill`() async throws {
        try await self.checkNativeIdentityChange(transient: false, success: true, duringFetch: false)
    }

    @Test @MainActor
    func `credentials change during successful Claude fetch applies fresh snapshot without stale reset`() async throws {
        try await self.checkNativeIdentityChange(transient: false, success: true, duringFetch: true)
    }

    @MainActor
    private func checkNativeIdentityChange(transient: Bool, success: Bool, duringFetch: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let email = ClaudeNativeFixtureBox("fixture@gmail.com")
        let clock = ClaudeNativeFixtureBox(Date())
        let changed = ClaudeNativeFixtureBox(false)
        let oldReset = Date().addingTimeInterval(600)
        let store = self.nativeFixture(root: root, email: email, clock: clock) {
            if !changed.read() {
                return .init(
                    identity: .init(email: email.read()),
                    state: .signedIn,
                    usage: UsageSnapshot(
                        primary: .init(
                            usedPercent: 12,
                            windowMinutes: 300,
                            resetsAt: oldReset,
                            resetDescription: "old reset"),
                        secondary: nil,
                        updatedAt: Date(),
                        identity: .init(
                            providerID: .claude,
                            accountEmail: email.read(),
                            accountOrganization: nil,
                            loginMethod: nil)),
                    attested: true)
            }
            if duringFetch { email.update { $0 = "new@example.com" } }
            return .init(
                identity: .init(email: email.read()),
                state: success || transient ? .signedIn : .signedInAwaitingRefresh,
                usage: success ? ClaudeNativePresentationTests.usage(email: email.read(), now: Date()) : nil,
                attested: success,
                issue: transient ? .usageUnavailable : nil)
        }
        try await self.nativeRefreshWithinDeadline(store)
        #expect(store.snapshot(for: .claude)?.primary?.resetsAt == oldReset)
        #expect(store.lastKnownResetSnapshots[.claude]?.primary?.resetsAt == oldReset)
        changed.update { $0 = true }
        clock.update { $0 = $0.addingTimeInterval(61) }
        if !duringFetch { email.update { $0 = "new@example.com" } }
        try await self.nativeRefreshWithinDeadline(store)
        let live = store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(live?.accountEmail == "new@example.com")
        #expect(live?.snapshot?.accountEmail(for: .claude) != "fixture@gmail.com")
        #expect(live?.snapshot?.primary?.resetsAt == nil)
        #expect(store.snapshot(for: .claude)?.primary?.resetsAt == nil)
        #expect(store.lastKnownResetSnapshots[.claude]?.primary?.resetsAt == nil)
        if success {
            #expect(store.snapshot(for: .claude)?.accountEmail(for: .claude) == "new@example.com")
            #expect(store.errors[.claude] == nil)
        } else {
            #expect(store.snapshot(for: .claude) == nil)
            #expect(live?.snapshot == nil)
            #expect(store.errors[.claude] != nil)
        }
    }

    @Test @MainActor
    func `Auto keeps owned stale native rows separate when every source fails`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let email = ClaudeNativeFixtureBox("fixture@gmail.com")
        let clock = ClaudeNativeFixtureBox(Date())
        let failed = ClaudeNativeFixtureBox(false)
        let now = Date()
        let store = self.nativeFixture(root: root, email: email, clock: clock) {
            .init(
                identity: .init(email: email.read()),
                state: .signedIn,
                usage: failed.read() ? nil : ClaudeNativePresentationTests.usage(email: email.read(), now: now),
                attested: !failed.read(),
                issue: failed.read() ? .usageUnavailable : nil)
        }
        store.settings.claudeUsageDataSource = .auto
        try await self.nativeRefreshWithinDeadline(store)
        failed.update { $0 = true }
        clock.update { $0 = $0.addingTimeInterval(61) }
        try await self.nativeRefreshWithinDeadline(store)
        let live = store.claudeSwapAccountSnapshots.first { $0.isActive }
        #expect(live?.snapshot?.updatedAt == now)
        #expect(live?.accountEmail == "fixture@gmail.com")
        #expect(live?.usesLastKnownUsage == true)
        #expect(store.snapshot(for: .claude) == nil)
        #expect(store.errors[.claude] != nil)
        email.update { $0 = "new@example.com" }
        try await self.nativeRefreshWithinDeadline(store)
        #expect(store.claudeSwapAccountSnapshots.first { $0.isActive }?.snapshot == nil)
        #expect(store.snapshot(for: .claude) == nil)
    }
}

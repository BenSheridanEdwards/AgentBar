import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct ClaudeWebRecoveryMenuTests {
    @Test
    func `unauthorized error explains how to restore web usage`() {
        #expect(
            ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription ==
                "Sign in to claude.ai (or refresh Claude cookies) to load usage data.")
    }

    @Test
    func `desktop cookie errors offer no browser recovery action`() {
        let actions = self.actions(
            error: ClaudeWebAPIFetcher.FetchError.noDesktopSessionKeyFound.localizedDescription,
            source: .web,
            desktopCookies: true)
        #expect(!actions.contains { $0.1 == .providerSettings(.claude) })
        #expect(!actions.contains { $0.1 == .loginToProvider(url: "https://claude.ai/") })
    }

    private func makeSettings(root: URL) -> SettingsStore {
        SettingsStore(
            userDefaults: InMemoryUserDefaults(),
            configStore: CodexBarConfigStore(fileURL: root.appendingPathComponent("config.json")),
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
            tokenAccountStore: InMemoryTokenAccountStore(fileURL: root.appendingPathComponent("accounts.json")),
            antigravityOAuthCredentialsStore: AntigravityOAuthCredentialsStore(
                fileURL: root.appendingPathComponent("antigravity.json")),
            keychainAccessPolicy: SettingsStoreKeychainAccessPolicy(
                setDisabled: { _ in }, isExplicitlyDisabled: { false }),
            performInitialProviderDetection: false)
    }

    private func actions(
        error: String? = nil,
        source: ClaudeUsageDataSource,
        cookieSource: ProviderCookieSource = .auto,
        desktopCookies: Bool = false,
        selectedSessionKey: Bool = false,
        authenticatedAccountEmail: String? = nil,
        snapshot: UsageSnapshot? = nil,
        rawSourceLabel: String? = nil,
        attempts: [ProviderFetchAttempt] = []) -> [(String, MenuDescriptor.MenuAction)]
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeWebRecoveryMenuTests-\(UUID().uuidString)", isDirectory: true)
        let settings = self.makeSettings(root: root)
        defer {
            settings.configFileWatcher?.stop()
            try? FileManager.default.removeItem(at: root)
        }
        settings.claudeUsageDataSource = source
        if selectedSessionKey {
            settings.addTokenAccount(provider: .claude, label: "Session", token: "sk-ant-session-token")
        }
        settings.claudeCookieSource = cookieSource
        settings.claudeDesktopCookiesEnabled = desktopCookies
        let fetcher = UsageFetcher()
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        if let snapshot {
            store._setSnapshotForTesting(snapshot, provider: .claude)
        } else if authenticatedAccountEmail != nil {
            store._setSnapshotForTesting(
                UsageSnapshot(
                    primary: nil,
                    secondary: nil,
                    updatedAt: Date(),
                    identity: ProviderIdentitySnapshot(
                        providerID: .claude,
                        accountEmail: authenticatedAccountEmail,
                        accountOrganization: nil,
                        loginMethod: "Claude Pro")),
                provider: .claude)
        }
        store.errors[.claude] = error
        store.lastSourceLabels[.claude] = rawSourceLabel
        store.lastFetchAttempts[.claude] = attempts

        return MenuDescriptor.build(
            provider: .claude,
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updateReady: false)
            .sections
            .flatMap(\.entries)
            .compactMap { entry in
                guard case let .action(label, action) = entry else { return nil }
                return (label, action)
            }
    }

    private static func identitylessCLIUsage() -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1_782_000_000),
            dataConfidence: .percentOnly)
    }

    private static let successfulCLI = ProviderFetchAttempt(
        strategyID: "claude.cli", kind: .cli, wasAvailable: true, errorDescription: nil)

    @Test
    func `identity-less CLI usage has no app managed switch action`() {
        let actions = self.actions(
            source: .cli,
            snapshot: Self.identitylessCLIUsage(),
            rawSourceLabel: "claude",
            attempts: [Self.successfulCLI])
        #expect(!actions.contains { $0.1 == .switchAccount(.claude) })
    }

    @Test
    func `authenticated Claude account has no app managed switch action`() {
        let actions = self.actions(source: .auto, authenticatedAccountEmail: "claude@example.com")
        #expect(!actions.contains { $0.1 == .switchAccount(.claude) })
    }

    @Test
    func `unreadable native credentials use neutral login guidance`() {
        let message = ClaudeNativePresentation.message(state: .signedIn, credentialsUnavailable: true)
        let actions = self.actions(error: message, source: .auto)
        #expect(message.contains("Signed in · usage unavailable"))
        #expect(message.contains("without a Keychain prompt"))
        #expect(!actions.contains { $0.1 == .providerSettings(.claude) })
        #expect(!actions.contains { $0.1 == .switchAccount(.claude) })
    }

    @Test
    func `non-web source does not replace account action`() {
        let actions = self.actions(
            error: ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription,
            source: .oauth)

        #expect(!actions.contains { $0.0 == "Re-login at claude.ai" })
    }

    @Test
    func `manual cookies do not show browser relogin action`() {
        let actions = self.actions(
            error: ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription,
            source: .web,
            cookieSource: .manual)

        #expect(!actions.contains { $0.0 == "Re-login at claude.ai" })
    }

    @Test
    func `selected session account does not show browser relogin action`() {
        let actions = self.actions(
            error: ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription,
            source: .web,
            cookieSource: .auto,
            selectedSessionKey: true)

        #expect(!actions.contains { $0.0 == "Re-login at claude.ai" })
    }

    @Test
    func `generic unavailable error without web attempt keeps account action`() {
        let actions = self.actions(
            error: ProviderFetchError.noAvailableStrategy(.claude).localizedDescription,
            source: .auto,
            attempts: [
                ProviderFetchAttempt(
                    strategyID: "claude.cli",
                    kind: .cli,
                    wasAvailable: false,
                    errorDescription: nil),
            ])

        #expect(!actions.contains { $0.0 == "Re-login at claude.ai" })
    }

    @Test
    func `unrelated web error does not replace account action`() {
        let actions = self.actions(
            error: ClaudeWebAPIFetcher.FetchError.serverError(statusCode: 500).localizedDescription,
            source: .web)

        #expect(!actions.contains { $0.0 == "Re-login at claude.ai" })
    }
}

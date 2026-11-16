import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

extension CodexBarCLI {
    #if DEBUG
    @TaskLocal static var nativeClaudeAccountsOverride: (@Sendable (CodexBarConfig) async
        -> [ProviderAccountUsageSnapshot])?
    #endif

    static func nativeClaudeAccounts(
        config: CodexBarConfig? = nil,
        cached: Bool = false,
        probeSavedTokens: Bool = false) async
        -> [ProviderAccountUsageSnapshot]
    {
        await self.nativeClaudeAccountsResult(
            config: config, cached: cached, probeSavedTokens: probeSavedTokens).accounts
    }

    static func nativeClaudeAccountsResult(
        config: CodexBarConfig? = nil,
        cached: Bool = false,
        probeSavedTokens: Bool = false) async -> ClaudeNativeAccountCollector.RefreshResult
    {
        #if DEBUG
        if let nativeClaudeAccountsOverride {
            return await .init(accounts: nativeClaudeAccountsOverride(config ?? .init(providers: [])))
        }
        #endif
        guard !CodexCredentialFileAccess.isTestContext,
              let paths = try? AgentBarStatePaths.production() else { return .init(accounts: []) }
        let config = config ?? (try? CodexBarConfigStore().load()) ?? .init(providers: [])
        let mappings = (try? AgentBarConfigLoader.decode(config.encodedData()).config.accounts) ?? []
        var environment = ProcessInfo.processInfo.environment
        if environment["HOME"] == nil { environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path }
        let collector = ClaudeNativeAccountCollector(
            mappings: mappings,
            environment: environment,
            store: .init(root: paths.root),
            refresh: self.nativeClaudeRefresh(environment: environment, root: paths.root))
        return cached ? .init(accounts: collector.cachedAccounts())
            : await collector.refreshWithReservation(probeSavedTokens: probeSavedTokens)
    }

    static func nativeClaudeRefresh(
        environment: [String: String],
        root: URL,
        reader: ClaudeNativeLoginReader = .init(),
        now: @escaping @Sendable () -> Date = { Date() }) -> ClaudeNativeAccountCollector.Refresh
    {
        {
            await ClaudeNativeUsageService.shared.refresh(
                environment: environment,
                reader: reader,
                credentialReader: { try ClaudeNativeKeychainReader.productionRead(environment: environment) },
                backoffStore: ClaudeUsageBackoffStore(root: root),
                now: now)
        }
    }

    static func nativeClaudeGuardOutcome(
        _ account: ProviderAccountUsageSnapshot?, window: GuardWindow, now: Date) -> GuardFetchOutcome
    {
        guard let account, account.isActive, account.localLoginState == .signedIn,
              !account.usesLastKnownUsage, account.usageRetryAt.map({ $0 > now }) != true,
              let usage = account.snapshot, ClaudeNativeUsageFreshness.isFresh(usage, now: now),
              let remaining = self.guardRemainingHeadroom(for: window == .session ? usage.primary : usage.secondary),
              remaining.isFinite else { return .unavailable(.fetchFailed) }
        return .available(remaining)
    }

    static func waitForNativeClaudeGuardOutcome(
        account: ProviderAccountUsageSnapshot?,
        madeReservation: Bool = false,
        window: GuardWindow,
        store: ClaudeNativeUsageStore,
        deadline: Date?,
        cachedAccounts: @Sendable () async -> [ProviderAccountUsageSnapshot],
        now: @Sendable () -> Date = { Date() },
        sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async
        -> GuardFetchOutcome
    {
        let start = now()
        let outcome = self.nativeClaudeGuardOutcome(account, window: window, now: start)
        guard case .unavailable = outcome, !madeReservation, let account, account.isActive,
              account.localLoginState == .signedIn, account.usageRetryAt.map({ $0 > start }) != true,
              let email = account.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let state = try? store.load(), let attempt = state.nativeAttempts?[email],
              attempt > (state.measurements[email]?.usage.updatedAt ?? .distantPast),
              state.nativeAttemptCompletion(email: email, startedAt: attempt) == nil,
              (0...30).contains(start.timeIntervalSince(attempt)) else { return outcome }
        let waitUntil = min(deadline?.addingTimeInterval(-0.5) ?? .distantFuture, start.addingTimeInterval(20))
        guard waitUntil > start else { return outcome }
        // Only cached projections while another process owns the reservation: no credentials or HTTP.
        while !Task.isCancelled {
            guard waitUntil.timeIntervalSince(now()) > 0,
                  let current = try? store.load(), current.nativeAttempts?[email] == attempt else { break }
            let finished = current.nativeAttemptCompletion(email: email, startedAt: attempt) != nil
            if finished, current.measurements[email].map({
                ClaudeNativeUsageFreshness.isFresh($0.usage, now: now())
            }) != true { break }
            // Check the budget before every projection, including after the last sleep/store read.
            guard waitUntil.timeIntervalSince(now()) > 0 else { break }
            let cached = await cachedAccounts().first {
                $0.isActive && $0.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == email
            }
            let refreshed = self.nativeClaudeGuardOutcome(cached, window: window, now: now())
            if case .available = refreshed { return refreshed }
            let measured = current.measurements[email].map { $0.usage.updatedAt >= attempt } ?? false
            let remaining = waitUntil.timeIntervalSince(now())
            let liveAttemptRemaining = 30 - now().timeIntervalSince(attempt)
            guard !finished, !measured, remaining > 0, liveAttemptRemaining > 0 else { break }
            do { try await sleep(min(1, remaining, liveAttemptRemaining)) } catch { return outcome }
        }
        return outcome
    }

    static func fetchNativeClaudeUsage(
        config: CodexBarConfig,
        status: ProviderStatusPayload?,
        command: UsageCommandContext,
        allAccounts: Bool = false) async -> UsageCommandOutput
    {
        let accounts = await self.nativeClaudeAccounts(config: config, probeSavedTokens: !command.cardsLayout)
        var output = UsageCommandOutput()
        let now = command.now()
        if command.cardsLayout {
            output.cards = accounts.map { CLICardsRenderer.makeClaudeSwapCard(account: $0, renderOptions: .init(
                status: status,
                useColor: command.useColor,
                resetStyle: command.resetStyle,
                weeklyWorkDays: command.weeklyWorkDays,
                now: now)) }
            return output
        }
        // One-shot usage follows the local login. Account-list surfaces always retain every configured row.
        let selected = allAccounts ? accounts : accounts.first(where: \.isActive).map { [$0] } ?? accounts
        for account in selected {
            var message = account.error ?? ClaudeNativePresentation
                .message(state: account.localLoginState ?? .unavailable)
            if account.snapshot == nil, let retryAt = account.usageRetryAt {
                message += " · " + CLIClaudeUsageBackoff.retryDescription(retryAt, hasUsage: false, native: true)
            }
            if let usage = account.snapshot {
                var notes = [message]
                if account.usesLastKnownUsage { notes.append(CLIUsagePresentation.asOf(usage.updatedAt)) }
                if let retryAt = account.usageRetryAt { notes.append(CLIClaudeUsageBackoff.retryDescription(
                    retryAt,
                    hasUsage: true)) }
                self.appendSuccessRenderOutput(.init(
                    // Provider-specific by design: Native Claude Code usage is rendered as Claude output.
                    provider: .claude,
                    accountLabel: account.displayLabel,
                    cacheAccountKey: nil,
                    version: nil,
                    source: account.sourceLabel == "Saved token" ? "Saved token" : "Claude Code",
                    status: status,
                    usage: usage,
                    credits: nil,
                    antigravityPlanInfo: nil,
                    dashboard: nil,
                    effectiveSourceMode: .auto,
                    command: command,
                    diagnostic: account.usesLastKnownUsage || account.error != nil ? message : nil,
                    notes: notes,
                    ageSeconds: account.usesLastKnownUsage ? max(
                        0,
                        Int(now.timeIntervalSince(usage.updatedAt))) : nil,
                    accountIdentity: account.id), output: &output)
            } else {
                if command.format == .json {
                    output.payload.append(self.makeProviderErrorPayload(
                        // Provider-specific by design: Native Claude Code login and usage errors are emitted as Claude
                        // errors.
                        provider: .claude,
                        account: account.displayLabel,
                        source: "Claude Code",
                        status: status,
                        error: ClaudeNativeUsageError(message: message),
                        kind: .provider))
                } else { output.sections.append("\(account.displayLabel): \(message)") }
                output.exitCode = .failure
            }
            if !output.payload.isEmpty {
                let index = output.payload.count - 1
                output.payload[index].dashboardAccount = .init(
                    id: account.id.source + ":" + account.id.opaqueID,
                    label: account.displayLabel,
                    active: account.isActive)
                output.payload[index].localLoginState = account.localLoginState
                output.payload[index].usageRetryAt = account.usageRetryAt
            }
        }
        return output
    }
}

extension CodexBarCLI {
    static func nativeAccountStatusText(
        state: AccountLocalLoginState, measuredAt: Date?, retryAt: Date?, now: Date) -> String
    {
        let native = ClaudeNativeLoginState(rawValue: state.rawValue) ?? .unavailable
        var parts = [state == .notSignedInHere && measuredAt != nil ? "Usage from saved token" :
            state == .signedIn && measuredAt == nil ? "Signed in · usage unavailable" :
            ClaudeNativePresentation.message(state: native)]
        if let measuredAt {
            if UsageFreshness.classify(measuredAt: measuredAt, now: now) == .stale {
                parts.append("Usage stale")
            }
            parts.append(CLIUsagePresentation.asOf(measuredAt))
        }
        if let retryAt { parts.append(CLIClaudeUsageBackoff.retryDescription(
            retryAt,
            hasUsage: measuredAt != nil,
            native: true)) }
        return parts.joined(separator: " · ")
    }
}

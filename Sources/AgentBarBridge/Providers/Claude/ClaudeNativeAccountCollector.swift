import AgentBarKit
import CodexBarCore
import Foundation

/// Shared app/CLI inventory. Cached reads rediscover identity and never consult a credential store.
public struct ClaudeNativeAccountCollector: Sendable {
    public typealias Refresh = @Sendable () async -> ClaudeNativeLoginSnapshot
    private let mappings: [AccountMapping]
    @ProcessEnvironment private var environment: [String: String]
    private let store: ClaudeNativeUsageStore
    private let reader: ClaudeNativeLoginReader
    private let tokenUsage: ClaudeTokenFileUsageService
    private let refreshLogin: Refresh
    private let now: @Sendable () -> Date

    public init(
        mappings: [AccountMapping],
        environment: [String: String],
        store: ClaudeNativeUsageStore,
        reader: ClaudeNativeLoginReader = .init(),
        refresh: Refresh? = nil,
        tokenTransport: (any ProviderHTTPTransport)? = nil,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.mappings = mappings.filter { $0.provider == .claude }
        self.environment = environment
        self.store = store
        self.reader = reader
        self.now = now
        self.tokenUsage = .init(store: store, transport: tokenTransport)
        self.refreshLogin = refresh ?? {
            await ClaudeNativeUsageService.shared.refresh(
                environment: environment,
                reader: reader,
                backoffStore: ClaudeUsageBackoffStore(root: store.fileURL.deletingLastPathComponent()),
                now: now)
        }
    }

    public func cachedAccounts() -> [ProviderAccountUsageSnapshot] {
        do {
            let identity = try self.reader.readIdentity(environment: self.environment)
            return self.withCachedTokens(self.project(.init(identity: identity, state: .signedIn), persist: false))
        } catch {
            return self.withCachedTokens(self.project(.init(
                identity: nil,
                state: .unavailable,
                issue: error as? ClaudeNativeReadError), persist: false))
        }
    }

    public struct RefreshResult: Sendable {
        public let accounts: [ProviderAccountUsageSnapshot]
        public let madeReservation: Bool

        public init(accounts: [ProviderAccountUsageSnapshot], madeReservation: Bool = false) {
            self.accounts = accounts
            self.madeReservation = madeReservation
        }
    }

    public func refresh(
        manual: Bool = false,
        probeSavedTokens: Bool = true,
        refreshInterval: TimeInterval? = 600,
        manualFollowup: Bool = false) async -> [ProviderAccountUsageSnapshot]
    {
        await self.refreshWithReservation(
            manual: manual,
            probeSavedTokens: probeSavedTokens,
            refreshInterval: refreshInterval,
            manualFollowup: manualFollowup).accounts
    }

    public func refreshWithReservation(
        manual: Bool = false,
        probeSavedTokens: Bool = true,
        refreshInterval: TimeInterval? = 600,
        manualFollowup: Bool = false) async -> RefreshResult
    {
        // A manual-only timer pass discovers identity from disk and cannot access credentials or HTTP.
        guard manual || refreshInterval != nil else { return .init(accounts: self.cachedAccounts()) }
        let (login, reservation) = await self.nativeLogin(
            manual: manual,
            refreshInterval: refreshInterval,
            manualFollowup: manualFollowup)
        var retryable = false
        defer {
            if let reservation {
                // Best effort, after projection saves any measurement, including on failure/cancellation.
                try? self.store.finishNativeUsage(
                    email: reservation.email,
                    startedAt: reservation.startedAt,
                    retryable: retryable,
                    now: self.now())
            }
        }
        func projection(_ accounts: [ProviderAccountUsageSnapshot]) -> RefreshResult {
            .init(accounts: accounts, madeReservation: reservation != nil)
        }
        // An older response cannot learn a binding or publish usage after a terminal login changed.
        guard !Task.isCancelled,
              (try? self.reader.readIdentity(environment: self.environment)) == login.identity
        else { return projection(self.cachedAccounts()) }
        retryable = login.isTransientFailure
        let rows = self.project(login, persist: true)
        if !probeSavedTokens { return projection(self.withCachedTokens(rows)) }
        var result: [ProviderAccountUsageSnapshot] = []
        for row in rows {
            guard let (mapping, url) = self.tokenSource(for: row) else { result.append(row); continue }
            let token: ClaudeTokenFileResult = if self.knownRetryAt(for: mapping, row: row) != nil {
                self.cachedToken(for: mapping, row: row, url: url)
            } else {
                await self.tokenUsage.refresh(
                    accountKey: mapping.accountKey.rawValue,
                    fileURL: url,
                    model: mapping.tokenProbeModel ?? "claude-haiku-4-5",
                    manual: manual,
                    clock: self.now)
            }
            guard !Task.isCancelled,
                  (try? self.reader.readIdentity(environment: self.environment)) == login.identity
            else {
                retryable = false
                return projection(self.cachedAccounts())
            }
            result.append(self.applying(token, to: row, accountKey: mapping.accountKey.rawValue))
        }
        return .init(accounts: result, madeReservation: reservation != nil)
    }

    private struct Reservation {
        let email: String
        let startedAt: Date
    }

    private func nativeLogin(
        manual: Bool,
        refreshInterval: TimeInterval?,
        manualFollowup: Bool) async -> (ClaudeNativeLoginSnapshot, Reservation?)
    {
        var identity: ClaudeNativeIdentity?
        do {
            identity = try self.reader.readIdentity(environment: self.environment)
            let owner = identity!
            let cached = self.project(.init(identity: owner, state: .signedIn), persist: false)
                .first(where: \.isActive)?.snapshot
            let backoff = ClaudeUsageBackoffStore(root: self.store.fileURL.deletingLastPathComponent())
            if let retryAt = try backoff.retryAt(accountID: "email:" + owner.email, now: self.now()) {
                return (.init(identity: owner, state: .signedIn, retryAt: retryAt), nil)
            }
            if !manual, let cached, ClaudeNativeUsageFreshness.isFresh(cached, now: self.now()),
               self.now().timeIntervalSince(cached.updatedAt) < max(60, refreshInterval ?? 600)
            {
                return (.init(identity: owner, state: .signedIn, usage: cached), nil)
            }
            // Reserve before credentials/profile GET too. Failed/overlapping/new CLI processes share this gate.
            let startedAt = self.now()
            guard try self.store.reserveNativeUsage(
                email: owner.email,
                manual: manual,
                refreshInterval: refreshInterval,
                now: startedAt,
                manualFollowup: manualFollowup)
            else { return (.init(identity: owner, state: .signedIn), nil) }
            return await (self.refreshLogin(), Reservation(email: owner.email, startedAt: startedAt))
        } catch {
            return (.init(
                identity: identity,
                state: identity == nil ? .unavailable : .signedIn,
                issue: error as? ClaudeNativeReadError ?? .usageUnavailable), nil)
        }
    }

    private func project(_ login: ClaudeNativeLoginSnapshot, persist: Bool) -> [ProviderAccountUsageSnapshot] {
        let stored = try? self.store.load()
        let legacy = ClaudeSwapRetainedUsageStore.load(fileURL: self.store.fileURL.deletingLastPathComponent()
            .appendingPathComponent("claude-swap-retained-usage.json"))
        let fingerprints = self.mappings.reduce(into: [String: String]()) { result, mapping in
            guard let old = legacy.first(where: {
                $0.id.source == mapping.source.kind.rawValue && $0.id.opaqueID == mapping.source.id
            }), let fingerprint = ClaudeSwapRetainedUsageStore.ownershipFingerprint(for: old) else { return }
            result[mapping.accountKey.rawValue] = fingerprint
        }
        let mapping = login.identity.flatMap {
            ClaudeNativeAccountBindingResolver.resolve(
                email: $0.email,
                mappings: self.mappings,
                bindings: stored?.bindings ?? [:],
                fingerprints: fingerprints,
                attested: login.attested && stored != nil && login.state != .unavailable)
        }
        if persist, login.attested, login.state != .unavailable, let identity = login.identity, let mapping {
            try? self.store.bind(accountKey: mapping.accountKey.rawValue, binding: .init(
                email: identity.email, source: mapping.ref.accountId, learnedAt: self.now(), provenance: "attested"))
        }
        let measurement = self.measurement(login, mapping: mapping, stored: stored, legacy: legacy)
        if persist, login.state != .unavailable, let usage = login.usage, let identity = login.identity {
            try? self.store.save(email: identity.email, usage: usage, accountKey: mapping?.accountKey.rawValue)
        }
        let retry = login.identity.flatMap {
            try? ClaudeUsageBackoffStore(root: self.store.fileURL.deletingLastPathComponent())
                .retryAt(accountID: "email:" + $0.email, now: self.now())
        }
        let retryAt = [login.retryAt, retry].compactMap(\.self).filter { $0 > self.now() }.max()
        let fresh = login.state == .signedIn && login.issue == nil &&
            measurement.map { ClaudeNativeUsageFreshness.isFresh($0, now: self.now()) } == true
        var result = self.mappings.map { configured in
            let matches = mapping?.ref == configured.ref
            let state: ClaudeNativeLoginState = matches ? login.state
                : login.identity == nil || login.state == .unavailable ? .unavailable : .notSignedInHere
            return self.row(Row(
                id: .init(source: configured.source.kind.rawValue, opaqueID: configured.source.id),
                label: configured.label,
                identity: matches ? login.identity : nil,
                state: state,
                usage: matches && state != .unavailable ? measurement : nil,
                fresh: matches && fresh,
                retryAt: matches ? retryAt : nil,
                issue: matches || login.identity == nil ? login.issue : nil))
        }
        if mapping == nil, let identity = login.identity {
            result.append(self.row(Row(
                id: .init(
                    source: "claude-code",
                    opaqueID: String(identity.historyKey.split(separator: ":").last ?? "")),
                label: "Claude (\(identity.email))",
                identity: identity,
                state: login.state,
                usage: login.state != .unavailable ? measurement : nil,
                fresh: fresh,
                retryAt: retryAt,
                issue: login.issue,
                unmapped: true)))
        }
        return result
    }

    private func measurement(
        _ login: ClaudeNativeLoginSnapshot,
        mapping: AccountMapping?,
        stored: ClaudeNativeStoredState?,
        legacy: [ProviderAccountUsageSnapshot]) -> UsageSnapshot?
    {
        guard let identity = login.identity, login.state != .unavailable else { return nil }
        if let usage = login.usage, usage.identity?.providerID == .claude,
           usage.identity?.accountEmail?.lowercased() == identity.email { return usage }
        if let cached = stored?.measurements[identity.email], cached.accountKey == mapping?.accountKey.rawValue,
           cached.usage.identity?.providerID == nil || cached.usage.identity?.providerID == .claude,
           cached.usage.identity?.accountEmail == nil || cached.usage.identity?.accountEmail?.lowercased() == identity
               .email
        { return cached.usage }
        // Import historical windows only after exact retained ownership evidence matches the live email and slot.
        if let mapping, let old = legacy.first(where: {
            $0.id.source == mapping.source.kind.rawValue && $0.id.opaqueID == mapping.source.id &&
                ClaudeSwapRetainedUsageStore.ownershipFingerprint(for: $0) ==
                ClaudeSwapRetainedUsageStore.fingerprint(email: identity.email, slot: mapping.source.id)
        }), let snapshot = old.snapshot, snapshot.identity?.providerID == .claude {
            return snapshot.replacing(identity: .value(.init(
                providerID: .claude,
                accountEmail: identity.email,
                accountOrganization: nil,
                loginMethod: nil,
                accountID: identity.accountUUID)))
        }
        return nil
    }

    private struct Row {
        let id: ProviderAccountIdentity
        let label: String
        let identity: ClaudeNativeIdentity?
        let state: ClaudeNativeLoginState
        let usage: UsageSnapshot?
        let fresh: Bool
        let retryAt: Date?
        let issue: ClaudeNativeReadError?
        var unmapped = false
    }

    private func row(_ row: Row) -> ProviderAccountUsageSnapshot {
        let id = row.id
        let label = row.label
        let identity = row.identity
        let state = row.state
        let usage = row.usage
        let fresh = row.fresh
        let retryAt = row.retryAt
        let issue = row.issue
        let unmapped = row.unmapped
        let message = ClaudeNativePresentation.message(
            state: state,
            credentialsUnavailable: issue?.isCredentialUnavailable == true && state == .signedIn,
            changing: issue == .changing,
            unmapped: unmapped,
            usageUnavailable: issue != nil && issue?.isCredentialUnavailable != true)
        return .init(
            id: id,
            provider: .claude,
            displayLabel: label,
            accountEmail: identity?.email,
            historyAccountKey: identity?.historyKey,
            isActive: identity != nil && state != .unavailable && state != .notSignedInHere,
            usesLastKnownUsage: usage != nil && (!fresh || retryAt != nil),
            usageRetryAt: retryAt,
            usageIsTemporarilyUnavailable: !fresh || retryAt != nil,
            snapshot: usage,
            error: state == .signedIn && issue == nil && !unmapped ? nil : message,
            sourceLabel: "Claude Code",
            localLoginState: state,
            credentialUnavailable: (issue?.isCredentialUnavailable == true && issue != .timedOut) || issue == .denied)
    }
}

extension ClaudeNativeAccountCollector {
    private func tokenSource(for row: ProviderAccountUsageSnapshot) -> (AccountMapping, URL)? {
        // A fresh native measurement always wins, including one written by the app while the CLI was offline.
        if row.isActive, row.localLoginState == .signedIn, let usage = row.snapshot,
           ClaudeNativeUsageFreshness.isFresh(usage, now: self.now()) { return nil }
        guard let mapping = self.mappings.first(where: {
            $0.source.kind.rawValue == row.id.source && $0.source.id == row.id.opaqueID
        }), let home = self.environment["HOME"], !home.isEmpty,
        let url = ClaudeTokenFileReader.locate(
            label: mapping.label,
            explicitPath: mapping.tokenFile,
            home: URL(fileURLWithPath: home)) else { return nil }
        return (mapping, url)
    }

    private func withCachedTokens(_ rows: [ProviderAccountUsageSnapshot]) -> [ProviderAccountUsageSnapshot] {
        rows.map { row in
            guard let (mapping, url) = self.tokenSource(for: row) else { return row }
            return self.applying(
                self.cachedToken(for: mapping, row: row, url: url),
                to: row,
                accountKey: mapping.accountKey.rawValue)
        }
    }

    private func knownRetryAt(for mapping: AccountMapping, row: ProviderAccountUsageSnapshot) -> Date? {
        let binding = try? self.store.load().bindings[mapping.accountKey.rawValue]
        let email = mapping.email ?? (binding?.source == mapping.ref.accountId ? binding?.email : nil)
        let shared = email.flatMap {
            try? ClaudeUsageBackoffStore(root: self.store.fileURL.deletingLastPathComponent())
                .retryAt(
                    accountID: "email:" + $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    now: self.now())
        }
        return [row.usageRetryAt, shared].compactMap(\.self).filter { $0 > self.now() }.max()
    }

    private func cachedToken(
        for mapping: AccountMapping,
        row: ProviderAccountUsageSnapshot,
        url: URL) -> ClaudeTokenFileResult
    {
        var token = self.tokenUsage.cached(accountKey: mapping.accountKey.rawValue, fileURL: url, now: self.now())
        token.retryAt = [token.retryAt, self.knownRetryAt(for: mapping, row: row)].compactMap(\.self).max()
        return token
    }

    private func applying(
        _ token: ClaudeTokenFileResult,
        to row: ProviderAccountUsageSnapshot,
        accountKey: String) -> ProviderAccountUsageSnapshot
    {
        if token.issue == .missing { return row }
        let usage = token.usage ?? row.snapshot
        let fresh = usage.map { ClaudeNativeUsageFreshness.isFresh($0, now: self.now()) } == true && token.issue == nil
        let retryAt = [row.usageRetryAt, token.retryAt].compactMap(\.self).filter { $0 > self.now() }.max()
        let state: ClaudeNativeLoginState = row.isActive
            ? (fresh ? .signedIn : row.localLoginState ?? .signedIn) : .notSignedInHere
        let message = token.issue?.message ?? (usage == nil ? "Saved token · usage unavailable" :
            row.isActive ? "Signed in on this Mac" : "Usage from saved token")
        return .init(
            id: row.id,
            provider: .claude,
            displayLabel: row.displayLabel,
            accountEmail: row.accountEmail,
            historyAccountKey: row.historyAccountKey ?? "claude/saved:" + accountKey,
            isActive: row.isActive,
            usesLastKnownUsage: usage != nil && (!fresh || retryAt != nil),
            usageRetryAt: retryAt,
            usageIsTemporarilyUnavailable: !fresh || retryAt != nil,
            snapshot: usage,
            error: message,
            sourceLabel: "Saved token",
            localLoginState: state,
            hasUsableCredential: row.isActive || token.hasCredential,
            credentialUnavailable: row.credentialUnavailable && !token.hasCredential)
    }
}

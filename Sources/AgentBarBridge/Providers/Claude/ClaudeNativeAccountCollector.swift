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
    private let refreshLogin: Refresh
    private let now: @Sendable () -> Date

    public init(
        mappings: [AccountMapping],
        environment: [String: String],
        store: ClaudeNativeUsageStore,
        reader: ClaudeNativeLoginReader = .init(),
        refresh: Refresh? = nil,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.mappings = mappings.filter { $0.provider == .claude }
        self.environment = environment
        self.store = store
        self.reader = reader
        self.now = now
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
            return self.project(.init(identity: identity, state: .signedIn), persist: false)
        } catch {
            return self.project(.init(
                identity: nil,
                state: .unavailable,
                issue: error as? ClaudeNativeReadError), persist: false)
        }
    }

    public func refresh() async -> [ProviderAccountUsageSnapshot] {
        let login = await self.refreshLogin()
        // An older response cannot learn a binding or publish usage after a terminal login changed.
        guard !Task.isCancelled,
              (try? self.reader.readIdentity(environment: self.environment)) == login.identity
        else { return self.cachedAccounts() }
        return self.project(login, persist: true)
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
                fresh: matches && login.usage != nil && state == .signedIn,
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
                fresh: login.usage != nil && login.state == .signedIn,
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
        }), old.snapshot?.identity?.providerID == .claude { return old.snapshot }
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
            localLoginState: state)
    }
}

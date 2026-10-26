import AgentBarKit
import CodexBarCore
import Foundation

/// Display metadata only: never retains credential references or changes account identity.
public struct AgentBarAccountLabels: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let ref: AccountRef
        public let label: String
    }

    public let entries: [Entry]

    public init(accounts: [AccountMapping] = []) {
        var seen: Set<AccountRef> = []
        self.entries = accounts.compactMap { account in
            let label = account.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, account.source.kind.supports(account.provider),
                  seen.insert(account.ref).inserted else { return nil }
            return Entry(ref: account.ref, label: label)
        }
    }

    public static func load(
        url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> Self
    {
        let url = url ?? CodexBarConfigStore.defaultURL(environment: environment)
        do {
            return try Self.fromLoaded(AgentBarConfigFile.load(url: url))
        } catch {
            self.logDecodeFailure(error)
            return Self()
        }
    }

    public static func load(config: CodexBarConfig) -> Self {
        do {
            return try self.fromLoaded(AgentBarConfigLoader.decode(config.encodedData()))
        } catch {
            self.logDecodeFailure(error)
            return Self()
        }
    }

    private static func fromLoaded(_ loaded: AgentBarConfigLoader.Loaded) -> Self {
        for issue in loaded.issues where issue.path.hasPrefix("accounts") {
            // Report paths and codes only; config entries can contain credential references or personal data.
            CodexBarLog.logger(LogCategories.configStore).warning(
                "Invalid account mapping", metadata: ["path": issue.path, "code": issue.code.rawValue])
        }
        return Self(accounts: loaded.config.accounts)
    }

    private static func logDecodeFailure(_ error: Error) {
        CodexBarLog.logger(LogCategories.configStore).error(
            "Account mapping decode failed", metadata: ["errorType": String(describing: type(of: error))])
    }

    public func label(provider: AccountProvider, source: AccountSourceKind, id: String) -> String? {
        let ref = AccountRef(provider: provider, source: source, opaqueID: id)
        return self.entries.first { $0.ref == ref }?.label
    }

    public var hasClaudeSwapAccounts: Bool {
        // Provider-specific by design: Claude swap labels join the claude-swap/tcr inventory by source identity.
        self.entries.contains { $0.ref.provider == .claude && $0.ref.source == .claudeSwap }
    }

    public func claudeSwapAccounts(
        _ accounts: [ProviderAccountUsageSnapshot],
        includeMissing: Bool = false,
        missingError: String? = "Usage unavailable.") -> [ProviderAccountUsageSnapshot]
    {
        var result = accounts.map { account in
            guard account.provider == .claude, account.id.source == "claude-swap",
                  let label = self.label(provider: .claude, source: .claudeSwap, id: account.id.opaqueID)
            else { return account }
            let suffix = account.displayLabel.hasSuffix(" (disabled)") ? " (disabled)" : ""
            return ProviderAccountUsageSnapshot(
                id: account.id,
                provider: account.provider,
                displayLabel: label + suffix,
                accountEmail: account.accountEmail,
                historyAccountKey: account.historyAccountKey,
                isActive: account.isActive,
                canActivate: account.canActivate,
                usesLastKnownUsage: account.usesLastKnownUsage,
                usageRetryAt: account.usageRetryAt,
                usageIsTemporarilyUnavailable: account.usageIsTemporarilyUnavailable,
                snapshot: account.snapshot,
                error: account.error,
                sourceLabel: account.sourceLabel,
                localLoginState: account.localLoginState)
        }
        if includeMissing {
            // Provider-specific by design: configured Claude swap slots remain visible before adapter discovery.
            for entry in self.entries where entry.ref.provider == .claude && entry.ref.source == .claudeSwap {
                let id = ProviderAccountIdentity(source: "claude-swap", opaqueID: entry.ref.opaqueID)
                guard !result.contains(where: { $0.id == id }) else { continue }
                result.append(.init(
                    id: id,
                    provider: .claude,
                    displayLabel: entry.label,
                    isActive: false,
                    snapshot: nil,
                    error: missingError,
                    sourceLabel: "claude-swap"))
            }
        }
        return result
    }
}

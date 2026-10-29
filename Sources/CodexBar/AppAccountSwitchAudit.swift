import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// Only explicit menu actions call this boundary; refresh and bot switching never use it.
struct AppAccountSwitchAudit: Sendable {
    let log: (any SwitchAuditing)?
    var machine: MachineID = .init(rawValue: "local")!
    var accountKeys: [AccountRef: AccountKey] = [:]
    var configurationURL: URL?

    private static let cachedProduction = Self.loadProduction()

    static func production() -> Self { self.cachedProduction }

    private static func loadProduction() -> Self {
        if CodexCredentialFileAccess.isTestContext { return Self(log: InMemorySwitchAuditLog()) }
        return Self(
            log: (try? AgentBarStatePaths.production()).map { JSONLSwitchAuditLog(fileURL: $0.audit) },
            configurationURL: CodexBarConfigStore.defaultURL())
    }

    @discardableResult
    @concurrent
    func record(
        provider: AccountProvider,
        targetID: String,
        fromID: String? = nil,
        succeeded: Bool,
        refusal: SwitchRefusalCode = .adapterFailed) async -> Bool
    {
        guard let log else { return false }
        var machine = self.machine
        var accountKeys = self.accountKeys
        // Account annotations can change while the app is running. Only explicit switch auditing
        // reads the latest config, on this worker; menu construction remains memory-only.
        if let configurationURL, let loaded = try? AgentBarConfigFile.load(url: configurationURL) {
            machine = loaded.config.machine.id
            accountKeys = [:]
            for account in loaded.config.accounts {
                accountKeys[account.ref] = account.accountKey
            }
        }
        // Provider-specific by design: Audit references must retain each CLI credential store's account source.
        let source: AccountSourceKind = switch provider {
        case .codex: .codexManaged
        case .grok: .grokManaged
        case .opencodego: .tokenAccount
        case .claude: .claudeSwap
        }
        let target = AccountRef(provider: provider, source: source, opaqueID: targetID)
        return await log.appendReportingFailure(SwitchAuditRecord(
            ts: Date(),
            machine: machine,
            actor: .init(kind: .user),
            surface: .app,
            action: .switch,
            scope: .machine,
            scopeSource: .request,
            applied: succeeded,
            provider: provider,
            from: fromID.flatMap { id in
                let ref = AccountRef(provider: provider, source: source, opaqueID: id)
                return accountKeys[ref] ?? AccountKey(rawValue: id.lowercased().replacingOccurrences(
                    of: "-",
                    with: ""))
            },
            to: accountKeys[target]
                ?? AccountKey(rawValue: targetID.lowercased().replacingOccurrences(of: "-", with: "")),
            result: succeeded ? .ok : .refused(refusal)))
    }

    static func refusal(for error: Error) -> SwitchRefusalCode {
        if let refusal = error as? SwitchRefusal { return refusal.code }
        if error is GrokCredentialsError { return .credential }
        if error is CredentialFreshnessError || error is ManagedLiveCredentialHomeError { return .credential }
        if error is ManagedCodexLinkedHomeOwner.Refusal { return .credential }
        if let error = error as? ManagedPrivateDirectoryError, error == .unsafe { return .credential }
        if let error = error as? FileManagedGrokAccountStoreError, error == .busy { return .lockBusy }
        if let error = error as? ManagedCodexAccountLockError, error == .busy { return .lockBusy }
        if let error = error as? CodexAccountPromotionError {
            return switch error {
            case .targetManagedAccountNotFound: .unknownTarget
            case .liveAuthChangedDuringPromotion, .targetAuthChangedDuringPromotion: .liveAccountInUse
            case .liveHomeIsManaged, .displacedLiveManagedAccountConflict: .leaseConflict
            case .targetManagedAccountAuthMissing, .targetManagedAccountAuthUnreadable,
                 .liveAccountUnreadable, .liveAccountMissingIdentityForPreservation,
                 .liveAccountAPIKeyOnlyUnsupported: .credential
            default: .adapterFailed
            }
        }
        return (error as? AppAccountPromotionError)?.refusal ?? .adapterFailed
    }

    static func restartWarning(provider: String, audited: Bool, daemonNote: String? = nil) -> String {
        var notes = ["Restart any running \(provider) CLI sessions to use the new live account."]
        // Provider-specific by design: Only Codex and Grok promotion link managed homes to live credentials.
        if provider == "codex" || provider == "grok" {
            notes.append(
                "Restart bots that already hold a managed home path. Linked homes use the live configuration, " +
                    "sessions and MCP settings; an external login or logout also changes their credentials.")
        }
        if let daemonNote { notes.append(daemonNote) }
        if !audited { notes.append("The account switched, but the switch audit could not be written.") }
        return notes.joined(separator: "\n\n")
    }
}

@MainActor
struct AppLiveAccountMenuModel {
    struct Option {
        let id: String
        let label: String
        let isLive: Bool
        var disabledReason: String?

        var title: String {
            self.isLive ? "\(self.label) · Live" : self.label
        }
    }

    let options: [Option]
    let promote: @MainActor (String) async throws -> Void

    func select(id: String) async throws {
        guard let option = self.options.first(where: { $0.id == id }) else {
            throw AppAccountPromotionError(message: "The selected account is no longer available.")
        }
        guard !option.isLive else { return }
        if let reason = option.disabledReason { throw AppAccountPromotionError(message: reason) }
        try await self.promote(id)
    }
}

struct AppAccountPromotionError: LocalizedError {
    let message: String
    var refusal: SwitchRefusalCode = .credential
    var errorDescription: String? {
        self.message
    }
}

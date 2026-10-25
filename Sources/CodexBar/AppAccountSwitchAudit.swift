import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// Only explicit menu actions call this boundary; refresh and bot switching never use it.
struct AppAccountSwitchAudit {
    let log: (any SwitchAuditing)?
    var machine: MachineID = .init(rawValue: "local")!
    var accountKeys: [AccountRef: AccountKey] = [:]

    static func production() -> Self {
        if CodexCredentialFileAccess.isTestContext { return Self(log: InMemorySwitchAuditLog()) }
        var audit = Self(log: (try? AgentBarStatePaths.production()).map { JSONLSwitchAuditLog(fileURL: $0.audit) })
        if let loaded = try? AgentBarConfigFile.load(url: CodexBarConfigStore.defaultURL()) {
            audit.machine = loaded.config.machine.id
            for account in loaded.config.accounts {
                audit.accountKeys[account.ref] = account.accountKey
            }
        }
        return audit
    }

    @discardableResult
    func record(provider: AccountProvider, targetID: String, succeeded: Bool) async -> Bool {
        guard let log else { return false }
        let source: AccountSourceKind = switch provider {
        case .codex: .codexManaged
        case .grok: .grokManaged
        case .opencodego: .tokenAccount
        case .claude: .claudeSwap
        }
        let target = AccountRef(provider: provider, source: source, opaqueID: targetID)
        return await log.appendReportingFailure(SwitchAuditRecord(
            ts: Date(),
            machine: self.machine,
            actor: .init(kind: .user),
            surface: .app,
            action: .switch,
            scope: .machine,
            scopeSource: .request,
            applied: succeeded,
            provider: provider,
            to: self.accountKeys[target]
                ?? AccountKey(rawValue: targetID.lowercased().replacingOccurrences(of: "-", with: "")),
            result: succeeded ? .ok : .refused(.adapterFailed)))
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
    var errorDescription: String? {
        self.message
    }
}

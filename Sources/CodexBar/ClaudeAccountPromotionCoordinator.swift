import Foundation

/// claude-swap still owns the entire credential transaction; the app adds only its audit boundary.
@MainActor
struct ClaudeAccountPromotionCoordinator {
    let audit: AppAccountSwitchAudit

    @discardableResult
    func promote(accountID: String, fromID: String? = nil, activate: () async throws -> Void) async throws -> String? {
        do {
            try await activate()
        } catch {
            // Provider-specific by design: Claude delegates credential switching and audits its own account IDs.
            await self.audit.record(
                provider: .claude,
                targetID: accountID,
                fromID: fromID,
                succeeded: false,
                refusal: AppAccountSwitchAudit.refusal(for: error))
            throw error
        }
        let audited = await self.audit.record(provider: .claude, targetID: accountID, fromID: fromID, succeeded: true)
        return audited ? nil : "Claude switched, but the switch audit could not be written."
    }
}

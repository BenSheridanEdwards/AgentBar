import Foundation

/// claude-swap still owns the entire credential transaction; the app adds only its audit boundary.
@MainActor
struct ClaudeAccountPromotionCoordinator {
    let audit: AppAccountSwitchAudit

    func promote(accountID: String, activate: () async throws -> Void) async throws {
        do {
            try await activate()
        } catch {
            await self.audit.record(provider: .claude, targetID: accountID, succeeded: false)
            throw error
        }
        let audited = await self.audit.record(provider: .claude, targetID: accountID, succeeded: true)
        if !audited {
            throw AppAccountPromotionError(message: "Claude switched, but the switch audit could not be written.")
        }
    }
}

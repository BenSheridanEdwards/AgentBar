import CodexBarCore
import Foundation
import Observation

struct CodexSystemAccountPromotionUserFacingError: LocalizedError, Equatable {
    let title: String
    let message: String
    var errorDescription: String? {
        self.message
    }
}

@MainActor
@Observable
final class CodexAccountPromotionCoordinator {
    private let audit: AppAccountSwitchAudit
    let service: CodexAccountPromotionService
    weak var managedAccountCoordinator: ManagedCodexAccountCoordinator?
    private(set) var isAuthenticatingLiveAccount = false
    private(set) var isPromotingSystemAccount = false
    private(set) var daemonRestartNote: String?

    init(
        service: CodexAccountPromotionService,
        managedAccountCoordinator: ManagedCodexAccountCoordinator? = nil,
        audit: AppAccountSwitchAudit = .production())
    {
        self.audit = audit
        self.service = service
        self.managedAccountCoordinator = managedAccountCoordinator
    }

    convenience init(
        settingsStore: SettingsStore,
        usageStore: UsageStore,
        managedAccountCoordinator: ManagedCodexAccountCoordinator? = nil)
    {
        self.init(
            service: CodexAccountPromotionService(settingsStore: settingsStore, usageStore: usageStore),
            managedAccountCoordinator: managedAccountCoordinator)
    }

    func promote(managedAccountID: UUID)
        async -> Result<CodexAccountPromotionResult, CodexSystemAccountPromotionUserFacingError>
    {
        guard !self.isInteractionBlocked() else {
            // Provider-specific by design: Blocked Codex promotions audit the managed account UUID before returning.
            await self.audit.record(
                provider: .codex,
                targetID: managedAccountID.uuidString,
                succeeded: false,
                refusal: .lockBusy)
            return .failure(Self.interactionBlockedError())
        }

        self.isPromotingSystemAccount = true
        self.daemonRestartNote = nil
        defer { self.isPromotingSystemAccount = false }

        do {
            let result = try await self.service.promoteManagedAccount(id: managedAccountID)
            let fromID: String? = switch result.displacedLiveDisposition {
            case let .alreadyManaged(id), let .imported(id): id.uuidString
            case .none: nil
            }
            // Provider-specific by design: Codex audits displaced owners and reports daemon restarts.
            let audited = await self.audit.record(
                provider: .codex, targetID: managedAccountID.uuidString, fromID: fromID, succeeded: true)
            self.daemonRestartNote = AppAccountSwitchAudit.restartWarning(
                provider: "codex", audited: audited, daemonNote: result.daemonRestartNote)
            return .success(result)
        } catch {
            await self.audit.record(
                provider: .codex,
                targetID: managedAccountID.uuidString,
                succeeded: false,
                refusal: AppAccountSwitchAudit.refusal(for: error))
            return .failure(Self.mapUserFacingError(error))
        }
    }

    func setLiveReauthenticationInProgress(_ isInProgress: Bool) {
        self.isAuthenticatingLiveAccount = isInProgress
    }

    func isInteractionBlocked() -> Bool {
        self.isPromotingSystemAccount ||
            self.isAuthenticatingLiveAccount ||
            self.managedAccountCoordinator?.hasConflictingManagedAccountOperationInFlight == true
    }

    private static func interactionBlockedError() -> CodexSystemAccountPromotionUserFacingError {
        CodexSystemAccountPromotionUserFacingError(
            title: L("Could not switch system account"),
            message: L("Finish the current managed account change before switching the system account."))
    }

    static func mapUserFacingError(_ error: Error) -> CodexSystemAccountPromotionUserFacingError {
        let title = L("Could not switch system account")

        if let error = error as? CodexAccountPromotionError {
            let message = switch error {
            case .targetManagedAccountNotFound:
                L("That account is no longer available in Agent Bar. Refresh the account list and try again.")
            case .targetManagedAccountAuthMissing:
                L("Agent Bar could not find saved auth for that account. Re-authenticate it and try again.")
            case .targetManagedAccountAuthUnreadable:
                L("Agent Bar could not read saved auth for that account. Re-authenticate it and try again.")
            case .targetManagedAccountWorkspaceDiffersFromAuthDefault:
                L(
                    "That managed account uses a workspace that differs from its saved Codex auth default. " +
                        "Keep it as a managed account; Agent Bar will not rewrite Codex-owned auth to promote it.")
            case .liveAccountUnreadable:
                L("Agent Bar could not read the current system account on this Mac.")
            case .liveAccountMissingIdentityForPreservation:
                L("Agent Bar could not safely preserve the current system account before switching.")
            case .liveAccountAPIKeyOnlyUnsupported:
                L("Agent Bar can't replace a system account that is signed in with an API key only setup.")
            case .displacedLiveManagedAccountConflict:
                L(
                    "Agent Bar found another managed account that already uses the current system account. " +
                        "Resolve the duplicate account before switching.")
            case .displacedLiveImportFailed:
                L("Agent Bar could not save the current system account before switching.")
            case .managedStoreCommitFailed:
                L("Agent Bar could not update managed account storage.")
            case .liveAuthSwapFailed:
                L("Agent Bar could not replace the live Codex auth on this Mac.")
            case .liveAuthChangedDuringPromotion, .targetAuthChangedDuringPromotion, .liveHomeIsManaged:
                error.localizedDescription
            }

            return CodexSystemAccountPromotionUserFacingError(title: title, message: message)
        }

        return CodexSystemAccountPromotionUserFacingError(title: title, message: error.localizedDescription)
    }
}

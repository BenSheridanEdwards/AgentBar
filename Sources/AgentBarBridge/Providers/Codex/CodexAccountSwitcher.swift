import AgentBarKit
import CodexBarCore
import Foundation

/// Executes an already validated plan. Locking, leases, audit and post-checks belong to AgentBarService.
@MainActor
public struct CodexAccountSwitcher: AccountSwitcher {
    private let store: FileManagedCodexAccountStore
    private let managedHomesRoot: URL
    private let homes: AgentBarHomes
    private let fileManager: FileManager

    public init(
        store: FileManagedCodexAccountStore,
        managedHomesRoot: URL,
        homes: AgentBarHomes,
        fileManager: FileManager = .default)
    {
        self.store = store
        self.managedHomesRoot = managedHomesRoot
        self.homes = homes
        self.fileManager = fileManager
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        guard plan.provider == .codex, plan.targetRef.provider == .codex else {
            throw SwitchRefusal(
                code: .switcherUnavailable,
                detail: "No Agent Bar adapter is available for this account")
        }
        do {
            let liveHome = CodexLiveAccountMatcher.liveHomeURL(homes: self.homes)
            if plan.targetRef.source == .codexSystem, plan.targetRef.opaqueID == "live" {
                try self.validateSystemCredentials(at: liveHome)
                if plan.scope == .agent || plan.handoffRequired { return Self.defaultHomeOutcome(home: liveHome) }
                return SwitchOutcome()
            }
            guard plan.targetRef.source == .codexManaged,
                  let id = UUID(uuidString: plan.targetRef.opaqueID),
                  let account = try self.store.loadAccountMetadata().account(id: id)
            else {
                throw SwitchRefusal(code: .unknownTarget, detail: "The target managed account no longer exists")
            }
            if plan.scope == .agent || plan.handoffRequired {
                guard self.fileManager.isReadableFile(
                    atPath: URL(fileURLWithPath: account.managedHomePath).appendingPathComponent("auth.json").path)
                else {
                    throw SwitchRefusal(code: .credential, detail: "Target account credentials are unavailable")
                }
                if try CodexLiveAccountMatcher(liveHomeURL: liveHome).isLive(account) {
                    return Self.defaultHomeOutcome(home: liveHome)
                }
                return SwitchOutcome(env: SwitchEnvironment(
                    codexHome: account.managedHomePath, unset: ["OPENAI_API_KEY"]))
            }
            return try await self.promote(id: id, liveHome: liveHome)
        } catch {
            throw Self.refusal(for: error)
        }
    }

    private static func defaultHomeOutcome(home: URL) -> SwitchOutcome {
        SwitchOutcome(
            env: SwitchEnvironment(codexHome: home.path, unset: ["OPENAI_API_KEY"]),
            warnings: ["uses-default-home"])
    }

    private func validateSystemCredentials(at home: URL) throws(SwitchRefusal) {
        do {
            guard let data = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: home) else {
                throw CodexOAuthCredentialsError.notFound
            }
            _ = try CodexOAuthCredentialsStore.parse(data: data)
        } catch {
            throw SwitchRefusal(code: .credential, detail: "Target account credentials are unavailable")
        }
    }

    private func promote(id: UUID, liveHome: URL) async throws -> SwitchOutcome {
        #if os(macOS)
        var environment = self.homes.baseEnvironment
        environment["CODEX_HOME"] = liveHome.path
        let transaction = CodexAccountPromotionTransaction(
            store: self.store,
            homeFactory: CodexManagedHomeFactory(root: self.managedHomesRoot),
            authMaterialReader: DefaultCodexAuthMaterialReader(),
            liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
            baseEnvironment: environment,
            fileManager: self.fileManager)
        let result = try await transaction.promoteManagedAccount(id: id)
        return SwitchOutcome(warnings: result.didMutateLiveAuth ? ["codex-app-server-restart-recommended"] : [])
        #else
        throw SwitchRefusal(code: .switcherUnavailable, detail: "Agent Bar machine switching requires macOS")
        #endif
    }

    private static func refusal(for error: any Error) -> SwitchRefusal {
        if let refusal = error as? SwitchRefusal { return refusal }
        if let lockError = error as? ManagedCodexAccountLockError, lockError == .busy {
            return SwitchRefusal(
                code: .lockBusy,
                detail: "Another Agent Bar account change is in progress; retry shortly")
        }
        if let repair = error as? ManagedLiveCredentialHomeError {
            return SwitchRefusal(code: .credential, detail: repair.localizedDescription)
        }
        if error is ManagedCodexLinkedHomeOwner.Refusal {
            return SwitchRefusal(code: .credential, detail: "The saved account no longer owns its linked Codex home")
        }
        if let promotionError = error as? CodexAccountPromotionError {
            switch promotionError {
            case .targetManagedAccountNotFound:
                return SwitchRefusal(code: .unknownTarget, detail: "The target managed account no longer exists")
            case .targetManagedAccountAuthMissing, .targetManagedAccountAuthUnreadable:
                return SwitchRefusal(code: .credential, detail: "Target account credentials are unavailable")
            default: break
            }
        }
        return SwitchRefusal(code: .adapterFailed, detail: "Agent Bar could not safely switch the Codex account")
    }
}

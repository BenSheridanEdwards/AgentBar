import Foundation

@MainActor
package protocol CodexAccountReconciliationSnapshotLoading: Sendable {
    func loadSnapshot() async -> CodexAccountReconciliationSnapshot
}

package protocol CodexAuthMaterialReading: Sendable {
    func readAuthData(homeURL: URL) throws -> Data?
}

package protocol CodexLiveAuthSwapping: Sendable {
    func swapLiveAuthData(_ data: Data, liveHomeURL: URL) throws
}

package protocol ManagedCodexHomeProducing: Sendable {
    var root: URL { get }
    func makeHomeURL() -> URL
    func validateManagedHomeForDeletion(_ url: URL) throws
}

package protocol ManagedCodexWorkspaceResolving: Sendable {
    func resolveWorkspaceIdentity(homePath: String, providerAccountID: String) async -> CodexOpenAIWorkspaceIdentity?
    func availableWorkspaceIdentities(homePath: String) async -> [CodexOpenAIWorkspaceIdentity]
}

extension ManagedCodexWorkspaceResolving {
    package func availableWorkspaceIdentities(homePath _: String) async -> [CodexOpenAIWorkspaceIdentity] { [] }
}

package struct DefaultCodexAuthMaterialReader: CodexAuthMaterialReading {
    package init() {}
    package func readAuthData(homeURL: URL) throws -> Data? {
        var authFileURL = CodexAuthFingerprint.authFileURL(homePath: homeURL.path)
        if !CodexCredentialFileAccess.permits(authFileURL) {
            // The fixture guard remains strict. Only our marked directory alias may resolve to a
            // separately authorized live home; never authorize an arbitrary symlink destination.
            guard CodexCredentialFileAccess
                .permits(homeURL.deletingLastPathComponent().appendingPathComponent("auth.json")),
                let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: homeURL.path),
                destination.hasPrefix("/") else { return nil }
            let live = URL(fileURLWithPath: destination, isDirectory: true)
            let canonical = live.appendingPathComponent("auth.json")
            guard CodexCredentialFileAccess.permits(canonical),
                  try ManagedLiveCredentialHome(home: homeURL, live: live).isLinked() else { return nil }
            authFileURL = canonical
        }
        guard CodexCredentialFileAccess.fileExists(at: authFileURL) else {
            return nil
        }
        return try CodexCredentialFileAccess.read(at: authFileURL)
    }
}

package struct DefaultCodexLiveAuthSwapper: CodexLiveAuthSwapping {
    package init() {}
    package func swapLiveAuthData(_ data: Data, liveHomeURL: URL) throws {
        let liveAuthURL = CodexAuthFingerprint.authFileURL(homePath: liveHomeURL.path)
        guard CodexCredentialFileAccess.permits(liveAuthURL) else { throw CodexOAuthCredentialsError.notFound }
        if try CodexCredentialFileAccess.substituteWriteForTesting(at: liveAuthURL) {
            return
        }
        try CodexCredentialFileAccess.createDirectory(forCredentialAt: liveAuthURL)

        let previous = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: liveHomeURL)
        if let previous {
            try CredentialBackups.save(previous, beside: liveAuthURL)
        }
        try CredentialFileWriter.writePrivate(data, to: liveAuthURL) { _ in
            guard try DefaultCodexAuthMaterialReader().readAuthData(homeURL: liveHomeURL) == previous else {
                throw CodexAccountPromotionError.liveAuthChangedDuringPromotion
            }
        }
    }
}

package struct CodexAccountPromotionResult: Equatable, Sendable {
    package enum Outcome: Equatable, Sendable {
        case promoted
        case convergedNoOp
    }

    package enum DisplacedLiveDisposition: Equatable, Sendable {
        case none
        case alreadyManaged(managedAccountID: UUID)
        case imported(managedAccountID: UUID)
    }

    package let targetManagedAccountID: UUID
    package let outcome: Outcome
    package let displacedLiveDisposition: DisplacedLiveDisposition
    package let didMutateLiveAuth: Bool
    package let resultingActiveSource: CodexActiveSource
    package var daemonRestartNote: String?
}

package enum CodexAccountPromotionError: Error, Equatable {
    case targetManagedAccountNotFound
    case targetManagedAccountAuthMissing
    case targetManagedAccountAuthUnreadable
    case targetManagedAccountWorkspaceDiffersFromAuthDefault
    case liveAccountUnreadable
    case liveAccountMissingIdentityForPreservation
    case liveAccountAPIKeyOnlyUnsupported
    case displacedLiveManagedAccountConflict
    case displacedLiveImportFailed
    case managedStoreCommitFailed
    case liveAuthSwapFailed
    case liveAuthChangedDuringPromotion
    case targetAuthChangedDuringPromotion
    case liveHomeIsManaged
}

package struct CodexAccountPromotionTransaction: Sendable {
    private let store: any ManagedCodexAccountStoring
    private let homeFactory: any ManagedCodexHomeProducing
    // The CLI omits app snapshots and network-backed workspace enrichment.
    private let workspaceResolver: (any ManagedCodexWorkspaceResolving)?
    private let snapshotLoader: (any CodexAccountReconciliationSnapshotLoading)?
    private let authMaterialReader: any CodexAuthMaterialReading
    private let liveAuthSwapper: any CodexLiveAuthSwapping
    @ProcessEnvironment private var baseEnvironment: [String: String]
    private let fileAccess: CodexPromotionFileAccess

    package init(
        store: any ManagedCodexAccountStoring,
        homeFactory: any ManagedCodexHomeProducing,
        workspaceResolver: (any ManagedCodexWorkspaceResolving)? = nil,
        snapshotLoader: (any CodexAccountReconciliationSnapshotLoading)? = nil,
        authMaterialReader: any CodexAuthMaterialReading,
        liveAuthSwapper: any CodexLiveAuthSwapping,
        baseEnvironment: [String: String],
        fileManager: FileManager = .default)
    {
        self.store = store
        self.homeFactory = homeFactory
        self.workspaceResolver = workspaceResolver
        self.snapshotLoader = snapshotLoader
        self.authMaterialReader = authMaterialReader
        self.liveAuthSwapper = liveAuthSwapper
        self.baseEnvironment = baseEnvironment
        self.fileAccess = CodexPromotionFileAccess(fileManager)
    }

    @concurrent
    package func promoteManagedAccount(id: UUID) async throws -> CodexAccountPromotionResult {
        try await ManagedCodexAccountLock.withConcurrentLock(at: self.store.lockURL) {
            try await self.promoteLocked(id: id)
        }
    }

    @concurrent
    package func promoteManagedAccount(
        resolveTargetID: @Sendable ([ManagedCodexAccount]) throws -> UUID) async throws -> CodexAccountPromotionResult
    {
        try await ManagedCodexAccountLock.withConcurrentLock(at: self.store.lockURL) {
            let targetID = try resolveTargetID(self.store.loadAccounts().accounts)
            return try await self.promoteLocked(id: targetID)
        }
    }

    private func promoteLocked(id: UUID) async throws -> CodexAccountPromotionResult {
        let contextBuilder = PreparedPromotionContextBuilder(
            store: self.store,
            workspaceResolver: self.workspaceResolver,
            snapshotLoader: self.snapshotLoader,
            authMaterialReader: self.authMaterialReader,
            baseEnvironment: self.baseEnvironment,
            fileAccess: self.fileAccess)
        let context = try await contextBuilder.build(targetID: id)
        let liveHomePath = context.live.homeURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard !context.storedManagedAccounts.contains(where: {
            URL(fileURLWithPath: $0.persisted.managedHomePath, isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path == liveHomePath &&
                (try? ManagedLiveCredentialHome(
                    home: URL(fileURLWithPath: $0.persisted.managedHomePath), live: context.live.homeURL).isLinked()) !=
                true
        }) else {
            // Preservation in the destination would be destroyed by the subsequent auth swap.
            throw CodexAccountPromotionError.liveHomeIsManaged
        }

        if let resultingActiveSource = self.convergedActiveSource(for: context) {
            // Matching credentials are a read-only convergence. Only an actual promotion changes home layout.
            return CodexAccountPromotionResult(
                targetManagedAccountID: id,
                outcome: .convergedNoOp,
                displacedLiveDisposition: .none,
                didMutateLiveAuth: false,
                resultingActiveSource: resultingActiveSource)
        }

        guard !context.target.selectedWorkspaceDiffersFromAuthDefault else {
            throw CodexAccountPromotionError.targetManagedAccountWorkspaceDiffersFromAuthDefault
        }

        let linkedBefore = Set(context.storedManagedAccounts.compactMap { account -> UUID? in
            let link = ManagedLiveCredentialHome(
                home: URL(fileURLWithPath: account.persisted.managedHomePath),
                live: context.live.homeURL)
            return (try? link.isLinked()) == true ? account.persisted.id : nil
        })
        let targetAuthMaterial = try self.requiredTargetAuthMaterial(from: context.target)
        let preservationPlan = CodexDisplacedLivePreservationPlanner().makePlan(context: context)
        let executionResult = try CodexDisplacedLivePreservationExecutor(
            store: self.store,
            homeFactory: self.homeFactory,
            authMaterialReader: self.authMaterialReader,
            fileAccess: self.fileAccess)
            .execute(plan: preservationPlan, context: context)

        let expectedLiveData: Data? = switch context.live.homeState {
        case .missing: nil
        case .unreadable: nil
        case let .apiKeyOnly(material), let .readable(material): material.rawData
        }
        do {
            guard try self.authMaterialReader.readAuthData(homeURL: targetAuthMaterial.homeURL) == targetAuthMaterial
                .rawData
            else { throw CodexAccountPromotionError.targetAuthChangedDuringPromotion }
            guard try self.authMaterialReader.readAuthData(homeURL: context.live.homeURL) == expectedLiveData else {
                throw CodexAccountPromotionError.liveAuthChangedDuringPromotion
            }
            try self.verifyPreservedLiveAuth(executionResult: executionResult, context: context)
            do {
                try self.liveAuthSwapper.swapLiveAuthData(targetAuthMaterial.rawData, liveHomeURL: context.live.homeURL)
                try ManagedLiveCredentialHome(home: targetAuthMaterial.homeURL, live: context.live.homeURL)
                    .attach(expectedAuth: targetAuthMaterial.rawData)
            } catch {
                // A failed undo may have left the target alias pointing at live. Restoring the
                // displaced owner here would silently hand that owner to target-account bots.
                if error as? ManagedLiveCredentialHomeError == .repairNeeded { throw error }
                if try self.authMaterialReader.readAuthData(homeURL: context.live.homeURL) == targetAuthMaterial
                    .rawData
                {
                    if let expectedLiveData {
                        try self.liveAuthSwapper.swapLiveAuthData(expectedLiveData, liveHomeURL: context.live.homeURL)
                    } else {
                        try CredentialFileRemoval.removeIfUnchanged(
                            targetAuthMaterial.rawData, at: context.live.homeURL.appendingPathComponent("auth.json"))
                    }
                }
                if error is ManagedLiveCredentialHomeError { throw error }
                throw CodexAccountPromotionError.liveAuthSwapFailed
            }
        } catch {
            if error as? ManagedLiveCredentialHomeError == .repairNeeded { throw error }
            try self.rollbackPreservation(
                executionResult: executionResult,
                context: context,
                linkedBefore: linkedBefore)
            throw error
        }

        return CodexAccountPromotionResult(
            targetManagedAccountID: id,
            outcome: .promoted,
            displacedLiveDisposition: executionResult,
            didMutateLiveAuth: true,
            resultingActiveSource: .liveSystem,
            daemonRestartNote: nil)
    }

    private func convergedActiveSource(for context: PreparedPromotionContext) -> CodexActiveSource? {
        if let liveAuthIdentity = context.live.authIdentity {
            let targetIdentity = context.target.remoteIdentity
            guard CodexIdentityMatcher.matches(
                targetIdentity.identity,
                lhsEmail: targetIdentity.email,
                liveAuthIdentity.identity,
                rhsEmail: liveAuthIdentity.email)
            else {
                return nil
            }

            if liveAuthIdentity.email != nil {
                return .liveSystem
            }

            if liveAuthIdentity.providerAccountID != nil {
                return .managedAccount(id: context.target.persisted.id)
            }

            return nil
        }

        guard let snapshot = context.snapshot, let liveSystemAccount = snapshot.liveSystemAccount else {
            return nil
        }

        guard CodexIdentityMatcher.matches(
            snapshot.managedRemoteIdentity(for: context.target.persisted),
            lhsEmail: snapshot.runtimeEmail(for: context.target.persisted),
            snapshot.runtimeIdentity(for: liveSystemAccount),
            rhsEmail: liveSystemAccount.email)
        else {
            return nil
        }

        return .liveSystem
    }

    /// Preservation must still be intact when the swap removes the original credentials.
    private func verifyPreservedLiveAuth(
        executionResult: CodexAccountPromotionResult.DisplacedLiveDisposition,
        context: PreparedPromotionContext) throws
    {
        guard case let .readable(live) = context.live.homeState else { return }
        var expectedData = live.rawData
        let preservedAccountID: UUID? = switch executionResult {
        case let .alreadyManaged(id), let .imported(id): id
        case .none: nil
        }
        guard let preservedAccountID else { return }
        guard let preservedAccount = try self.store.loadAccounts().account(id: preservedAccountID)
        else {
            throw CodexAccountPromotionError.displacedLiveManagedAccountConflict
        }
        if let previous = context.storedManagedAccounts.first(where: { $0.persisted.id == preservedAccountID }),
           case let .readable(material) = previous.homeState
        {
            expectedData = try CredentialFreshness.newest(
                live: live.rawData, managed: material.rawData, format: .codex, accountName: previous.persisted.email)
        }
        let preservedHomeURL = URL(fileURLWithPath: preservedAccount.managedHomePath, isDirectory: true)
        guard (try? self.authMaterialReader.readAuthData(homeURL: preservedHomeURL)) == expectedData else {
            throw CodexAccountPromotionError.displacedLiveManagedAccountConflict
        }
    }

    private func rollbackPreservation(
        executionResult: CodexAccountPromotionResult.DisplacedLiveDisposition,
        context: PreparedPromotionContext,
        linkedBefore: Set<UUID>) throws
    {
        guard case let .alreadyManaged(id) = executionResult,
              let before = context.storedManagedAccounts.first(where: { $0.persisted.id == id }),
              case let .readable(previous) = before.homeState,
              case let .readable(live) = context.live.homeState else { return }
        if linkedBefore.contains(id) {
            do {
                try self.relinkPreservedOwner(previous: previous, live: live)
            } catch {
                try? ManagedLiveCredentialHome.recordPendingRepair(at: previous.homeURL)
                throw error
            }
            return
        }
        let preserved = try CredentialFreshness.newest(
            live: live.rawData, managed: previous.rawData, format: .codex, accountName: before.persisted.email)
        guard try self.authMaterialReader.readAuthData(homeURL: previous.homeURL) == preserved else { return }
        try CredentialFileWriter.writePrivate(
            previous.rawData,
            to: previous.homeURL.appendingPathComponent("auth.json"))
        { _ in
            guard try self.authMaterialReader.readAuthData(homeURL: previous.homeURL) == preserved else {
                throw CodexAccountPromotionError.displacedLiveManagedAccountConflict
            }
        }
    }

    private func relinkPreservedOwner(previous: PreparedAuthMaterial, live: PreparedAuthMaterial) throws {
        guard let current = try self.authMaterialReader.readAuthData(homeURL: previous.homeURL),
              try self.authMaterialReader.readAuthData(homeURL: live.homeURL) == live.rawData,
              let identity = try? PreparedPromotionContextBuilder.runtimeAccount(from: current),
              identity.email == previous.authIdentity.email,
              CodexIdentityMatcher.matches(
                  identity.identity,
                  lhsEmail: identity.email,
                  previous.authIdentity.identity,
                  rhsEmail: previous.authIdentity.email)
        else { throw ManagedLiveCredentialHomeError.repairNeeded }
        let newest = try CredentialFreshness.newest(
            live: live.rawData,
            managed: current,
            format: .codex,
            accountName: previous.authIdentity.email ?? "this Codex account")
        if newest != live.rawData {
            try CredentialFileWriter.writePrivate(newest, to: live.homeURL.appendingPathComponent("auth.json")) { _ in
                guard try self.authMaterialReader.readAuthData(homeURL: live.homeURL) == live.rawData,
                      try self.authMaterialReader.readAuthData(homeURL: previous.homeURL) == current
                else { throw ManagedLiveCredentialHomeError.repairNeeded }
            }
        }
        do {
            try ManagedLiveCredentialHome(home: previous.homeURL, live: live.homeURL).attach(expectedAuth: current)
        } catch {
            throw ManagedLiveCredentialHomeError.repairNeeded
        }
    }

    private func requiredTargetAuthMaterial(from target: PreparedStoredManagedAccount) throws -> PreparedAuthMaterial {
        switch target.homeState {
        case let .readable(authMaterial):
            guard authMaterial.authIdentity.email != nil else {
                throw CodexAccountPromotionError.targetManagedAccountAuthUnreadable
            }
            return authMaterial
        case .missing:
            throw CodexAccountPromotionError.targetManagedAccountAuthMissing
        case .unreadable:
            throw CodexAccountPromotionError.targetManagedAccountAuthUnreadable
        }
    }
}

extension CodexAccountPromotionError: LocalizedError {
    package var errorDescription: String? {
        switch self {
        case .targetManagedAccountNotFound: "The selected managed account no longer exists."
        case .targetManagedAccountAuthMissing, .targetManagedAccountAuthUnreadable:
            "The selected managed account has missing or unreadable authentication."
        case .targetManagedAccountWorkspaceDiffersFromAuthDefault:
            "The selected workspace differs from the saved authentication default."
        case .liveAuthChangedDuringPromotion: "System authentication changed during promotion. Try again."
        case .targetAuthChangedDuringPromotion: "Managed authentication changed during promotion. Try again."
        case .liveHomeIsManaged:
            "System Codex home is a managed account home. Unset CODEX_HOME or select a separate home."
        case .liveAccountUnreadable, .liveAccountMissingIdentityForPreservation, .liveAccountAPIKeyOnlyUnsupported:
            "Cannot safely preserve the current system authentication."
        case .displacedLiveManagedAccountConflict: "Conflicting managed accounts prevent safe preservation."
        case .displacedLiveImportFailed, .managedStoreCommitFailed: "Could not preserve the current system account."
        case .liveAuthSwapFailed: "Could not atomically replace system authentication."
        }
    }
}

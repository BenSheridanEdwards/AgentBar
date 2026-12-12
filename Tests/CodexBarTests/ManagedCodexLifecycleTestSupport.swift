import CodexBarCore
import Foundation

extension ManagedCodexAccountService {
    convenience init(
        store: any ManagedCodexAccountStoring,
        homeFactory: any ManagedCodexHomeProducing,
        loginRunner: any ManagedCodexLoginRunning,
        identityReader: any ManagedCodexIdentityReading,
        workspaceResolver: any ManagedCodexWorkspaceResolving = EmptyLifecycleWorkspaces(),
        workspaceSelector: any ManagedCodexWorkspaceSelecting = CancelLifecycleWorkspaceSelection(),
        protectedHomes: @escaping @Sendable () throws -> [URL] = { [] },
        fileManager: FileManager = .default,
        removeWebsiteData: @escaping @MainActor (ManagedCodexAccount, @MainActor () -> Bool) async -> Void = { _, _ in
        })
    {
        self.init(
            store: store,
            homeFactory: homeFactory,
            loginRunner: loginRunner,
            identityReader: identityReader,
            workspaceResolver: workspaceResolver,
            workspaceSelector: workspaceSelector,
            protectedHomes: protectedHomes,
            fileManager: fileManager,
            now: { Date(timeIntervalSince1970: 100) },
            newID: { UUID() },
            removeWebsiteData: removeWebsiteData)
    }
}

private struct EmptyLifecycleWorkspaces: ManagedCodexWorkspaceResolving {
    func resolveWorkspaceIdentity(homePath _: String, providerAccountID _: String) async
    -> CodexOpenAIWorkspaceIdentity? { nil }
}

private struct CancelLifecycleWorkspaceSelection: ManagedCodexWorkspaceSelecting {
    func selectWorkspace(
        email _: String,
        currentWorkspaceID _: String?,
        workspaces _: [CodexOpenAIWorkspaceIdentity]) async
    -> CodexOpenAIWorkspaceIdentity? { nil }
}

func runFixtureCodexLogin(
    homePath: String,
    timeout: TimeInterval = 120,
    outputDrainTimeout: TimeInterval = 3,
    environment: [String: String],
    loginPATH: [String]?) async -> CLILoginRunner.Result
{
    await CodexLoginRunner.run(
        homePath: homePath,
        timeout: timeout,
        outputDrainTimeout: outputDrainTimeout,
        context: .init(
            environment: environment,
            loginPATH: loginPATH,
            workingDirectory: URL(fileURLWithPath: homePath),
            resolveExecutable: { env, _ in
                env["PATH"].map { URL(fileURLWithPath: $0).appendingPathComponent("codex").path }
            },
            processRunner: FoundationCLILoginProcessRunner(sleep: BoundedTaskJoinTiming.sleep)))
}

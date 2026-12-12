import AppKit
import CodexBarCore
import Foundation

extension ManagedCodexAccountServiceError {
    var userFacingMessage: String {
        switch self {
        case let .loginFailed(result):
            CodexLoginAlertPresentation.managedLoginFailureMessage(for: result)
        case .savedAccountConflict:
            L("Agent Bar could not update managed account storage.")
        case .missingEmail:
            L("managed_login_missing_email")
        case .workspaceSelectionCancelled:
            L("workspace_selection_cancelled")
        case let .unsafeManagedHome(path):
            String(format: L("unsafe_managed_home"), path)
        }
    }
}

struct CodexWorkspaceAlertSelector: ManagedCodexWorkspaceSelecting {
    @MainActor
    func selectWorkspace(
        email: String,
        currentWorkspaceID: String?,
        workspaces: [CodexOpenAIWorkspaceIdentity]) async -> CodexOpenAIWorkspaceIdentity?
    {
        guard workspaces.count > 1 else { return workspaces.first }

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        let sortedWorkspaces = workspaces.sorted { lhs, rhs in
            self.workspaceTitle(lhs) < self.workspaceTitle(rhs)
        }
        for workspace in sortedWorkspaces {
            popup.addItem(withTitle: self.workspaceTitle(workspace))
            popup.lastItem?.representedObject = workspace.workspaceAccountID
        }
        if let currentWorkspaceID,
           let selectedIndex = sortedWorkspaces.firstIndex(where: { $0.workspaceAccountID == currentWorkspaceID })
        {
            popup.selectItem(at: selectedIndex)
        }

        let alert = NSAlert()
        alert.messageText = L("Choose Codex workspace")
        alert.informativeText = String(format: L("multiple_workspaces_found"), email)
        alert.alertStyle = .informational
        alert.accessoryView = popup
        alert.addButton(withTitle: L("Add Workspace"))
        alert.addButton(withTitle: L("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else {
            return nil
        }
        let selectedWorkspaceID = popup.selectedItem?.representedObject as? String
        return sortedWorkspaces.first { $0.workspaceAccountID == selectedWorkspaceID }
    }

    private func workspaceTitle(_ workspace: CodexOpenAIWorkspaceIdentity) -> String {
        workspace.workspaceLabel ?? workspace.workspaceAccountID
    }
}

extension ManagedCodexHomeFactory {
    static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
        return Self.rootURL(applicationSupportDirectory: base)
    }
}

extension ManagedCodexAccountService {
    convenience init(fileManager: FileManager = .default) {
        let environment = ProcessInfo.processInfo.environment
        // Empty environment selects the default live home. Absolute CODEX_HOME is protected separately.
        let defaultCodexHome = CodexHomeScope.ambientHomeURL(env: [:], fileManager: fileManager)
        let protectedHomes = Self.protectedCodexHomes(environment: environment, defaultHome: defaultCodexHome)
        self.init(
            store: FileManagedCodexAccountStore(fileManager: fileManager),
            homeFactory: ManagedCodexHomeFactory(
                root: ManagedCodexHomeFactory.defaultRootURL(fileManager: fileManager), newID: { UUID() }),
            loginRunner: DefaultManagedCodexLoginRunner(context: .init(
                environment: environment,
                loginPATH: LoginShellPathCache.shared.current,
                workingDirectory: URL(fileURLWithPath: fileManager.currentDirectoryPath),
                resolveExecutable: { env, paths in BinaryLocator.resolveCodexBinary(env: env, loginPATH: paths) },
                processRunner: FoundationCLILoginProcessRunner(sleep: { try await Task.sleep(for: $0) }))),
            identityReader: DefaultManagedCodexIdentityReader(environment: environment),
            workspaceResolver: Self.productionWorkspaceResolver(environment: environment),
            workspaceSelector: CodexWorkspaceAlertSelector(),
            files: ManagedCodexHomeFilesystem(),
            protectedHomes: { protectedHomes },
            fileManager: fileManager,
            now: { Date() },
            newID: { UUID() },
            removeWebsiteData: OpenAIDashboardWebsiteDataStore.removeStore(forRemovedAccount:isStillRemoved:))
    }

    /// Paths only. This does not read directory contents or touch a live Codex home.
    private static func protectedCodexHomes(environment: [String: String], defaultHome: URL) -> [URL] {
        var homes = [defaultHome]
        if let codexHome = environment["CODEX_HOME"], codexHome.hasPrefix("/") {
            homes.append(URL(fileURLWithPath: codexHome, isDirectory: true))
        }
        return homes
    }

    static func productionWorkspaceResolver(environment: [String: String]) -> DefaultManagedCodexWorkspaceResolver {
        DefaultManagedCodexWorkspaceResolver(
            environment: environment,
            workspaceCache: CodexOpenAIWorkspaceIdentityCache(),
            transport: CodexAuthenticatedHTTPTransport.current)
    }
}

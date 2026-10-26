import Foundation

/// A linked home follows the machine login. Keep the saved owner bound at each app/adapter read boundary.
package enum ManagedCodexLinkedHomeOwner {
    private static let homeKey = "CODEXBAR_MANAGED_CODEX_HOME"
    private static let emailKey = "CODEXBAR_MANAGED_CODEX_OWNER"
    private static let workspaceKey = "CODEXBAR_MANAGED_CODEX_WORKSPACE"
    private static let linkedKey = "CODEXBAR_MANAGED_CODEX_LINKED"

    package enum Refusal: LocalizedError {
        case ownerChanged

        package var errorDescription: String? {
            "The linked Codex home no longer matches its saved account. Reauthenticate that account in Agent Bar."
        }
    }

    package static func validate(_ account: ManagedCodexAccount) throws {
        let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        try ManagedLiveCredentialHome.requireNoRepairMarker(at: home)
        guard self.isSymlink(home) else { return }
        try self.validateLink(home)
        guard let data = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: home) else {
            throw Refusal.ownerChanged
        }
        try self.validateCredential(data, email: account.email, workspace: account.effectiveWorkspaceAccountID)
    }

    /// Carry only identity metadata so a retained fetch context can revalidate newly read credential bytes.
    package static func environment(base: [String: String], account: ManagedCodexAccount) -> [String: String] {
        var environment = CodexHomeScope.scopedEnvironment(base: base, codexHome: account.managedHomePath)
        let home = URL(fileURLWithPath: account.managedHomePath, isDirectory: true)
        environment[self.homeKey] = home.standardizedFileURL.path
        environment[self.emailKey] = account.email
        environment[self.workspaceKey] = account.effectiveWorkspaceAccountID
        environment[self.linkedKey] = self.isSymlink(home) ? "1" : "0"
        return environment
    }

    package static func validateRead(_ data: Data, home: URL, environment: [String: String]) throws {
        guard environment[self.homeKey] == home.standardizedFileURL.path,
              let email = environment[self.emailKey] else { return }
        try ManagedLiveCredentialHome.requireNoRepairMarker(at: home)
        let currentlyLinked = self.isSymlink(home)
        guard environment[self.linkedKey] == "1" || currentlyLinked else { return }
        if currentlyLinked { try self.validateLink(home) }
        try self.validateCredential(data, email: email, workspace: environment[self.workspaceKey])
    }

    package static func validateBeforeNativeLaunch(environment: [String: String]) throws {
        guard let path = environment["CODEX_HOME"],
              environment[self.homeKey] == URL(fileURLWithPath: path).standardizedFileURL.path,
              environment[self.emailKey] != nil else { return }
        let home = URL(fileURLWithPath: path, isDirectory: true)
        try ManagedLiveCredentialHome.requireNoRepairMarker(at: home)
        guard environment[self.linkedKey] == "1" || self.isSymlink(home) else { return }
        guard let data = try DefaultCodexAuthMaterialReader().readAuthData(homeURL: home) else {
            throw Refusal.ownerChanged
        }
        try self.validateRead(data, home: home, environment: environment)
    }

    private static func isSymlink(_ home: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: home.path)
        return attributes?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    private static func validateLink(_ home: URL) throws {
        guard self.isSymlink(home),
              (try? ManagedLiveCredentialHome(home: home, live: home.resolvingSymlinksInPath()).isLinked()) == true
        else { throw Refusal.ownerChanged }
    }

    private static func validateCredential(_ data: Data, email: String, workspace: String?) throws {
        let credentials = try CodexOAuthCredentialsStore.parse(data: data)
        guard !credentials.isAPIKey,
              let expectedEmail = CodexIdentityResolver.normalizeEmail(email),
              CodexNativeCredentialOwnerIdentity.normalizedEmail(fromIDToken: credentials.idToken) == expectedEmail
        else { throw Refusal.ownerChanged }
        if let workspace {
            let native = try PreparedPromotionContextBuilder.runtimeAccount(from: data)
            guard native.identity == .providerAccount(id: workspace) else { throw Refusal.ownerChanged }
        }
    }
}

import Foundation

package struct DefaultManagedCodexIdentityReader: ManagedCodexIdentityReading {
    @ProcessEnvironment private var environment: [String: String]

    package init(environment: [String: String]) {
        self.environment = environment
    }

    package func loadAccountIdentity(homePath: String) throws -> CodexAuthBackedAccount {
        let env = CodexHomeScope.scopedEnvironment(
            base: self.environment,
            codexHome: homePath)
        return UsageFetcher(environment: env).loadAuthBackedCodexAccount()
    }
}

package struct DefaultManagedCodexWorkspaceResolver: ManagedCodexWorkspaceResolving {
    @ProcessEnvironment private var environment: [String: String]
    private let transport: any ProviderHTTPTransport
    private let workspaceCache: CodexOpenAIWorkspaceIdentityCache

    package init(
        environment: [String: String],
        workspaceCache: CodexOpenAIWorkspaceIdentityCache,
        transport: any ProviderHTTPTransport)
    {
        self.workspaceCache = workspaceCache
        self.environment = environment
        self.transport = transport
    }

    package func resolveWorkspaceIdentity(
        homePath: String,
        providerAccountID: String) async -> CodexOpenAIWorkspaceIdentity?
    {
        let normalizedProviderAccountID = ManagedCodexAccount.normalizeProviderAccountID(providerAccountID)
            ?? providerAccountID
        let env = CodexHomeScope.scopedEnvironment(
            base: self.environment,
            codexHome: homePath)

        if let credentials = try? CodexOAuthCredentialsStore.load(env: env),
           let authoritativeIdentity = try? await CodexOpenAIWorkspaceResolver.resolve(
               credentials: credentials,
               session: self.transport)
        {
            try? self.workspaceCache.store(authoritativeIdentity)
            return authoritativeIdentity
        }

        let cachedLabel = self.workspaceCache.workspaceLabel(for: normalizedProviderAccountID)
        return CodexOpenAIWorkspaceIdentity(
            workspaceAccountID: normalizedProviderAccountID,
            workspaceLabel: cachedLabel)
    }

    package func availableWorkspaceIdentities(homePath: String) async -> [CodexOpenAIWorkspaceIdentity] {
        let env = CodexHomeScope.scopedEnvironment(
            base: self.environment,
            codexHome: homePath)
        guard let credentials = try? CodexOAuthCredentialsStore.load(env: env),
              let identities = try? await CodexOpenAIWorkspaceResolver.listWorkspaces(
                  credentials: credentials,
                  session: self.transport)
        else {
            return []
        }

        for identity in identities {
            try? self.workspaceCache.store(identity)
        }
        return identities
    }
}

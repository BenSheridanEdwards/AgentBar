import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func codexAccountsCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "codex-accounts",
            abstract: "List, sign in, promote, or remove managed Codex accounts",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "list",
                    abstract: "List managed accounts without credential contents",
                    discussion: nil,
                    signature: CommandSignature.describe(ConfigOptions()).flattened()),
                CommandDescriptor(
                    name: "add",
                    abstract: "Sign in to a new Agent Bar-managed Codex home.",
                    discussion: nil,
                    signature: CommandSignature.describe(CodexAccountAddOptions()).flattened()),
                CommandDescriptor(
                    name: "promote",
                    abstract: "Explicitly replace system auth after preserving its account",
                    discussion: nil,
                    signature: CommandSignature.describe(CodexAccountPromoteOptions()).flattened()),
                CommandDescriptor(
                    name: "remove",
                    abstract: "Remove a managed Codex account and its private home.",
                    discussion: nil,
                    signature: CommandSignature.describe(CodexAccountRemoveOptions()).flattened()),
            ],
            defaultSubcommandName: "list")
    }

    @MainActor
    static func runCodexAccounts(path: [String], values: ParsedValues) async {
        let output = CLIOutputPreferences.from(values: values)
        #if os(macOS)
        let result = await self.executeCodexAccounts(path: path, values: values, output: output) {
            self.productionCodexAccountsRuntime()
        }
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.errorText.isEmpty {
            self.writeStderr(result.errorText.hasSuffix("\n") ? result.errorText : result.errorText + "\n")
        }
        if result.exitCode != 0 { self.platformExit(result.exitCode) }
        #else
        Self.exit(
            code: .failure,
            message: "Managed Codex account commands are only available on macOS.",
            output: output,
            kind: .args)
        #endif
    }

    static func resolveCodexAccount(selector: String, accounts: [ManagedCodexAccount]) throws -> ManagedCodexAccount {
        let normalized = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID(uuidString: normalized)
        let matches = accounts.filter {
            id == nil ? $0.email.caseInsensitiveCompare(normalized) == .orderedSame : $0.id == id
        }
        guard matches.count == 1, let account = matches.first else {
            throw matches.isEmpty ? CodexAccountCLIError.unknownAccount : CodexAccountCLIError.ambiguousAccount
        }
        return account
    }

    @MainActor
    static func codexAccountRows(
        accounts: [ManagedCodexAccount],
        liveHome: URL,
        reader: any CodexAuthMaterialReading) -> [CodexAccountListRow]
    {
        func inspect(_ home: URL) -> CodexAuthBackedAccount? {
            guard let data = try? reader.readAuthData(homeURL: home) else { return nil }
            return try? PreparedPromotionContextBuilder.runtimeAccount(from: data)
        }
        var runtimeAccounts: [UUID: CodexAuthBackedAccount] = [:]
        for account in accounts {
            runtimeAccounts[account.id] = inspect(URL(fileURLWithPath: account.managedHomePath, isDirectory: true))
        }
        return Self.codexAccountRows(accounts: accounts, live: inspect(liveHome), runtimeAccounts: runtimeAccounts)
    }

    static func codexAccountRows(
        accounts: [ManagedCodexAccount],
        live: CodexAuthBackedAccount?,
        runtimeAccounts: [UUID: CodexAuthBackedAccount] = [:]) -> [CodexAccountListRow]
    {
        accounts.map { account in
            CodexAccountListRow(id: account.id.uuidString, email: account.email, isSystemAccount: live.flatMap { live in
                runtimeAccounts[account.id].map { runtime in
                    let identity = account.effectiveWorkspaceAccountID.map { CodexIdentity.providerAccount(id: $0) }
                        ?? runtime.identity
                    return CodexIdentityMatcher.matches(
                        identity,
                        lhsEmail: runtime.email,
                        live.identity,
                        rhsEmail: live.email)
                }
            } ?? false)
        }
    }
}

struct CodexAccountAddOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("label"), help: "Optional local alias for the managed account.") var label: String?
}

struct CodexAccountPromoteOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Argument(help: "Exact managed account UUID or unambiguous email.") var account: String = ""
}

struct CodexAccountRemoveOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Argument(help: "Exact managed account UUID or unambiguous email.") var account: String = ""
    @Flag(name: .long("confirm"), help: "Confirm removal; required.") var confirm: Bool = false
}

struct CodexAccountListRow: Encodable {
    let id: String
    let email: String
    let isSystemAccount: Bool
}

#if os(macOS)
extension CodexBarCLI {
    /// Production composition only. Tests inject a runtime and never call this.
    /// Login PATH is the cached value; this does not spawn a shell to capture it.
    @MainActor
    static func productionCodexAccountsRuntime() -> CodexAccountsCommandRuntime {
        let environment = ProcessInfo.processInfo.environment
        let fileManager = FileManager.default
        let store = FileManagedCodexAccountStore(fileManager: fileManager)
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
        let homeFactory = ManagedCodexHomeFactory(
            root: ManagedCodexHomeFactory.rootURL(applicationSupportDirectory: support),
            newID: { UUID() })
        let liveHome = CodexHomeScope.ambientHomeURL(env: environment, fileManager: fileManager)
        let protected = self.protectedCodexHomes(environment: environment, fileManager: fileManager)
        let service = ManagedCodexAccountService(
            store: store,
            homeFactory: homeFactory,
            loginRunner: CLIProgressCodexLoginRunner(environment: environment, fileManager: fileManager),
            identityReader: DefaultManagedCodexIdentityReader(environment: environment),
            workspaceResolver: DefaultManagedCodexWorkspaceResolver(
                environment: environment,
                workspaceCache: CodexOpenAIWorkspaceIdentityCache(),
                transport: CodexAuthenticatedHTTPTransport.current),
            workspaceSelector: CLIAuthenticatedWorkspaceSelector(),
            protectedHomes: { protected },
            fileManager: fileManager,
            now: { Date() },
            newID: { UUID() })
        let promotion = CodexAccountPromotionTransaction(
            store: store,
            homeFactory: homeFactory,
            authMaterialReader: DefaultCodexAuthMaterialReader(),
            liveAuthSwapper: DefaultCodexLiveAuthSwapper(),
            baseEnvironment: environment,
            fileManager: fileManager)
        return CodexAccountsCommandRuntime(
            store: store,
            service: service,
            liveHome: liveHome,
            authReader: DefaultCodexAuthMaterialReader(),
            promotion: promotion)
    }

    private static func protectedCodexHomes(environment: [String: String], fileManager: FileManager) -> [URL] {
        var homes = [CodexHomeScope.ambientHomeURL(env: [:], fileManager: fileManager)]
        if let codexHome = environment["CODEX_HOME"], codexHome.hasPrefix("/") {
            homes.append(URL(fileURLWithPath: codexHome, isDirectory: true))
        }
        return homes
    }
}

private struct CLIProgressCodexLoginRunner: ManagedCodexLoginRunning {
    private let context: CodexLoginRunner.Context

    init(environment: [String: String], fileManager: FileManager) {
        self.context = CodexLoginRunner.Context(
            environment: environment,
            loginPATH: LoginShellPathCache.shared.current,
            workingDirectory: URL(fileURLWithPath: fileManager.currentDirectoryPath),
            resolveExecutable: { env, paths in
                BinaryLocator.resolveCodexBinary(env: env, loginPATH: paths)
            },
            processRunner: FoundationCLILoginProcessRunner(sleep: { try await Task.sleep(for: $0) }))
    }

    func run(homePath: String, timeout: TimeInterval) async -> CLILoginRunner.Result {
        await CodexLoginRunner.run(
            homePath: homePath,
            timeout: timeout,
            context: self.context,
            onProgress: { CodexBarCLI.writeStderr($0) })
    }
}
#endif

enum CodexAccountCLIError: Error, LocalizedError, Equatable {
    case missingSelector, unknownAccount, ambiguousAccount, unsafeHome
    var errorDescription: String? {
        switch self {
        case .missingSelector: "Provide a managed account UUID or email."
        case .unknownAccount: "No matching managed Codex account."
        case .ambiguousAccount: "Several managed accounts share that email. Use an exact UUID."
        case .unsafeHome: "Managed account home is outside the managed home directory."
        }
    }
}

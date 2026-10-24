import AgentBarBridge
import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func grokAccountsCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "grok-accounts",
            abstract: "Manage isolated Grok sign-in homes",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "list",
                    abstract: "List managed Grok accounts",
                    discussion: nil,
                    signature: CommandSignature.describe(ConfigOptions()).flattened()),
                CommandDescriptor(
                    name: "add",
                    abstract: "Sign in to a new isolated Grok home",
                    discussion: nil,
                    signature: CommandSignature.describe(GrokAccountAddOptions()).flattened()),
                CommandDescriptor(
                    name: "remove",
                    abstract: "Remove a managed Grok account and its home",
                    discussion: nil,
                    signature: CommandSignature.describe(GrokAccountRemoveOptions()).flattened()),
            ],
            defaultSubcommandName: "list")
    }

    static func runGrokAccounts(path: [String], values: ParsedValues) async {
        let output = CLIOutputPreferences.from(values: values)
        do {
            let request = try GrokAccountsCommandRequest(path: path, values: values)
            let paths = try AgentBarStatePaths.production()
            let homes = AgentBarHomes(
                baseEnvironment: ProcessInfo.processInfo.environment,
                userHome: FileManager.default.homeDirectoryForCurrentUser)
            let executable = request.command == "add"
                ? try GrokAccountsCommandRuntime.resolveExecutable(
                    override: request.grokPath, environment: homes.baseEnvironment)
                : nil
            let runtime = GrokAccountsCommandRuntime(paths: paths, homes: homes, executable: executable)
            try await print(self.grokAccountsOutput(request: request, runtime: runtime, output: output))
        } catch let error as GrokAccountsCommandError {
            Self.exit(
                code: error == .invalidArguments ? .usage : .failure,
                message: error.localizedDescription,
                output: output,
                kind: error == .invalidArguments ? .args : .runtime)
        } catch {
            Self.exit(
                code: .unavailable,
                message: "Agent Bar could not update managed Grok accounts.",
                output: output,
                kind: .runtime)
        }
    }

    static func grokAccountsOutput(
        request: GrokAccountsCommandRequest,
        runtime: GrokAccountsCommandRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        let rows: [GrokAccountListRow]
        switch request.command {
        case "list": rows = try runtime.list()
        case "add": rows = try await [runtime.add()]
        case "remove": rows = try [runtime.remove(selector: request.selector ?? "")]
        default: throw GrokAccountsCommandError.invalidArguments
        }
        if output.format == .json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = output.pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
            guard let json = try String(bytes: encoder.encode(rows), encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return json
        }
        return rows.map { "\($0.id) \($0.email)" }.joined(separator: "\n")
    }
}

struct GrokAccountAddOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("grok-path"), help: "Absolute path to the Grok executable") var grokPath: String?
}

struct GrokAccountRemoveOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Argument(help: "Exact managed account UUID or unambiguous email") var account: String = ""
}

struct GrokAccountsCommandRequest {
    let command: String
    let selector: String?
    let grokPath: String?

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path.first == "grok-accounts",
              ["list", "add", "remove"].contains(path[1]),
              values.options["format"]?.last.map({ ["text", "json"].contains($0) }) ?? true
        else { throw GrokAccountsCommandError.invalidArguments }
        self.command = path[1]
        self.selector = values.positional.first
        self.grokPath = values.options["grokPath"]?.last
        guard (self.command == "remove" && values.positional.count == 1)
            || (self.command != "remove" && values.positional.isEmpty)
        else { throw GrokAccountsCommandError.invalidArguments }
    }
}

struct GrokAccountListRow: Codable, Equatable, Sendable {
    let id: String
    let email: String
    let userID: String?

    init(_ account: ManagedGrokAccount) {
        self.id = account.id.uuidString
        self.email = account.email
        self.userID = account.userID
    }
}

enum GrokAccountsCommandError: Error, LocalizedError, Equatable {
    case invalidArguments, executableUnavailable, loginFailed, missingOwner, duplicateOwner
    case unknownAccount, ambiguousAccount, unsafeHome, systemHomeChanged

    var errorDescription: String? {
        switch self {
        case .invalidArguments: "Use agentbar grok-accounts list, add [--grok-path PATH], or remove ACCOUNT."
        case .executableUnavailable: "Agent Bar could not find an executable Grok CLI. Use --grok-path."
        case .loginFailed: "Grok sign-in failed; Agent Bar did not add an account."
        case .missingOwner: "Grok sign-in did not produce an auth.json with a user ID and email."
        case .duplicateOwner: "That Grok user is already a managed Agent Bar account."
        case .unknownAccount: "No matching managed Grok account."
        case .ambiguousAccount: "Several managed Grok accounts share that email. Use an exact UUID."
        case .unsafeHome: "Agent Bar refused a home outside its managed Grok directory or an unsafe path."
        case .systemHomeChanged: "Grok sign-in changed the system home; Agent Bar did not add an account."
        }
    }
}

import AgentBarKit
import Commander

struct TokensOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("name"), help: "Token name") var name: String?
    @Option(name: .long("scope"), help: "read, register or switch; repeat or separate with commas") var scope: String?
    @Option(name: .long("expires-in-days"), help: "Expire after this many days") var expiresInDays: String?
}

enum TokensCommandError: Error {
    case invalidArguments
    case unknownToken
}

struct TokensCommandRequest: Sendable {
    let command: String
    let name: String?
    let scopes: Set<APIScope>
    let expiresInDays: Int?

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path.first == "tokens",
              ["create", "list", "revoke"].contains(path[1]), values.positional.isEmpty
        else { throw TokensCommandError.invalidArguments }
        self.command = path[1]
        try Self.validateOptions(command: self.command, values: values)
        self.name = values.options["name"]?.first
        if self.command != "list" {
            guard let name = self.name, APITokenDocument.isValidName(name),
                  !["env", "token-file"].contains(name)
            else { throw TokensCommandError.invalidArguments }
        }
        self.scopes = try Self.scopes(values.options["scope"] ?? [])
        self.expiresInDays = try Self.expiry(values.options["expiresInDays"]?.first)
    }

    private static func validateOptions(command: String, values: ParsedValues) throws {
        let commonOptions: Set = ["format", "logLevel"]
        let commonFlags: Set = ["jsonShortcut", "json", "jsonOnly", "pretty", "verbose", "jsonOutput"]
        let operationOptions: Set<String> = switch command {
        case "create": ["name", "scope", "expiresInDays"]
        case "revoke": ["name"]
        default: []
        }
        guard Set(values.options.keys).isSubset(of: commonOptions.union(operationOptions)),
              Set(values.flags).isSubset(of: commonFlags),
              values.options.allSatisfy({ $0.key == "scope" || $0.value.count == 1 })
        else { throw TokensCommandError.invalidArguments }
        if let format = values.options["format"]?.first, OutputFormat(argument: format) == nil {
            throw TokensCommandError.invalidArguments
        }
    }

    private static func scopes(_ rawValues: [String]) throws -> Set<APIScope> {
        guard rawValues.count <= 16 else { throw TokensCommandError.invalidArguments }
        var scopes: Set<APIScope> = [.read]
        for raw in rawValues {
            guard raw.utf8.count <= 64 else { throw TokensCommandError.invalidArguments }
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                guard let scope = APITokenScopeAlias.resolve(String(part)) else {
                    throw TokensCommandError.invalidArguments
                }
                scopes.insert(scope)
            }
        }
        return scopes
    }

    private static func expiry(_ raw: String?) throws -> Int? {
        guard let raw else { return nil }
        guard !raw.isEmpty, raw.utf8.count <= 5, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let days = Int(raw), (1...36500).contains(days)
        else { throw TokensCommandError.invalidArguments }
        return days
    }
}

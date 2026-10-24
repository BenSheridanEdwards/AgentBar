import AgentBarBridge
import AgentBarKit
import Commander
import Foundation

struct TokensCommandOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

extension CodexBarCLI {
    static func tokensCommandDescriptor() -> CommandDescriptor {
        let signature = CommandSignature.describe(TokensOptions()).flattened()
        return CommandDescriptor(
            name: "tokens",
            abstract: "Create, list or revoke scoped Agent Bar API tokens",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "create",
                    abstract: "Create a token and print it once",
                    discussion: nil,
                    signature: signature),
                CommandDescriptor(
                    name: "list", abstract: "List token metadata", discussion: nil, signature: signature),
                CommandDescriptor(
                    name: "revoke", abstract: "Revoke a named token", discussion: nil, signature: signature),
            ],
            defaultSubcommandName: "list")
    }

    static func runTokens(path: [String], values: ParsedValues) async {
        let result = await self.tokensOutput(path: path, values: values, clock: SystemClock()) {
            try FileAPITokenStore(paths: AgentBarStatePaths.production(), hasher: SwiftCryptoTokenHasher())
        }
        self.emitTokensOutput(result)
    }

    static func emitTokensOutput(_ result: TokensCommandOutput) {
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { self.writeStderr(result.stderr + "\n") }
        if result.exitCode != 0 { self.platformExit(result.exitCode) }
    }

    static func tokensOutput(
        path: [String],
        values: ParsedValues,
        clock: any AgentBarClock,
        makeStore: () throws -> FileAPITokenStore) async -> TokensCommandOutput
    {
        let output = CLIOutputPreferences.from(values: values)
        do {
            // Validate before resolving any production paths or opening token state.
            let request = try TokensCommandRequest(path: path, values: values)
            let store = try makeStore()
            switch request.command {
            case "create":
                return try await self.createToken(request: request, store: store, clock: clock, output: output)
            case "list":
                let metadata = try store.loadRecords().sorted { $0.name < $1.name }.map {
                    TokenMetadata(record: $0, now: clock.now())
                }
                let text = metadata.isEmpty ? "No Agent Bar API tokens." : metadata.map(\.row).joined(separator: "\n")
                return try self.tokenOutput(TokenListDocument(tokens: metadata), text: text, output: output)
            case "revoke":
                guard let name = request.name else { throw TokensCommandError.invalidArguments }
                guard try await store.revoke(name: name) else { throw TokensCommandError.unknownToken }
                return try self.tokenOutput(
                    TokenRevocationDocument(name: name), text: "Revoked Agent Bar API token.", output: output)
            default:
                throw TokensCommandError.invalidArguments
            }
        } catch {
            return self.tokensError(error, output: output)
        }
    }

    private static func createToken(
        request: TokensCommandRequest,
        store: FileAPITokenStore,
        clock: any AgentBarClock,
        output: CLIOutputPreferences) async throws -> TokensCommandOutput
    {
        guard let name = request.name else { throw TokensCommandError.invalidArguments }
        let now = clock.now()
        let created = try await store.create(
            name: name,
            scopes: request.scopes,
            expiresAt: request.expiresInDays.map { now.addingTimeInterval(TimeInterval($0) * 86400) },
            now: now)
        let stdout: String
        if output.usesJSONOutput {
            let data = try AgentBarJSON.encodeRedacted(TokenCreationDocument(record: created.record))
            guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw FileAPITokenStoreError.unavailable
            }
            // The one-time creation output is the sole exception: redact metadata before adding the new secret.
            object["token"] = created.rawToken
            var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
            if output.pretty { options.insert(.prettyPrinted) }
            stdout = try self.tokenJSONString(JSONSerialization.data(withJSONObject: object, options: options))
        } else {
            stdout = created.rawToken
        }
        return TokensCommandOutput(
            stdout: stdout,
            stderr: "Save this Agent Bar token now; it will not be shown again.",
            exitCode: 0)
    }

    private static func tokenOutput(
        _ document: some Encodable,
        text: String,
        output: CLIOutputPreferences) throws -> TokensCommandOutput
    {
        let stdout = try output.usesJSONOutput
            ? self.tokenJSONString(AgentBarJSON.encodeRedacted(document, pretty: output.pretty))
            : text
        return TokensCommandOutput(stdout: stdout, stderr: "", exitCode: 0)
    }

    private static func tokenJSONString(_ data: Data) throws(FileAPITokenStoreError) -> String {
        guard let json = String(bytes: data, encoding: .utf8) else { throw .unavailable }
        return json
    }

    static func tokensError(_ error: any Error, output: CLIOutputPreferences) -> TokensCommandOutput {
        let code: Int32
        let dto: ErrorDTO
        switch error {
        case TokensCommandError.invalidArguments, FileAPITokenStoreError.invalidRequest:
            code = 64
            dto = ErrorDTO(
                error: "invalid-request",
                detail: "Invalid Agent Bar token arguments. See agentbar tokens --help.")
        case TokensCommandError.unknownToken:
            code = 1
            dto = ErrorDTO(error: "unknown-token", detail: "No Agent Bar token has that name.")
        case FileAPITokenStoreError.tokenExists:
            code = 1
            dto = ErrorDTO(error: "token-exists", detail: "An Agent Bar token with that name already exists.")
        case FileAPITokenStoreError.busy:
            code = 75
            dto = ErrorDTO(error: "store-busy", detail: "Agent Bar token data is busy; retry shortly.")
        case FileAPITokenStoreError.full:
            code = 75
            dto = ErrorDTO(error: "token-limit", detail: "Agent Bar token limit reached; revoke an unused token.")
        default:
            code = 69
            dto = ErrorDTO(error: "store-unavailable", detail: "Agent Bar token data is unavailable.")
        }
        if output.usesJSONOutput,
           let data = try? AgentBarJSON.encodeRedacted(dto, pretty: output.pretty),
           let json = try? self.tokenJSONString(data)
        {
            return TokensCommandOutput(stdout: json, stderr: "", exitCode: code)
        }
        return TokensCommandOutput(stdout: "", stderr: dto.detail ?? dto.error, exitCode: code)
    }

    static func tokensParserError(output: CLIOutputPreferences) -> TokensCommandOutput {
        // Commander errors may include argv values. Report the same safe envelope as semantic argument errors.
        self.tokensError(TokensCommandError.invalidArguments, output: output)
    }
}

private struct TokenCreationDocument: Encodable {
    let record: APITokenRecord

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: TokenMetadata.Key.self)
        try container.encode(AgentBarKit.schemaVersion, forKey: .schemaVersion)
        try TokenMetadata.encode(self.record, into: &container)
    }
}

private struct TokenListDocument: Encodable {
    let schemaVersion = AgentBarKit.schemaVersion
    let tokens: [TokenMetadata]
}

private struct TokenRevocationDocument: Encodable {
    let schemaVersion = AgentBarKit.schemaVersion
    let name: String
    let revoked = true
}

private struct TokenMetadata: Encodable {
    enum Key: String, CodingKey {
        case schemaVersion, name, scopes, createdAt, expiresAt, expired
    }

    let record: APITokenRecord
    let now: Date
    var expired: Bool {
        self.record.expiresAt.map { $0 <= self.now } ?? false
    }

    var row: String {
        let scopes = self.record.scopes.sorted().map(\.rawValue).joined(separator: ",")
        let expiry = self.record.expiresAt?.ISO8601Format() ?? "never"
        return "\(AgentBarRedaction.scrub(self.record.name)) \(scopes) expires \(expiry)"
            + (self.expired ? " [expired]" : "")
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try Self.encode(self.record, into: &container)
        try container.encode(self.expired, forKey: .expired)
    }

    static func encode(_ record: APITokenRecord, into container: inout KeyedEncodingContainer<Key>) throws {
        try container.encode(record.name, forKey: .name)
        try container.encode(record.scopes.sorted(), forKey: .scopes)
        try container.encode(record.createdAt, forKey: .createdAt)
        if let expiresAt = record.expiresAt {
            try container.encode(expiresAt, forKey: .expiresAt)
        } else {
            try container.encodeNil(forKey: .expiresAt)
        }
    }
}

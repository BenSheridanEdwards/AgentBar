import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func runAccountManagement(path: [String], values: ParsedValues) async {
        if path.first == "leases" {
            await self.runLeases(path: path, values: values)
        } else {
            await self.runAccounts(path: path, values: values)
        }
    }

    static func accountsCommandDescriptor() -> CommandDescriptor {
        let read = CommandSignature.describe(AccountsReadOptions()).flattened()
        return CommandDescriptor(
            name: "accounts",
            abstract: "Inspect Agent Bar accounts, policy and recommendations",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(name: "list", abstract: "List account identities", discussion: nil, signature: read),
                CommandDescriptor(
                    name: "status",
                    abstract: "Show account usage and policy",
                    discussion: nil,
                    signature: read),
                CommandDescriptor(name: "chain", abstract: "Show fallback chains", discussion: nil, signature: read),
                CommandDescriptor(
                    name: "recommend",
                    abstract: "Recommend the next account",
                    discussion: nil,
                    signature: read),
                CommandDescriptor(
                    name: "map",
                    abstract: "Preview or apply an account mapping",
                    discussion: nil,
                    signature: CommandSignature.describe(AccountsMapOptions()).flattened()),
                CommandDescriptor(
                    name: "switch",
                    abstract: "Plan or apply an Agent Bar account switch",
                    discussion: nil,
                    signature: CommandSignature.describe(AccountsSwitchOptions()).flattened()),
            ],
            defaultSubcommandName: "list")
    }

    static func runAccounts(path: [String], values: ParsedValues) async {
        if path == ["accounts", "switch"] {
            await self.runAccountsSwitch(path: path, values: values)
            return
        }
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        let output = CLIOutputPreferences.from(values: values)
        do {
            let request = try AccountsCommandRequest(path: path, values: values)
            let runtime = try AgentBarCLIRuntime.production(cached: request.cached || request.command == "map")
            try await print(self.accountsOutput(request: request, runtime: runtime, output: output))
        } catch let error as AccountsCommandError {
            Self.exit(code: .usage, message: error.localizedDescription, output: output, kind: .args)
        } catch let error as AgentBarServiceError {
            Self.exit(code: .unavailable, message: error.dto.detail, output: output, kind: .runtime)
        } catch {
            Self.exit(
                code: .unavailable,
                message: "Agent Bar account data is unavailable.",
                output: output,
                kind: .runtime)
        }
    }

    /// Returns the same wire documents as the shared service; no CLI-specific JSON envelope.
    static func accountsOutput(
        request: AccountsCommandRequest,
        runtime: AgentBarCLIRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        switch request.command {
        case "list":
            let document = try await runtime.service.accounts(provider: request.provider)
            return try self.accountOutput(document, output: output) {
                document.accounts.map {
                    "\($0.isActive ? "*" : " ") \($0.accountKey?.rawValue ?? "unmapped") "
                        + "\($0.accountId) \($0.label) [\($0.credentialState.rawValue)]"
                }.joined(separator: "\n")
            }
        case "status":
            let document = try await runtime.service.usage(
                role: request.role, agentID: request.agentID, provider: request.provider)
            return try self.accountOutput(document, output: output) {
                let rows = document.accounts.map {
                    let remaining = $0.remainingPercentBinding.map { "\($0)%" } ?? "unknown"
                    return "\($0.accountKey?.rawValue ?? $0.accountId): \(remaining) remaining; "
                        + ($0.allowedNow ? "allowed" : $0.reason?.rawValue ?? "unavailable")
                }
                return (rows + (document.warnings ?? []).map { "Warning: \($0.rawValue)" }).joined(separator: "\n")
            }
        case "chain":
            let document = try await runtime.service.chain(role: request.role)
            return try self.accountOutput(document, output: output) {
                if let chain = document
                    .fallbackChain { return chain.map(\.accountKey.rawValue).joined(separator: " → ") }
                return AgentRole.allCases.map { role in
                    "\(role.rawValue): " + (document.fallbackChains?[role] ?? [])
                        .map(\.accountKey.rawValue).joined(separator: " → ")
                }.joined(separator: "\n")
            }
        case "recommend":
            let document = try await runtime.service.recommend(
                role: request.role, agentID: request.agentID, current: request.current, impliedHeartbeat: true)
            for warning in document.warnings {
                self.writeStderr("Agent Bar warning: \(warning.rawValue)\n")
            }
            return try self.accountOutput(document, output: output) {
                let next = document.recommendedNext
                return "\(next.action.rawValue): \(next.accountKey?.rawValue ?? "none") (\(next.urgency.rawValue))"
            }
        case "map":
            let mapping = try request.mapping(in: runtime.configFile)
            if request.apply { try request.apply(mapping, to: runtime.configFile) }
            return try self.accountOutput(mapping, output: output) {
                "\(request.apply ? "Mapped" : "Would map") \(mapping.accountKey.rawValue) to \(mapping.ref.accountId)"
            }
        default:
            throw AccountsCommandError.invalidArguments
        }
    }

    private static func accountOutput(
        _ document: some Encodable,
        output: CLIOutputPreferences,
        text: () -> String) throws -> String
    {
        guard output.format == .json else { return text() }
        let encoder = AgentBarJSON.encoder()
        if output.pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        guard let json = try String(bytes: encoder.encode(document), encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return json
    }
}

struct AccountsReadOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("role"), help: "planner | reviewer | executor | subagent") var role: String?
    @Option(name: .long("agent"), help: "Registered agent ID") var agent: String?
    @Option(name: .long("current"), help: "Current account key for recommend") var current: String?
    @Option(name: .long("provider"), help: "Filter list/status by provider") var provider: String?
    @Flag(name: .long("cached"), help: "Use saved snapshots only; never fetch live usage") var cached: Bool = false
}

struct AccountsMapOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("key"), help: "Shared account key") var key: String?
    @Option(name: .long("account"), help: "Machine-local account ID from accounts list") var account: String?
    @Option(name: .long("label"), help: "Account alias") var label: String?
    @Flag(name: .long("apply"), help: "Save the mapping; otherwise preview only") var apply: Bool = false
}

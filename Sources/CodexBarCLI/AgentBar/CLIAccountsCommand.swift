import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation

struct AccountManagementErrorOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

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
                    name: "annotate",
                    abstract: "Preview or apply account status, expiry and a private note.",
                    discussion: nil,
                    signature: CommandSignature.describe(AccountsAnnotateOptions()).flattened()),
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
        if path == ["accounts", "annotate"] {
            await self.runAccountsAnnotate(path: path, values: values)
            return
        }
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        let output = CLIOutputPreferences.from(values: values)
        do {
            let request = try AccountsCommandRequest(path: path, values: values)
            let runtime = try AgentBarCLIRuntime.production(
                cached: request.cached || request.command == "map",
                probeClaudeTokens: request.permitsClaudeTokenProbe)
            try await print(self.accountsOutput(request: request, runtime: runtime, output: output))
        } catch let error as AccountsCommandError {
            Self.exitAccountManagement(code: .usage, message: error.localizedDescription, output: output, kind: .args)
        } catch let error as AgentBarServiceError {
            Self.exitAccountManagement(code: .unavailable, message: error.dto.detail, output: output, kind: .runtime)
        } catch {
            Self.exitAccountManagement(
                code: .unavailable,
                message: "Agent Bar account data is unavailable.",
                output: output,
                kind: .runtime)
        }
    }

    /// Keeps the established CLI error envelope while applying the shared account-management JSON policy.
    static func accountManagementError(
        code: ExitCode,
        message: String?,
        output: CLIOutputPreferences,
        kind: CLIErrorKind = .runtime) -> AccountManagementErrorOutput
    {
        guard self.shouldPrintExitError(code: code, message: message), let message else {
            return AccountManagementErrorOutput(stdout: "", stderr: "", exitCode: code.rawValue)
        }
        guard output.usesJSONOutput else {
            return AccountManagementErrorOutput(stdout: "", stderr: message, exitCode: code.rawValue)
        }
        let payload = self.makeCLIErrorProviderPayload(message: message, code: code, kind: kind)
        let data = try? AgentBarJSON.encodeRedacted([payload], pretty: output.pretty)
        return AccountManagementErrorOutput(
            stdout: data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "",
            stderr: "",
            exitCode: code.rawValue)
    }

    static func exitAccountManagement(
        code: ExitCode,
        message: String?,
        output: CLIOutputPreferences,
        kind: CLIErrorKind = .runtime) -> Never
    {
        let result = self.accountManagementError(code: code, message: message, output: output, kind: kind)
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { self.writeStderr(result.stderr + "\n") }
        self.platformExit(result.exitCode)
    }

    private static func chainLine(_ entries: [ChainEntry]) -> String {
        entries.map { entry in
            let key = entry.accountKey.rawValue
            guard entry.allowedNow else {
                return "\(key) (skipped: \(entry.reason?.rawValue ?? "unavailable"))"
            }
            return key
        }.joined(separator: " → ")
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
                document.accounts.map { account in
                    let base: String
                    if let state = account.localLoginState {
                        let headroom = account.windows?.values.compactMap(\.remainingPercent).min()
                            .map { " · \($0)% remaining" } ?? ""
                        base = "\(account.isActive ? "*" : " ") \(account.label): " + self.nativeAccountStatusText(
                            state: state,
                            measuredAt: account.measuredAt,
                            retryAt: account.usageRetryAt,
                            now: runtime.clock.now()) + headroom
                    } else {
                        base = "\(account.isActive ? "*" : " ") \(account.accountKey?.rawValue ?? "unmapped") "
                            + "\(account.accountId) \(account.label) [\(account.credentialState.rawValue)]"
                    }
                    let credits = account.creditBalance.map {
                        "; credits: " + $0.formatted(.number.precision(.fractionLength(2)))
                    } ?? ""
                    return base + credits + self.annotationSuffix(
                        status: account.status, expiresAt: account.expiresAt, note: account.note, separator: " — ")
                }.joined(separator: "\n")
            }
        case "status":
            let document = try await runtime.service.usage(
                role: request.role, agentID: request.agentID, provider: request.provider)
            return try self.accountOutput(document, output: output) {
                let rows = document.accounts.map { account in
                    let remaining = account.remainingPercentBinding.map { "\($0)%" } ?? "unknown"
                    let decision = account.allowedNow ? "allowed" : account.reason?.rawValue ?? "unavailable"
                    let base: String = if let state = account.localLoginState {
                        account.label + ": " + self.nativeAccountStatusText(
                            state: state,
                            measuredAt: account.measuredAt,
                            retryAt: account.usageRetryAt,
                            now: runtime.clock.now()) + "; \(remaining) remaining; " + decision
                    } else {
                        "\(account.accountKey?.rawValue ?? account.accountId): \(remaining) remaining; " + decision
                    }
                    let credits = account.creditBalance.map {
                        "; credits: " + $0.formatted(.number.precision(.fractionLength(2)))
                    } ?? ""
                    return base + credits + self.annotationSuffix(
                        status: account.status, expiresAt: account.expiresAt, note: account.note, separator: "; ")
                }
                return (rows + (document.warnings ?? []).map { "Warning: \($0.rawValue)" }).joined(separator: "\n")
            }
        case "chain":
            let document = try await runtime.service.chain(role: request.role)
            return try self.accountOutput(document, output: output) {
                if let chain = document.fallbackChain { return self.chainLine(chain) }
                return AgentRole.allCases.map { role in
                    "\(role.rawValue): " + self.chainLine(document.fallbackChains?[role] ?? [])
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
            return try self.accountOutput(self.sharedMapping(mapping), output: output) {
                "\(request.apply ? "Mapped" : "Would map") \(mapping.accountKey.rawValue) to \(mapping.ref.accountId)"
            }
        default:
            throw AccountsCommandError.invalidArguments
        }
    }

    static func accountOutput(
        _ document: some Encodable,
        output: CLIOutputPreferences,
        text: () -> String) throws -> String
    {
        guard output.format == .json else { return text() }
        let data = try AgentBarJSON.encodeRedacted(document, pretty: output.pretty)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return json
    }

    private static func annotationSuffix(
        status: AccountStatus?,
        expiresAt: AccountExpiry?,
        note: String?,
        separator: String) -> String
    {
        guard let clause = AccountAnnotationText.clause(status: status, expiresAt: expiresAt, note: note) else {
            return ""
        }
        return separator + clause
    }

    /// Map JSON is shared output. A private note is reported only as its redacted placeholder.
    private static func sharedMapping(_ mapping: AccountMapping) -> AccountMapping {
        guard mapping.note != nil else { return mapping }
        var copy = mapping
        copy.note = AccountAnnotationSnapshot.redactedNote
        return copy
    }
}

struct AccountsReadOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("role"), help: "plan | build | review | verify | experiment | subagent") var role: String?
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

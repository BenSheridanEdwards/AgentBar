import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation

extension CodexBarCLI {
    static func t3CommandDescriptor() -> CommandDescriptor {
        let signature = CommandSignature.describe(T3MapOptions()).flattened()
        let map = CommandDescriptor(name: "map", abstract: "Map instances", discussion: nil, signature: signature)
        let check = CommandSignature.describe(T3VerifyOptions()).flattened()
        let verify = CommandDescriptor(name: "verify", abstract: "Read-only verify", discussion: nil, signature: check)
        return CommandDescriptor(
            name: "t3",
            abstract: "Map T3 instances",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [map, verify],
            defaultSubcommandName: "map")
    }

    static func runT3(path: [String], values: ParsedValues) {
        let output = CLIOutputPreferences.from(values: values)
        do {
            if path == ["t3", "verify"] {
                let thread = try T3VerifyOptions.requestedThread(values)
                print(self.t3VerifyOutput(thread: thread, environment: try? .production(), output: output))
                return
            }
            let request = try T3CommandRequest(path: path, values: values)
            let file = AgentBarConfigFile(url: CodexBarConfigStore.defaultURL())
            try print(self.t3Output(request: request, configFile: file, output: output))
        } catch let error as T3CommandError {
            self.exitAccountManagement(code: .usage, message: error.localizedDescription, output: output, kind: .args)
        } catch {
            let message = error is AccountConfigEditError ? "t3Instances is not an object; fix config.json"
                : "Agent Bar config is unavailable."
            self.exitAccountManagement(code: .unavailable, message: message, output: output)
        }
    }

    static func t3Output(
        request: T3CommandRequest,
        configFile: AgentBarConfigFile,
        output: CLIOutputPreferences) throws -> String
    {
        if let id = request.id {
            if case let .account(key) = request.target,
               try !configFile.load().config.accounts.contains(where: { $0.accountKey == key })
            { throw T3CommandError.unknownAccount }
            let change = try request.apply ? configFile.applyT3Instance(id: id, target: request.target)
                : configFile.previewT3Instance(id: id, target: request.target)
            return try self.accountOutput(change, output: output) {
                let name = AgentBarRedaction.scrub(id.rawValue)
                guard change.changed else { return "\(name) unchanged" }
                let verb = request.target == nil ? (request.apply ? "Removed" : "Would remove")
                    : (request.apply ? "Mapped" : "Would map")
                return "\(verb) \(name)" + (change.after.map { " → " + self.t3TargetText($0) } ?? "")
            }
        }
        let (map, issues) = try configFile.t3Instances()
        return try self.accountOutput(T3MapDocument(instances: map.rows, issues: issues), output: output) {
            let lines = map.rows.map { AgentBarRedaction.scrub($0.instanceId) + " → " + self.t3TargetText($0) }
            let warnings = issues.map { "warning: " + AgentBarRedaction.scrub($0.path + " " + $0.detail) }
            return ((lines.isEmpty ? ["No T3 instances mapped."] : lines) + warnings).joined(separator: "\n")
        }
    }

    static func t3VerifyOutput(
        thread: String,
        environment: T3VerifyEnvironment?,
        output: CLIOutputPreferences) -> String
    {
        let document = environment.map { T3Verifier.verify(thread: thread, environment: $0) }
            ?? T3VerifyDocument(threadId: thread, runs: [], unavailable: "environment-unavailable")
        return (try? self.accountOutput(document, output: output) {
            if let reason = document.unavailable { return "UNVERIFIED (\(reason))" }
            return document.runs.map { row in
                let expected = "expected=\(row.expectedAccountKey?.rawValue ?? "-")"
                let seen = "seen=\(row.seenAccountKey?.rawValue ?? row.seenId ?? "-")"
                let ids = [row.runId, row.instanceId ?? "-", expected, seen].map(AgentBarRedaction.scrub)
                return "#\(row.ordinal) " + ids.joined(separator: " ") + " \(row.verdict.rawValue)"
                    + (row.reason.map { " (\($0))" } ?? "")
            }.joined(separator: "\n")
        }) ?? (output.format == .json ? "{\"runs\":[],\"unavailable\":\"output-unavailable\"}"
            : "UNVERIFIED (output-unavailable)")
    }

    private static func t3TargetText(_ row: T3InstanceEntry) -> String {
        row.accountKey.map { AgentBarRedaction.scrub($0.rawValue) }
            ?? "follows \(row.followsLogin?.rawValue ?? "") login"
    }
}

struct T3MapOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("instance"), help: "T3 provider instance ID") var instance: String?
    @Option(name: .long("account"), help: "Agent Bar account key") var account: String?
    @Option(name: .long("follows-login"), help: "codex | claude machine login") var followsLogin: String?
    @Flag(name: .long("remove"), help: "Remove this instance mapping") var remove = false
    @Flag(name: .long("apply"), help: "Save; otherwise preview only") var apply = false
}

struct T3CommandRequest {
    let id: T3InstanceID?, target: T3InstanceTarget?, apply: Bool
    init(path: [String], values: ParsedValues) throws {
        guard path == ["t3", "map"], values.positional.isEmpty,
              values.options["format"]?.last.map({ OutputFormat(argument: $0) != nil }) ?? true
        else { throw T3CommandError.invalidArguments }
        self.apply = values.flags.contains("apply")
        let instance = values.options["instance"]?.last
        let account = values.options["account"]?.last, follows = values.options["followsLogin"]?.last
        let count = [account != nil, follows != nil, values.flags.contains("remove")].filter(\.self).count
        self.id = instance.flatMap(T3InstanceID.init(rawValue:))
        guard instance == nil ? (count == 0 && !self.apply) : (self.id != nil && count == 1)
        else { throw T3CommandError.invalidArguments }
        let key = account.flatMap(AccountKey.init(rawValue:))
        let provider = follows.flatMap(AccountProvider.init(rawValue:))
        let supported = provider.map { SwitchCapabilities.current.supports(.machine, for: $0) } ?? false
        guard account == nil || key != nil, follows == nil || supported else { throw T3CommandError.invalidArguments }
        self.target = key.map(T3InstanceTarget.account) ?? provider.map(T3InstanceTarget.followsLogin)
    }
}

private struct T3MapDocument: Encodable { let instances: [T3InstanceEntry]; let issues: [PolicyIssue] }
struct T3CommandError: Error, LocalizedError, Equatable {
    let errorDescription: String?
    static let invalidArguments = Self(errorDescription: "Invalid T3 arguments. See agentbar t3 --help.")
    static let unknownAccount = Self(errorDescription: "Unknown account key. See agentbar accounts list.")
}

struct T3VerifyOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("thread"), help: "T3 thread ID") var thread: String?

    static func requestedThread(_ values: ParsedValues) throws -> String {
        guard let thread = values.options["thread"]?.last,
              !thread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, values.positional.isEmpty,
              values.options["format"]?.last.map({ OutputFormat(argument: $0) != nil }) ?? true
        else { throw T3CommandError.invalidArguments }
        return thread
    }
}

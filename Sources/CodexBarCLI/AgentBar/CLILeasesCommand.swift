import AgentBarKit
import Commander
import Foundation

extension CodexBarCLI {
    static func leasesCommandDescriptor() -> CommandDescriptor {
        let signature = CommandSignature.describe(LeasesOptions()).flattened()
        return CommandDescriptor(
            name: "leases",
            abstract: "Inspect, renew or release Agent Bar account leases",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(name: "list", abstract: "List live leases", discussion: nil, signature: signature),
                CommandDescriptor(
                    name: "renew",
                    abstract: "Renew an agent lease",
                    discussion: nil,
                    signature: signature),
                CommandDescriptor(
                    name: "release", abstract: "Release an agent lease", discussion: nil, signature: signature),
            ],
            defaultSubcommandName: "list")
    }

    static func leasesHelp(version: String) -> String {
        """
        Agent Bar \(version)
        Usage: agentbar leases <list|renew|release> [--agent <id>] [--account <key>] [--json]

        list       Show live leases, optionally filtered by agent or account.
        renew      Renew this machine's lease for --agent; --account restricts the renewal.
        release    Release this machine's lease for --agent; --account restricts the release.

        Options: --format text|json, --json, --json-only, --pretty
        """
    }

    static func runLeases(path: [String], values: ParsedValues) async {
        let output = CLIOutputPreferences.from(values: values)
        do {
            let request = try LeasesCommandRequest(path: path, values: values)
            let runtime = try AgentBarCLIRuntime.production(cached: true)
            try await print(self.leasesOutput(request: request, runtime: runtime, output: output))
        } catch let error as LeasesCommandError {
            Self.exitAccountManagement(
                code: error.exitCode, message: error.localizedDescription, output: output, kind: .args)
        } catch let refusal as SwitchRefusal {
            Self.exitAccountManagement(
                code: ExitCode(Int(refusal.code.exitCode)),
                message: "\(refusal.code.rawValue): \(refusal.detail)",
                output: output)
        } catch {
            Self.exitAccountManagement(
                code: .unavailable,
                message: "Agent Bar lease data is unavailable.",
                output: output)
        }
    }

    static func leasesOutput(
        request: LeasesCommandRequest,
        runtime: AgentBarCLIRuntime,
        output: CLIOutputPreferences) async throws -> String
    {
        switch request.command {
        case "list":
            let document = try await runtime.service.leases(agentID: request.agentID, accountKey: request.account)
            return try self.leaseOutput(
                document,
                output: output,
                text: self.leaseRows(document.leases))
        case "renew":
            let lease = try await request.renew(in: runtime)
            guard let lease else { throw LeasesCommandError.noLease }
            return try self.leaseOutput(lease, output: output, text: self.leaseRows([lease]))
        case "release":
            let document = try await request.release(in: runtime)
            return try self.leaseOutput(
                document, output: output, text: "Released \(document.removed?.count ?? 0) Agent Bar lease(s).")
        default:
            throw LeasesCommandError.invalidArguments
        }
    }

    private static func leaseOutput(
        _ document: some Encodable, output: CLIOutputPreferences, text: String) throws -> String
    {
        guard output.format == .json else { return text }
        let data = try AgentBarJSON.encodeRedacted(document, pretty: output.pretty)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return json
    }

    private static func leaseRows(_ leases: [Lease]) -> String {
        leases.map {
            "\($0.leaseId.rawValue) \($0.accountKey.rawValue) \($0.machine.rawValue)/\($0.agentId.rawValue) "
                + "\($0.scope.rawValue) expires \($0.expiresAt.ISO8601Format())"
        }.joined(separator: "\n")
    }
}

struct LeasesOptions: CommanderParsable {
    @OptionGroup var common: CLICommonOptions
    @Option(name: .long("agent"), help: "Agent ID; required for renew and release") var agent: String?
    @Option(name: .long("account"), help: "Restrict to an account key") var account: String?
}

enum LeasesCommandError: Error, LocalizedError, Equatable {
    case invalidArguments
    case noLease

    var exitCode: ExitCode {
        self == .invalidArguments ? .usage : .failure
    }

    var errorDescription: String? {
        switch self {
        case .invalidArguments: "Invalid Agent Bar leases arguments. See agentbar leases --help."
        case .noLease: "No matching live Agent Bar lease exists on this machine."
        }
    }
}

struct LeasesCommandRequest: Sendable {
    let command: String
    let agentID: AgentID?
    let account: AccountKey?

    init(path: [String], values: ParsedValues) throws {
        guard path.count == 2, path[0] == "leases", ["list", "renew", "release"].contains(path[1]),
              values.positional.isEmpty
        else { throw LeasesCommandError.invalidArguments }
        self.command = path[1]
        self.agentID = try Self.option("agent", values: values, parse: AgentID.init(rawValue:))
        self.account = try Self.option("account", values: values, parse: AccountKey.init(rawValue:))
        guard self.command == "list" || self.agentID != nil else { throw LeasesCommandError.invalidArguments }
        if let format = values.options["format"]?.last, OutputFormat(argument: format) == nil {
            throw LeasesCommandError.invalidArguments
        }
    }

    func matches(_ lease: Lease) -> Bool {
        (self.agentID == nil || lease.agentId == self.agentID)
            && (self.account == nil || lease.accountKey == self.account)
    }

    private static func option<T>(_ name: String, values: ParsedValues, parse: (String) -> T?) throws -> T? {
        guard let raw = values.options[name]?.last else { return nil }
        guard let value = parse(raw) else { throw LeasesCommandError.invalidArguments }
        return value
    }

    func renew(in runtime: AgentBarCLIRuntime) async throws(SwitchRefusal) -> Lease? {
        try await runtime.locks.withSwitchLock(
            timeout: .milliseconds(runtime.config.accountPolicy.switching.lockTimeoutMilliseconds))
        {
            () throws(SwitchRefusal) -> Lease? in
            let now = runtime.clock.now()
            return try await runtime.leases.mutate { stored throws(SwitchRefusal) in
                var leases = LeaseLedger.live(stored, now: now)
                let indices = leases.indices.filter {
                    leases[$0].machine == runtime.config.machine.id && self.matches(leases[$0])
                }
                guard indices.count <= 1 else {
                    throw SwitchRefusal(code: .leaseConflict, detail: "Agent Bar found conflicting agent leases")
                }
                guard let index = indices.first else { return (leases, nil) }
                leases[index].expiresAt = now.addingTimeInterval(
                    TimeInterval(runtime.config.accountPolicy.leases.ttlSeconds))
                return (leases, leases[index])
            }
        }
    }

    func release(in runtime: AgentBarCLIRuntime) async throws(SwitchRefusal) -> LeasesDocument {
        try await runtime.locks.withSwitchLock(
            timeout: .milliseconds(runtime.config.accountPolicy.switching.lockTimeoutMilliseconds))
        {
            () throws(SwitchRefusal) -> LeasesDocument in
            let now = runtime.clock.now()
            let (remaining, released) = try await runtime.leases.mutate { stored throws(SwitchRefusal) in
                let leases = LeaseLedger.live(stored, now: now)
                let released = leases.filter { $0.machine == runtime.config.machine.id && self.matches($0) }
                let remaining = leases.filter { $0.machine != runtime.config.machine.id || !self.matches($0) }
                return (remaining, (remaining, released))
            }
            if runtime.config.accountPolicy.audit.enabled {
                for lease in released {
                    guard let provider = runtime.config.accounts.first(where: {
                        $0.accountKey == lease.accountKey
                    })?.provider else { continue }
                    await runtime.audit.append(SwitchAuditRecord(
                        ts: now,
                        machine: runtime.config.machine.id,
                        actor: SwitchAuditActor(kind: .cli, agentId: self.agentID),
                        surface: .cli,
                        action: .leaseRelease,
                        scope: lease.scope,
                        scopeSource: .request,
                        applied: true,
                        provider: provider,
                        from: lease.accountKey,
                        lease: lease.leaseId,
                        result: .ok))
                }
            }
            return LeasesDocument(
                machine: runtime.config.machine.id, leases: remaining, removed: released.map(\.leaseId))
        }
    }
}

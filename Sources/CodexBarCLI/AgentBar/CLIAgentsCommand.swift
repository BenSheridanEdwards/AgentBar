import AgentBarKit
import Commander
import Foundation

struct AgentsCommandOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

extension CodexBarCLI {
    static func agentsCommandDescriptor() -> CommandDescriptor {
        let signature = CommandSignature.describe(AgentsOptions()).flattened()
        return CommandDescriptor(
            name: "agents",
            abstract: "Register, heartbeat, list or unregister Agent Bar agents",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "register", abstract: "Register an agent", discussion: nil, signature: signature),
                CommandDescriptor(
                    name: "heartbeat",
                    abstract: "Refresh an agent registration",
                    discussion: nil,
                    signature: signature),
                CommandDescriptor(
                    name: "list", abstract: "List registered agents", discussion: nil, signature: signature),
                CommandDescriptor(
                    name: "unregister",
                    abstract: "Unregister an agent and release its leases",
                    discussion: nil,
                    signature: signature),
            ],
            defaultSubcommandName: "list")
    }

    static func runAgents(path: [String], values: ParsedValues) async {
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        let result: AgentsCommandOutput
        do {
            // Reject conflicting flags before waiting for stdin or resolving production paths.
            let request = try AgentsCommandRequest(path: path, values: values)
            let stdin = try request.usesStdin ? self.readAgentStdin(from: .standardInput) : nil
            result = await self.agentsOutput(
                path: path,
                values: values,
                stdin: stdin,
                makeRuntime: AgentBarCLIRuntime.production(cached:))
        } catch {
            result = self.agentsError(error, output: .from(values: values))
        }
        self.emitAgentsOutput(result)
    }

    static func emitAgentsOutput(_ result: AgentsCommandOutput) {
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { self.writeStderr(result.stderr + "\n") }
        if result.exitCode != 0 { self.platformExit(result.exitCode) }
    }

    /// Shared production/test entry point: the factory receives the saved-usage default explicitly.
    static func agentsOutput(
        path: [String],
        values: ParsedValues,
        stdin: Data? = nil,
        makeRuntime: (Bool) throws -> AgentBarCLIRuntime) async -> AgentsCommandOutput
    {
        let output = CLIOutputPreferences.from(values: values)
        do {
            let request = try AgentsCommandRequest(path: path, values: values)
            if let stdin, stdin.count > AgentRegistryLimits.maxStdinRequestBytes {
                throw AgentBarServiceError.invalidRequest(field: "stdin", code: "too-large")
            }
            let runtime = try makeRuntime(request.cached)
            return await self.agentsOutput(request: request, runtime: runtime, output: output, stdin: stdin)
        } catch {
            return self.agentsError(error, output: output)
        }
    }

    static func agentsOutput(
        request: AgentsCommandRequest,
        runtime: AgentBarCLIRuntime,
        output: CLIOutputPreferences,
        stdin: Data? = nil) async -> AgentsCommandOutput
    {
        do {
            switch request.command {
            case "register":
                let document = try await runtime.service.register(request.registration(
                    config: runtime.config,
                    stdin: stdin))
                return try self.agentOutput(document, output: output, text: self.agentRow(document))
            case "heartbeat":
                let heartbeat = try request.heartbeat(config: runtime.config, stdin: stdin)
                let document = try await runtime.service.heartbeat(heartbeat)
                return try self.agentOutput(
                    document,
                    output: output,
                    text: "\(AgentRegistrationValidator.sanitize(heartbeat.agentId)) \(document.tier.rawValue) "
                        + "\(document.preferenceRank.map(String.init) ?? "-") "
                        + "expires \(document.expiresAt.ISO8601Format())",
                    warnings: document.warnings ?? [])
            case "list":
                let document = try await runtime.service.agents(includeStale: request.includeStale)
                return try self.agentOutput(
                    document, output: output, text: document.agents.map(self.agentRow).joined(separator: "\n"))
            case "unregister":
                let document = try await runtime.service.unregister(request.unregister())
                return try self.agentOutput(
                    document,
                    output: output,
                    text: "Unregistered \(document.agentId.rawValue); "
                        + "released \(document.releasedLeases.count) lease(s).")
            default:
                throw AgentBarServiceError.invalidRequest(field: "command", code: "unknown")
            }
        } catch {
            return self.agentsError(error, output: output)
        }
    }

    /// Read at most the request limit plus one sentinel byte, including for pipes with partial reads.
    static func readAgentStdin(from handle: FileHandle) throws -> Data {
        let limit = AgentRegistryLimits.maxStdinRequestBytes
        var data = Data()
        do {
            while data.count <= limit {
                guard let chunk = try handle.read(upToCount: min(4096, limit + 1 - data.count)),
                      !chunk.isEmpty else { return data }
                data.append(chunk)
            }
        } catch {
            throw AgentBarServiceError.invalidRequest(field: "stdin", code: "unreadable")
        }
        throw AgentBarServiceError.invalidRequest(field: "stdin", code: "too-large")
    }

    private static func agentRow(_ agent: AgentDTO) -> String {
        // Display text is already validated; Unicode separators also need flattening for terminal rows.
        let name = self.agentRowText(agent.name)
        let origin = self.agentRowText(agent.origin)
        return
            "\(agent.id.rawValue) \(agent.role.rawValue) \(agent.tier.rawValue) "
                + "\(agent.preferenceRank.map(String.init) ?? "-") \(agent.current?.accountKey?.rawValue ?? "-") "
                + "\(name) (\(origin))\(agent.stale ? " [stale]" : "")"
    }

    private static func agentRowText(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{2028}", with: " ").replacingOccurrences(of: "\u{2029}", with: " ")
    }

    private static func agentOutput(
        _ document: some Encodable,
        output: CLIOutputPreferences,
        text: String,
        warnings: [PolicyWarning] = []) throws -> AgentsCommandOutput
    {
        let stdout: String
        if output.usesJSONOutput {
            let encoder = AgentBarJSON.encoder()
            if output.pretty { encoder.outputFormatting.insert(.prettyPrinted) }
            guard let json = try String(bytes: encoder.encode(document), encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            stdout = json
        } else {
            stdout = text
        }
        return AgentsCommandOutput(
            stdout: stdout,
            stderr: warnings.map { "Agent Bar warning: \($0.rawValue)" }.joined(separator: "\n"),
            exitCode: 0)
    }

    static func agentsError(_ error: any Error, output: CLIOutputPreferences) -> AgentsCommandOutput {
        let code: Int32
        let dto: ErrorDTO
        if let error = error as? AgentBarServiceError {
            dto = error.dto
            switch error {
            case .invalidRequest: code = 64
            case .unknownAgent: code = 1
            case .registryBusy, .registryFull: code = 75
            case .registryUnavailable, .usageUnavailable: code = 69
            }
        } else {
            code = 69
            dto = ErrorDTO(error: "unavailable", detail: "Agent Bar agent data is unavailable.")
        }
        if output.usesJSONOutput {
            let encoder = AgentBarJSON.encoder()
            if output.pretty { encoder.outputFormatting.insert(.prettyPrinted) }
            if let data = try? encoder.encode(dto), let json = String(bytes: data, encoding: .utf8) {
                return AgentsCommandOutput(stdout: json, stderr: "", exitCode: code)
            }
        }
        return AgentsCommandOutput(stdout: "", stderr: dto.detail ?? dto.error, exitCode: code)
    }
}

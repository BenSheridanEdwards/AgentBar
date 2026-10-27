import AgentBarKit
import Commander
import Foundation

struct AccountsSwitchOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

enum SwitchEnvironmentResolutionError: Error {
    case unavailable
}

/// Preserve the shared result shape while supplying the CLI's complete launch environment.
private struct CLISwitchPayload: Encodable {
    let result: SwitchResult
    let env: SwitchEnvDTO?

    private enum CodingKeys: String, CodingKey { case env }

    func encode(to encoder: any Encoder) throws {
        try self.result.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.env, forKey: .env)
    }
}

extension CodexBarCLI {
    static func runAccountsSwitch(path: [String], values: ParsedValues) async {
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        let output: AccountsSwitchOutput
        do {
            let request = try AccountsSwitchCommandRequest(path: path, values: values)
            let runtime = try AgentBarCLIRuntime.production(cached: request.cached)
            output = await self.accountsSwitchOutput(request: request, runtime: runtime)
        } catch {
            output = self.accountsSwitchError(
                error,
                format: AccountsSwitchFormat.requested(values: values) ?? .text,
                pretty: values.flags.contains("pretty"))
        }
        if !output.stdout.isEmpty { print(output.stdout) }
        if !output.stderr.isEmpty { self.writeStderr(output.stderr + "\n") }
        if output.exitCode != 0 { self.platformExit(output.exitCode) }
    }

    static func accountsSwitchOutput(
        request: AccountsSwitchCommandRequest,
        runtime: AgentBarCLIRuntime) async -> AccountsSwitchOutput
    {
        do {
            if request.format != .text {
                var previewRequest = request.request
                previewRequest.apply = false
                let preview = try await runtime.service.switchAccount(
                    previewRequest, current: request.current, surface: .cli, auditsDryRun: false)
                let environment = try await self.accountsSwitchEnvironment(result: preview, runtime: runtime)
                if preview.refusal == nil, environment == nil {
                    return try self.accountsSwitchResult(
                        preview, environment: environment, format: request.format, pretty: request.pretty)
                }
            }
            let result = try await runtime.service.switchAccount(
                request.request, current: request.current, surface: .cli, impliedHeartbeat: true)
            let environment: SwitchEnvDTO? = if request.format != .text {
                try await self.accountsSwitchEnvironment(result: result, runtime: runtime)
            } else {
                nil
            }
            return try self.accountsSwitchResult(
                result, environment: environment, format: request.format, pretty: request.pretty)
        } catch {
            return self.accountsSwitchError(error, format: request.format, pretty: request.pretty)
        }
    }

    private static func accountsSwitchEnvironment(
        result: SwitchResult,
        runtime: AgentBarCLIRuntime) async throws -> SwitchEnvDTO?
    {
        guard result.refusal == nil else { return nil }
        do {
            guard let mapping = runtime.config.accounts.first(where: { $0.accountKey == result.to })
            else { throw SwitchEnvironmentResolutionError.unavailable }
            let scope: SwitchScope = result.applied && result.scope == .machine ? .machine : .agent
            return try await runtime.switchAdapters.environment(for: mapping, scope: scope).map {
                SwitchEnvDTO(outcome: SwitchOutcome(env: $0))
            }
        } catch {
            throw SwitchEnvironmentResolutionError.unavailable
        }
    }

    private static func accountsSwitchResult(
        _ result: SwitchResult,
        environment: SwitchEnvDTO?,
        format: AccountsSwitchFormat,
        pretty: Bool) throws -> AccountsSwitchOutput
    {
        let missingEnvironment = result.refusal == nil && format != .text && environment == nil
        let note = missingEnvironment
            ? "Agent Bar: \(result.provider?.rawValue ?? "target") has no per-process environment; "
            + "use --format text for machine switches or handoffs." : ""
        let code = result.refusal?.code.exitCode ?? (missingEnvironment ? 69 : 0)
        switch format {
        case .json:
            let data = try AgentBarJSON.encodeRedacted(
                CLISwitchPayload(result: result, env: environment),
                policy: .init(preservesSwitchEnvironment: result.refusal == nil),
                pretty: pretty)
            guard let json = String(bytes: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return AccountsSwitchOutput(stdout: json, stderr: note, exitCode: code)
        case .sh:
            let commands = try result.refusal == nil ? environment.map(SwitchShellFormatter.format) ?? "" : ""
            var notes = result.warnings.map { "# Agent Bar warning: \($0)" }
            if let refusal = result.refusal {
                notes.append("# Agent Bar refused: \(refusal.code.rawValue)")
            } else if !result.applied {
                notes.append("# Agent Bar did not apply a switch (dry run or already current).")
            }
            if !note.isEmpty { notes.append("# " + note) }
            if result.handoffRequired { notes.append("# Agent Bar requires a provider handoff.") }
            return AccountsSwitchOutput(stdout: commands, stderr: notes.joined(separator: "\n"), exitCode: code)
        case .text:
            let text = if let refusal = result.refusal {
                "Agent Bar refused: \(refusal.code.rawValue): \(refusal.detail)"
            } else {
                "\(result.applied ? "Applied" : "Planned") \(result.to?.rawValue ?? "none") "
                    + "(scope: \(result.scope.rawValue))"
            }
            let notes = result.warnings.map { "Warning: \($0)" }
                + (result.handoffRequired ? ["Provider handoff required."] : [])
            return AccountsSwitchOutput(
                stdout: ([text] + notes).joined(separator: "\n"), stderr: "", exitCode: code)
        }
    }

    static func accountsSwitchError(
        _ error: any Error,
        format: AccountsSwitchFormat,
        pretty: Bool) -> AccountsSwitchOutput
    {
        let code: Int32
        let dto: ErrorDTO
        if error is SwitchEnvironmentResolutionError {
            code = 69
            dto = ErrorDTO(
                error: "environment-unavailable",
                detail: "Target account environment is unavailable; cannot safely launch the provider.")
        } else if let error = error as? AgentBarServiceError {
            dto = error.dto
            switch error {
            case .invalidRequest, .payloadTooLarge, .unknownAgent: code = 64
            case .registryBusy: code = 75
            case .registryFull, .registryUnavailable, .usageUnavailable: code = 69
            }
        } else if error is AccountsCommandError {
            code = 64
            dto = ErrorDTO(error: "invalid-request", detail: "Invalid Agent Bar accounts switch arguments.")
        } else {
            code = 69
            dto = ErrorDTO(error: "unavailable", detail: "Agent Bar switching data is unavailable.")
        }
        if format == .json {
            if let data = try? AgentBarJSON.encodeRedacted(dto, pretty: pretty),
               let json = String(bytes: data, encoding: .utf8)
            {
                return AccountsSwitchOutput(
                    stdout: json,
                    stderr: error is SwitchEnvironmentResolutionError ? dto.detail ?? dto.error : "",
                    exitCode: code)
            }
        }
        return AccountsSwitchOutput(
            stdout: "", stderr: (format == .sh ? "# " : "") + (dto.detail ?? dto.error), exitCode: code)
    }
}

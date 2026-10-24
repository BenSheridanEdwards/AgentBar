import AgentBarKit
import Commander
import Foundation

struct AccountsSwitchOutput: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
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
            let result = try await runtime.service.switchAccount(
                request.request, current: request.current, surface: .cli, impliedHeartbeat: true)
            return try self.accountsSwitchResult(result, format: request.format, pretty: request.pretty)
        } catch {
            return self.accountsSwitchError(error, format: request.format, pretty: request.pretty)
        }
    }

    private static func accountsSwitchResult(
        _ result: SwitchResult,
        format: AccountsSwitchFormat,
        pretty: Bool) throws -> AccountsSwitchOutput
    {
        let code = result.refusal?.code.exitCode ?? 0
        switch format {
        case .json:
            let data = try AgentBarJSON.encodeRedacted(
                result,
                policy: .init(preservesSwitchEnvironment: result.applied && result.refusal == nil),
                pretty: pretty)
            guard let json = String(bytes: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return AccountsSwitchOutput(stdout: json, stderr: "", exitCode: code)
        case .sh:
            let commands = try result.applied && result.refusal == nil
                ? result.env.map(SwitchShellFormatter.format) ?? "" : ""
            var notes = result.warnings.map { "# Agent Bar warning: \($0)" }
            if let refusal = result.refusal {
                notes.append("# Agent Bar refused: \(refusal.code.rawValue)")
            } else if !result.applied {
                notes.append("# Agent Bar did not apply a switch (dry run or already current).")
            } else if commands.isEmpty {
                notes.append("# Agent Bar applied the switch; no shell environment changes are required.")
            }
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
        if let error = error as? AgentBarServiceError {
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
                return AccountsSwitchOutput(stdout: json, stderr: "", exitCode: code)
            }
        }
        return AccountsSwitchOutput(
            stdout: "", stderr: (format == .sh ? "# " : "") + (dto.detail ?? dto.error), exitCode: code)
    }
}

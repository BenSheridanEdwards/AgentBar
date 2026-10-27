import AgentBarBridge
import AgentBarKit
import Foundation

extension CodexBarCLI {
    static func accountCommandHelp(
        command: String?,
        version: String) -> String
    {
        if command == "floor-check" { return self.floorCheckHelp(version: version) }
        return command == "accounts" ? self.accountsHelp(version: version) : self.runHelp(version: version)
    }

    static func runLauncherIfRequested(argv: [String]) async {
        guard let command = argv.first, ["run", "runs"].contains(command) else { return }
        // Everything after the run separator, including help/version, belongs to the child.
        if !(command == "run" && argv.contains("--")),
           argv.contains(where: { ["-h", "--help", "-V", "--version"].contains($0) }) { return }
        if command == "run" { await self.runStepCLI(arguments: Array(argv.dropFirst())) }
        await self.runRunsCLI(arguments: Array(argv.dropFirst()))
    }

    static func runStepCLI(arguments: [String]) async -> Never {
        let output: StepRunOutput
        do {
            let request = try StepRunRequest(arguments: arguments)
            let runtime = try AgentBarCLIRuntime.production(cached: false)
            output = await self.stepRun(
                request: request,
                runtime: runtime,
                environment: ProcessInfo.processInfo.environment,
                cwd: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        } catch is AccountsCommandError {
            output = StepRunOutput(
                exitCode: 64,
                stderr: "Invalid run arguments. See agentbar run --help.")
        } catch {
            output = StepRunOutput(
                exitCode: 78,
                stderr: "Run account state is unavailable.")
        }
        if !output.stderr.isEmpty { self.writeStderr(output.stderr + "\n") }
        if let path = output.handoffPath { print(path) }
        self.platformExit(output.exitCode)
    }

    static func runRunsCLI(arguments: [String]) async -> Never {
        do {
            try await print(self.runsListOutput(
                arguments: arguments,
                paths: AgentBarStatePaths.production()))
            self.platformExit(0)
        } catch is AccountsCommandError {
            self.writeStderr("Invalid runs arguments. See agentbar runs --help.\n")
            self.platformExit(64)
        } catch {
            self.writeStderr("Run history is unavailable.\n")
            self.platformExit(78)
        }
    }

    static func runsListOutput(
        arguments: [String],
        paths: AgentBarStatePaths) async throws -> String
    {
        guard arguments.first == "list" else { throw AccountsCommandError.invalidArguments }
        var agent: String?
        var limit = 20
        var json = false
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--json": json = true; index += 1
            case "--agent", "--limit":
                let option = arguments[index]
                guard index + 1 < arguments.count else { throw AccountsCommandError.invalidArguments }
                let value = arguments[index + 1]
                if option == "--agent" {
                    guard AgentID(rawValue: value) != nil else { throw AccountsCommandError.invalidArguments }
                    agent = value
                } else {
                    guard let count = Int(value), count > 0 else { throw AccountsCommandError.invalidArguments }
                    limit = count
                }
                index += 2
            default: throw AccountsCommandError.invalidArguments
            }
        }
        let records = try await FileStepRunStore(paths: paths).list(
            agent: agent,
            limit: limit)
        if json {
            guard let text = try String(
                bytes: AgentBarJSON.encoder().encode(records),
                encoding: .utf8)
            else {
                throw AccountsCommandError.invalidArguments
            }
            return text
        }
        return records.map {
            "\($0.agent) \($0.account ?? "none") \(String(format: "%.2f", $0.durationSeconds))s "
                + "exit=\($0.exitCode)\($0.handoff ? " handoff" : "") \($0.task)"
        }.joined(separator: "\n")
    }
}

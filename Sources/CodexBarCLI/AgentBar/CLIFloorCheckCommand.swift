import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

struct FloorCheckOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    var stderr = ""
}

extension CodexBarCLI {
    static func runFloorCheckIfRequested(argv: [String]) async {
        guard let output = await self.runFloorCheckIfRequested(argv: argv, perform: { arguments in
            let paths = try AgentBarStatePaths.production()
            let userHome = FileManager.default.homeDirectoryForCurrentUser
            let environment = ProcessInfo.processInfo.environment
            let config = try AgentBarConfigFile(url: CodexBarConfigStore.defaultURL(
                home: userHome,
                environment: environment)).load().config
            let monitor = FloorBreachMonitor(
                paths: paths,
                homes: AgentBarHomes(baseEnvironment: environment, userHome: userHome),
                audit: JSONLSwitchAuditLog(fileURL: paths.audit),
                notify: { FloorBreachNotificationRelay.post($0) })
            let latches = await FileFloorLatchStore(fileURL: paths.latches).load()
            return try await self.floorCheck(
                arguments: arguments,
                monitor: monitor,
                config: config,
                latches: latches,
                now: Date())
        }) else { return }
        if !output.stdout.isEmpty { print(output.stdout) }
        if !output.stderr.isEmpty { self.writeStderr(output.stderr) }
        self.platformExit(output.exitCode)
    }

    /// Validate dispatch and arguments before opening any account configuration or alarm state.
    static func runFloorCheckIfRequested(
        argv: [String],
        perform: @Sendable ([String]) async throws -> FloorCheckOutput) async -> FloorCheckOutput?
    {
        guard argv.first == "floor-check", !argv.contains(where: { ["--help", "-h", "--version", "-V"].contains($0) })
        else { return nil }
        do {
            let arguments = Array(argv.dropFirst())
            _ = try self.floorCheckOutput(arguments: arguments, breaches: [])
            return try await perform(arguments)
        } catch is AccountsCommandError {
            return FloorCheckOutput(
                exitCode: 64, stdout: "", stderr: "Invalid floor-check arguments. See agentbar floor-check --help.\n")
        } catch {
            return FloorCheckOutput(exitCode: 78, stdout: "", stderr: "Floor alarm state is unavailable.\n")
        }
    }

    static func floorCheck(
        arguments: [String],
        monitor: FloorBreachMonitor,
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date) async throws -> FloorCheckOutput
    {
        _ = try self.floorCheckOutput(arguments: arguments, breaches: [])
        let breaches = try await monitor.checkSaved(config: config, latches: latches, now: now)
        return try self.floorCheckOutput(arguments: arguments, breaches: breaches)
    }

    static func floorCheckOutput(arguments: [String], breaches: [FloorBreach]) throws -> FloorCheckOutput {
        guard arguments.isEmpty || arguments == ["--json"] else { throw AccountsCommandError.invalidArguments }
        if arguments == ["--json"] {
            guard let json = try String(bytes: AgentBarJSON.encoder().encode(breaches), encoding: .utf8) else {
                throw AccountsCommandError.invalidArguments
            }
            return FloorCheckOutput(exitCode: breaches.isEmpty ? 0 : 1, stdout: json)
        }
        let text: String = if breaches.isEmpty {
            "No floor breaches detected."
        } else {
            breaches.map { breach in
                let account = breach.accountKey?.rawValue ?? breach.ref.accountId
                let suspects = breach.suspects.map { suspect in
                    suspect.pid.map { "pid=\($0)" } ?? "rollout=\(suspect.rolloutPath ?? "unknown")"
                }.joined(separator: ", ")
                let before = breach.before.map(String.init(describing:)) ?? "unknown"
                return "\(account) \(breach.window.rawValue): usage \(before)"
                    + " -> \(breach.after.map(String.init(describing:)) ?? "unknown"); credits "
                    + "\(breach.creditsBefore.map(String.init(describing:)) ?? "unknown") -> "
                    + "\(breach.creditsAfter.map(String.init(describing:)) ?? "unknown"); suspects: \(suspects)"
            }.joined(separator: "\n")
        }
        return FloorCheckOutput(exitCode: breaches.isEmpty ? 0 : 1, stdout: text)
    }
}

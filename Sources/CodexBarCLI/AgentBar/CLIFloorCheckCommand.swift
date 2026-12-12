import AgentBarBridge
import AgentBarKit
import Commander
import Foundation

struct FloorCheckOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    var stderr = ""
}

struct FloorCheckOptions: CommanderParsable {
    @Flag(name: .long("json"), help: "Output JSON") var json = false
    @Flag(name: .long("pretty"), help: "Pretty-print JSON") var pretty = false
}

extension CodexBarCLI {
    static func runFloorCheck(
        values: ParsedValues,
        runtime: AgentBarCLIRuntime? = nil,
        store: FileFloorBreachStore? = nil,
        runtimeFactory: () throws -> AgentBarCLIRuntime = { try AgentBarCLIRuntime.production(cached: true) },
        exit: (Int32) -> Void = { platformExit($0) }) async
    {
        let arguments = ["json", "pretty"].filter { values.flags.contains($0) }.map { "--" + $0 }
        guard arguments.isEmpty || arguments == ["--json"] || arguments == ["--json", "--pretty"] else {
            self.writeStderr("Invalid floor-check arguments.\n")
            exit(64)
            return
        }
        let result: FloorCheckOutput
        do {
            result = try await self.floorCheckOutput(
                arguments: arguments,
                runtime: runtime ?? runtimeFactory(),
                store: store ?? FileFloorBreachStore(fileURL: AgentBarStatePaths.production()
                    .floorBreaches))
        } catch {
            result = FloorCheckOutput(exitCode: 69, stdout: "", stderr: "Floor state is unavailable.\n")
        }
        if !result.stdout.isEmpty { print(result.stdout) }
        if !result.stderr.isEmpty { self.writeStderr(result.stderr) }
        exit(result.exitCode)
    }

    static func floorCheckOutput(
        arguments: [String],
        runtime: AgentBarCLIRuntime,
        store: FileFloorBreachStore) async -> FloorCheckOutput
    {
        guard arguments.isEmpty || arguments == ["--json"] || arguments == ["--json", "--pretty"] else {
            return FloorCheckOutput(exitCode: 64, stdout: "", stderr: "Invalid floor-check arguments.\n")
        }
        do {
            let accounts = try await runtime.service.floorReadings()
            let now = runtime.clock.now(); let policy = runtime.config.accountPolicy
            let state = try await store.mutate {
                FloorBreachDetector.update(state: $0, accounts: accounts, policy: policy, now: now)
            }
            struct Document: Encodable {
                let schemaVersion = 1; let generatedAt: Date; let status: String; let breaches: [FloorBreach]
            }
            let text = try self.accountOutput(
                Document(
                    generatedAt: now,
                    status: state.breaches.isEmpty ? "clean" : "breach",
                    breaches: state.breaches),
                output: .from(argv: arguments))
            {
                state.breaches.isEmpty ? "No floor breaches." : state.breaches.map { breach in
                    let date = ISO8601DateFormatter()
                    let before = breach.baseline.usedPercent.formatted(), after = breach.latest.usedPercent.formatted()
                    return "BREACH \(breach.accountKey.rawValue) \(breach.provider.rawValue) "
                        + "\(breach.window.kind.rawValue)"
                        + " (floor \(breach.floorPercent.formatted())% remaining): \(before)% used at "
                        + "\(date.string(from: breach.baseline.measuredAt)) -> \(after)% used at "
                        + "\(date.string(from: breach.latest.measuredAt)); detected "
                        + date.string(from: breach.detectedAt)
                }.joined(separator: "\n")
            }
            return FloorCheckOutput(exitCode: state.breaches.isEmpty ? 0 : 1, stdout: text)
        } catch {
            return FloorCheckOutput(exitCode: 69, stdout: "", stderr: "Floor state is unavailable.\n")
        }
    }
}

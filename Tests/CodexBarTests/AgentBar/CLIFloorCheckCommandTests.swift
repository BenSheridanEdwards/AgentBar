import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIFloorCheckCommandTests {
    @Test
    func `floor-check help nests pretty under json`() {
        #expect(CodexBarCLI.helpText(for: nil, version: "test").contains(
            "agentbar floor-check [--json [--pretty]]"))
    }

    @Test(arguments: [[], ["json"], ["json", "pretty"], ["pretty"]])
    func `floor-check entry returns expected exit status and stderr for each flag combination`(
        flags: [String]) async throws
    {
        let world = try ServeAPIWorld(); defer { world.remove() }
        let buffer = CLIStderrBuffer()
        let runtime = try world.cliRuntime()
        var status: Int32?
        await CodexBarCLI.$stderrBuffer.withValue(buffer) {
            await CodexBarCLI.runFloorCheck(
                values: ParsedValues(positional: [], options: [:], flags: Set(flags)),
                runtime: runtime,
                store: FileFloorBreachStore(fileURL: world.paths.floorBreaches),
                exit: { status = $0 })
        }
        #expect(status == (flags == ["pretty"] ? 64 : 0))
        #expect(buffer.contents == (flags == ["pretty"] ? "Invalid floor-check arguments.\n" : ""))
    }

    @Test
    func `floor-check rejects pretty before constructing a failing runtime`() async {
        struct BrokenConfig: Error {}
        let buffer = CLIStderrBuffer()
        var status: Int32?
        var runtimeCalls = 0
        await CodexBarCLI.$stderrBuffer.withValue(buffer) {
            await CodexBarCLI.runFloorCheck(
                values: ParsedValues(positional: [], options: [:], flags: ["pretty"]),
                runtimeFactory: {
                    runtimeCalls += 1
                    throw BrokenConfig()
                },
                exit: { status = $0 })
        }
        #expect(status == 64)
        #expect(buffer.contents == "Invalid floor-check arguments.\n")
        #expect(runtimeCalls == 0)
    }

    @Test(arguments: [false, true])
    func `floor-check replay reports one breach with private state and one text line`(json: Bool) async throws {
        let world = try ServeAPIWorld(); defer { world.remove() }
        try AgentBarConfigFile(url: world.configURL).update {
            $0["accountPolicy"] = Data(#"{"switchFloorPercent":15}"#.utf8)
        }
        let store = FileFloorBreachStore(fileURL: world.paths.floorBreaches)
        for (index, used) in [84.0, 86, 90, 95, 98].enumerated() {
            let at = world.clock.now().addingTimeInterval(Double(index * 60))
            let usage = ServeAPITestUsage(rows: [AccountUsageObservation(
                ref: ServeAPIWorld.ref,
                windows: [WindowSample(
                    kind: .weekly,
                    usedPercent: used,
                    resetsAt: at.addingTimeInterval(86400),
                    windowMinutes: 10080)],
                dataConfidence: .exact,
                measuredAt: at)])
            let runtime = try AgentBarCLIRuntime.make(
                paths: world.paths,
                homes: world.homes,
                configURL: world.configURL,
                cached: true,
                usage: usage,
                clock: FloorTestClock(instant: at.addingTimeInterval(30)),
                inUse: NoInUseProcesses())
            _ = try await runtime.service.accounts()
            let result = await CodexBarCLI.floorCheckOutput(
                arguments: json ? ["--json"] : [],
                runtime: runtime,
                store: store)
            #expect(result.exitCode == (index < 2 ? 0 : 1))
            if index >= 2 {
                #expect(try await store.load().breaches.count == 1)
                struct Document: Decodable { let breaches: [FloorBreach] }
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                let breaches = try json ? decoder.decode(Document.self, from: Data(result.stdout.utf8)).breaches
                    : await store.load().breaches
                let breach = try #require(breaches.first)
                #expect(breach.notifiedAt == nil)
                #expect(breach.accountKey.rawValue == "codex-1" && breach.provider == .codex)
                #expect(breach.window.kind == .weekly && breach.window.minutes == 10080)
                #expect(breach.baseline.usedPercent == 86 && breach.latest.usedPercent == used)
                #expect(breach.detectedAt == world.clock.now().addingTimeInterval(150))
                if !json { #expect(result.stdout.split(separator: "\n").count == 1) }
            }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: world.paths.floorBreaches.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test(arguments: ["clean", "--bogus", "extra", "corrupt", "version"])
    func `floor-check validates arguments emits clean JSON and preserves unavailable state`(mode: String) async throws {
        let world = try ServeAPIWorld(); defer { world.remove() }
        let broken = mode == "corrupt" || mode == "version"
        let bytes = Data((mode == "version" ? #"{"schemaVersion":2,"baselines":{},"breaches":[]}"# : "corrupt").utf8)
        if broken {
            try FileManager.default.createDirectory(at: world.paths.root, withIntermediateDirectories: true)
            try bytes.write(to: world.paths.floorBreaches)
        }
        let args = mode == "--bogus" ? [mode] : mode == "extra" ? ["--json", mode] : ["--json"]
        let result = try await CodexBarCLI.floorCheckOutput(
            arguments: args,
            runtime: world.cliRuntime(),
            store: FileFloorBreachStore(fileURL: world.paths.floorBreaches))
        #expect(result.exitCode == (broken ? 69 : mode == "clean" ? 0 : 64))
        if broken {
            #expect(try result.stdout.isEmpty && Data(contentsOf: world.paths.floorBreaches) == bytes)
        } else if mode != "clean" {
            #expect(!FileManager.default.fileExists(atPath: world.paths.root.path))
        } else {
            let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            #expect(Set(json.keys) == ["schemaVersion", "generatedAt", "status", "breaches"])
            #expect(json["status"] as? String == "clean" && result.stderr.isEmpty)
        }
    }
}

private struct FloorTestClock: AgentBarClock {
    let instant: Date
    func now() -> Date { self.instant }
}

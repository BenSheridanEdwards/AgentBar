import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIFloorCheckCommandTests {
    @Test func `floor-check json is clean and exits 0 with the documented fields`() async throws {
        let world = try ServeAPIWorld(); defer { world.remove() }
        let result = await CodexBarCLI.floorCheckOutput(
            arguments: ["--json"],
            runtime: world.cliRuntime(),
            store: FileFloorBreachStore(fileURL: world.paths.floorBreaches))
        #expect(result.exitCode == 0 && result.stderr.isEmpty)
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "generatedAt", "status", "breaches"])
        #expect(json["status"] as? String == "clean")
    }

    @Test(arguments: [["--bogus"], ["--json", "extra"]])
    func `floor-check rejects unknown options with exit 64 and reads no state`(arguments: [String]) async throws {
        let world = try ServeAPIWorld(); defer { world.remove() }
        let result = await CodexBarCLI.floorCheckOutput(
            arguments: arguments,
            runtime: world.cliRuntime(),
            store: FileFloorBreachStore(fileURL: world.paths.floorBreaches))
        #expect(result.exitCode == 64)
        #expect(!FileManager.default.fileExists(atPath: world.paths.root.path))
    }

    @Test func `floor-check reports unavailable alarm state with exit 69 and keeps the file`() async throws {
        let world = try ServeAPIWorld(); defer { world.remove() }
        try FileManager.default.createDirectory(at: world.paths.root, withIntermediateDirectories: true)
        let bytes = Data("corrupt".utf8); try bytes.write(to: world.paths.floorBreaches)
        let result = await CodexBarCLI.floorCheckOutput(
            arguments: [],
            runtime: world.cliRuntime(),
            store: FileFloorBreachStore(fileURL: world.paths.floorBreaches))
        #expect(result.exitCode == 69 && result.stdout.isEmpty)
        #expect(try Data(contentsOf: world.paths.floorBreaches) == bytes)
    }
}

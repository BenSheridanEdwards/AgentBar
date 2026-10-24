import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI

enum CLIMCPFixtures {
    static let initialize = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#
    static let apply = #"{"agentId":"worker","target":"codex-1","scope":"agent","apply":true}"#

    static func call(_ name: String, id: Int, arguments: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
    }

    static func input(_ lines: [String]) -> AsyncStream<Data> {
        AsyncStream { continuation in
            for line in lines {
                continuation.yield(Data((line + "\n").utf8))
            }
            continuation.finish()
        }
    }

    static func backend(_ world: ServeAPIWorld, interval: TimeInterval, usage: (any UsageSource)? = nil)
        -> CLIServeAPIBackend
    {
        CLIServeAPIBackend(
            paths: world.paths,
            homes: world.homes,
            configURL: world.configURL,
            appVersion: "fixture",
            refreshInterval: interval,
            usage: usage ?? world.usage,
            clock: world.clock,
            inUse: NoInUseProcesses())
    }

    static func exchange(
        _ lines: [String],
        world: ServeAPIWorld,
        values: [String] = ["mcp"],
        usage: (any UsageSource)? = nil) async -> CLIMCPTranscript
    {
        let output = CLIMCPCapture()
        let code = await CLIMCPCommand.serve(
            values: values,
            input: self.input(lines),
            write: { await output.write($0) },
            stderr: { await output.diagnose($0) },
            dependencies: .init(
                makeBackend: { self.backend(world, interval: $0, usage: usage) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        return await output.transcript(code: code)
    }

    static func object(_ value: Any?) throws -> [String: Any] { try #require(value as? [String: Any]) }

    static func result(_ response: [String: Any]) throws -> [String: Any] {
        #expect(response["error"] == nil)
        return try self.object(response["result"])
    }

    static func body(_ response: [String: Any]) throws -> Data {
        let content = try #require(self.result(response)["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content.first?["type"] as? String == "text")
        return try Data(#require(content.first?["text"] as? String).utf8)
    }
}

actor CLIMCPCapture {
    private var stdout = Data()
    private var stderr = ""
    func write(_ data: Data) { self.stdout.append(data) }
    func diagnose(_ text: String) { self.stderr += text }
    func transcript(code: Int32) -> CLIMCPTranscript {
        CLIMCPTranscript(code: code, stdout: self.stdout, stderr: self.stderr)
    }
}

struct CLIMCPTranscript: Sendable {
    let code: Int32
    let stdout: Data
    let stderr: String

    func responses() throws -> [[String: Any]] {
        #expect(self.stdout.last == 0x0A)
        return try self.stdout.split(separator: 0x0A).map {
            let response = try CLIMCPFixtures.object(JSONSerialization.jsonObject(with: Data($0)))
            #expect(response["jsonrpc"] as? String == "2.0")
            return response
        }
    }
}

actor CLIMCPChangingUsage: UsageSource {
    private var used = 10.0
    func observations() async throws -> [AccountUsageObservation] {
        defer { self.used += 10 }
        return [AccountUsageObservation(
            ref: ServeAPIWorld.ref,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [WindowSample(kind: .session, usedPercent: self.used, resetsAt: nil, windowMinutes: nil)],
            measuredAt: ServeAPITestClock().now())]
    }
}

struct CLIMCPSwitchBackend: AgentBarAPIBackend {
    let appVersion: String? = "fixture"
    let value: AgentBarService

    init(world: ServeAPIWorld) throws {
        let config = try AgentBarConfigFile.load(url: world.configURL).config
        let registry = InMemoryAgentRegistryStore(
            machine: config.machine.id,
            policy: config.accountPolicy.agents,
            clock: world.clock)
        self.value = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: CLIMCPChangingUsage(),
                registry: registry,
                switcher: CLIMCPFixtureSwitcher(home: world.root.appendingPathComponent("switch-home").path),
                clock: world.clock))
    }

    func service(for _: APIServicePurpose) async throws -> AgentBarService { self.value }
}

private struct CLIMCPFixtureSwitcher: AccountSwitcher {
    let home: String
    func perform(_: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        SwitchOutcome(env: SwitchEnvironment(codexHome: self.home))
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct ProcessInUseSourceTests {
    @Test
    func `caller ancestry excludes its own provider through intermediary processes`() {
        let records = [
            Self.process(10, parent: 1, executable: "codex"),
            Self.process(11, parent: 10, executable: "zsh"),
            Self.process(12, parent: 11, executable: "agentbar"),
            Self.process(20, parent: 1, executable: "codex"),
            Self.process(21, parent: 20, executable: "codex"),
        ]
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 12, registeredPIDs: []) == [.codex: 2])
    }

    @Test
    func `registered provider pids are excluded without excluding their unrelated children`() {
        let records = [
            Self.process(20, parent: 1, executable: "claude"),
            Self.process(21, parent: 20, executable: "claude"),
            Self.process(30, parent: 1, executable: "codex"),
        ]
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 99, registeredPIDs: [20, 30]) == [.claude: 1])
    }

    @Test
    func `app server and CLI helper processes do not count as agents`() {
        let records = [
            Self.process(20, parent: 1, executable: "codex", arguments: ["app-server"]),
            Self.process(21, parent: 1, executable: "codex", arguments: ["--help"]),
            Self.process(22, parent: 1, executable: "codex", arguments: ["--version"]),
            Self.process(23, parent: 1, executable: "codex", arguments: ["exec", "fixture"]),
            Self.process(24, parent: 1, executable: "claude"),
        ]
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 99, registeredPIDs: []) == [.codex: 1, .claude: 1])
    }

    @Test
    func `non policy providers and nonpositive pids do not count`() {
        let records = [
            Self.process(20, parent: 1, executable: "pi"),
            Self.process(21, parent: 1, executable: "sh"),
            Self.process(0, parent: 1, executable: "codex"),
            Self.process(-1, parent: 1, executable: "claude"),
        ]
        #expect(ProcessInUseSource.unclaimedProcesses(in: records, callerPID: 99, registeredPIDs: []) == [:])
    }

    @Test
    func `duplicate process records count once and cyclic ancestry terminates`() {
        let records = [
            Self.process(10, parent: 11, executable: "codex"),
            Self.process(11, parent: 10, executable: "agentbar"),
            Self.process(20, parent: 1, executable: "claude"),
            Self.process(20, parent: 1, executable: "claude"),
        ]
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 11, registeredPIDs: []) == [.claude: 1])
    }

    @Test
    func `missing ancestry records leave other processes conservatively counted`() {
        let records = [Self.process(10, parent: 1, executable: "codex")]
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 99, registeredPIDs: []) == [.codex: 1])
        #expect(ProcessInUseSource.unclaimedProcesses(
            in: records, callerPID: 10, registeredPIDs: []) == [:])
    }

    @Test
    func `injected scan and current registered pids are used on every check`() async {
        let registry = ProcessSourceRegistry()
        let source = ProcessInUseSource(
            environment: ["FIXTURE_SCAN": "true"],
            callerPID: 99,
            registeredPIDs: { await registry.pids },
            scan: { environment in
                #expect(environment == ["FIXTURE_SCAN": "true"])
                return [Self.process(20, parent: 1, executable: "codex")]
            })
        #expect(await source.unclaimedProcesses() == [.codex: 1])
        await registry.register(20)
        #expect(await source.unclaimedProcesses() == [:])
    }

    @Test
    func `file registered pids are excluded and registry errors restore conservative counts`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = AgentBarStatePaths(root: root).agentRegistry
        let machine = try #require(MachineID(rawValue: "fixture-mac"))
        let writer = FileAgentRegistryStore(
            fileURL: url,
            machine: machine,
            policy: AgentsPolicy(),
            clock: ProcessSourceClock(),
            liveness: NoPIDLiveness())
        let reader = FileAgentRegistryStore(
            fileURL: url,
            machine: machine,
            policy: AgentsPolicy(),
            clock: ProcessSourceClock(),
            liveness: NoPIDLiveness())
        let source = ProcessInUseSource(
            environment: [:],
            callerPID: 99,
            registeredPIDs: { await AgentBarCLIRuntime.registeredPIDs(in: reader, machine: machine) },
            scan: { _ in [Self.process(20, parent: 1, executable: "codex")] })
        #expect(await source.unclaimedProcesses() == [.codex: 1])
        _ = try await writer.register(AgentRegistration(
            name: "Worker",
            origin: "Fixture",
            role: .executor,
            id: AgentID(rawValue: "worker"),
            pid: 20))
        #expect(await source.unclaimedProcesses() == [:])

        try Data(#"{"schemaVersion":2}"#.utf8).write(to: url)
        #expect(await AgentBarCLIRuntime.registeredPIDs(in: reader, machine: machine).isEmpty)
        #expect(await source.unclaimedProcesses() == [.codex: 1])
    }

    #if os(Linux)
    @Test
    func `default Linux process source is empty`() async {
        let source = ProcessInUseSource(environment: [:], callerPID: 99)
        #expect(await source.unclaimedProcesses() == [:])
    }
    #endif

    private static func process(
        _ pid: Int32,
        parent: Int32,
        executable: String,
        arguments: [String] = []) -> AgentProcessRecord
    {
        let argv = ["/synthetic/bin/\(executable)"] + arguments
        return AgentProcessRecord(
            pid: pid,
            ppid: parent,
            startedAt: nil,
            command: argv.joined(separator: " "),
            arguments: argv)
    }
}

private actor ProcessSourceRegistry {
    var pids: Set<Int32> = []

    func register(_ pid: Int32) {
        self.pids.insert(pid)
    }
}

private struct ProcessSourceClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_792_842_000) }
}

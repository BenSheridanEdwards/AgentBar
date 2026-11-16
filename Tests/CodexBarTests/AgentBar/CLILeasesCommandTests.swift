import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLILeasesCommandTests {
    @Test
    func `leases defaults to list and parses agent and account filters`() throws {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["leases", "--json"])
        #expect(invocation.path == ["leases", "list"])
        let request = try LeasesCommandRequest(path: invocation.path, values: invocation.parsedValues)
        #expect(request.agentID == nil)
        #expect(request.account == nil)
        let renewal = try Self.request(["renew", "--agent", "fixture-agent", "--account", "codex-2"])
        #expect(renewal.agentID?.rawValue == "fixture-agent")
        #expect(renewal.account?.rawValue == "codex-2")
        #expect(CodexBarCLI.leasesHelp(version: "fixture").contains("--account"))
    }

    @Test(arguments: [
        ["renew"], ["release"], ["renew", "--agent", "bad/id"],
        ["release", "--agent", "fixture-agent", "--account", "Bad Key"],
        ["list", "--format", "sh"], ["list", "unexpected"],
    ])
    func `invalid lease arguments fail before runtime creation`(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Self.request(arguments) }
    }

    @Test
    func `list JSON matches the lease document and filters live claims`() async throws {
        let fixture = try LeaseCLIFixture()
        defer { fixture.remove() }
        let lease = fixture.lease(1)
        try await fixture.seed([lease, fixture.lease(2, agent: "other-agent")])
        let data = try await fixture.run(["list", "--agent", "fixture-agent", "--account", "codex-2"])
        let document = try AgentBarJSON.decoder().decode(LeasesDocument.self, from: data)
        #expect(document.schemaVersion == 1)
        #expect(document.machine == fixture.machine)
        #expect(document.leases == [lease])
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["schemaVersion", "machine", "leases"])
        let rows = try #require(object["leases"] as? [[String: Any]])
        #expect(try Set(#require(rows.first).keys) == [
            "leaseId", "accountKey", "machine", "agentId", "kind", "scope", "claimedAt", "expiresAt",
        ])
        let text = try #require(String(bytes: data, encoding: .utf8))
        #expect(!text.contains(fixture.root.path))
        #expect(!text.contains("@"))
    }

    @Test
    func `release removes only matching local leases and audits opaque fields`() async throws {
        let fixture = try LeaseCLIFixture()
        defer { fixture.remove() }
        let local = fixture.lease(1)
        let other = fixture.lease(2, agent: "other-agent")
        let remote = fixture.lease(3, machine: "other-mac")
        try await fixture.seed([local, other, remote])
        let data = try await fixture.run(["release", "--agent", "fixture-agent", "--account", "codex-2"])
        let document = try AgentBarJSON.decoder().decode(LeasesDocument.self, from: data)
        #expect(document.removed == [local.leaseId])
        #expect(document.leases == [other, remote])
        #expect(try await fixture.runtime.leases.leases(now: fixture.now) == [other, remote])
        let audit = try String(contentsOf: fixture.paths.audit, encoding: .utf8)
        let lines = audit.split(separator: "\n")
        #expect(lines.count == 1)
        let record = try AgentBarJSON.decoder().decode(
            SwitchAuditRecord.self, from: Data(#require(lines.first).utf8))
        #expect(record.action == .leaseRelease)
        #expect(record.lease == local.leaseId)
        #expect(record.from == local.accountKey)
        #expect(record.applied)
        #expect(!audit.contains(fixture.root.path))
        #expect(!audit.contains("@"))
    }

    @Test
    func `renew preserves identity and other claims using the configured lifetime`() async throws {
        let fixture = try LeaseCLIFixture()
        defer { fixture.remove() }
        let local = fixture.lease(1)
        let other = fixture.lease(2, agent: "other-agent")
        let remote = fixture.lease(3, machine: "other-mac")
        try await fixture.seed([local, other, remote])
        let data = try await fixture.run(["renew", "--agent", "fixture-agent", "--account", "codex-2"])
        let lease = try AgentBarJSON.decoder().decode(Lease.self, from: data)
        #expect(lease.leaseId == local.leaseId)
        #expect(lease.claimedAt == local.claimedAt)
        #expect(lease.scope == local.scope)
        #expect(lease.expiresAt == fixture.now.addingTimeInterval(120))
        #expect(try await fixture.runtime.leases.leases(now: fixture.now) == [lease, other, remote])
    }

    @Test
    func `account filtered renewal cannot renew another account and expired leases stay expired`() async throws {
        let fixture = try LeaseCLIFixture()
        defer { fixture.remove() }
        let local = fixture.lease(1)
        try await fixture.seed([local])
        await #expect(throws: LeasesCommandError.noLease) {
            try await fixture.run(["renew", "--agent", "fixture-agent", "--account", "codex-1"])
        }
        #expect(try await fixture.runtime.leases.leases(now: fixture.now) == [local])
        try await fixture.seed([fixture.lease(1, expiresAt: fixture.now)])
        await #expect(throws: LeasesCommandError.noLease) {
            try await fixture.run(["renew", "--agent", "fixture-agent"])
        }
        #expect(try await fixture.runtime.leases.leases(now: fixture.now).isEmpty)
    }

    @Test
    func `empty lease listing does not create a ledger or call usage`() async throws {
        let fixture = try LeaseCLIFixture()
        defer { fixture.remove() }
        let document = try await AgentBarJSON.decoder().decode(LeasesDocument.self, from: fixture.run(["list"]))
        #expect(document.leases.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.paths.audit.path))
    }

    private static func request(_ arguments: [String]) throws -> LeasesCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["leases"] + arguments)
        return try LeasesCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }
}

private struct LeaseCLIFixture {
    let root: URL
    let paths: AgentBarStatePaths
    let runtime: AgentBarCLIRuntime
    let now = Date(timeIntervalSince1970: 1_792_842_000)
    let machine = MachineID(rawValue: "fixture-mac")!

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let configURL = self.root.appendingPathComponent("config.json")
        let mapping = AccountMapping(
            accountKey: AccountKey(rawValue: "codex-2")!,
            provider: .codex,
            label: "private@example.com",
            source: AccountSourceRef(kind: .codexManaged, id: "00000000-0000-4000-8000-000000000002"))
        var config = AgentBarConfig(machine: MachineConfig(id: self.machine), accounts: [mapping])
        config.accountPolicy.leases.ttlSeconds = 120
        try AgentBarJSON.encoder().encode(config).write(to: configURL)
        try AgentBarConfigFile(url: configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
        self.runtime = try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: [
                "HOME": self.root.path,
                "CODEX_HOME": self.root.appendingPathComponent("live-codex").path,
                "GROK_HOME": self.root.appendingPathComponent("live-grok").path,
            ], userHome: self.root),
            configURL: configURL,
            usage: NoLeaseCLIUsage(),
            clock: LeaseCLIClock(date: self.now),
            inUse: NoInUseProcesses())
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func lease(
        _ number: Int,
        agent: String = "fixture-agent",
        machine: String = "fixture-mac",
        expiresAt: Date? = nil) -> Lease
    {
        Lease(
            leaseId: LeaseID(rawValue: "lse_00000\(number)")!,
            accountKey: AccountKey(rawValue: "codex-2")!,
            machine: MachineID(rawValue: machine)!,
            agentId: AgentID(rawValue: agent)!,
            scope: .agent,
            claimedAt: self.now.addingTimeInterval(-10),
            expiresAt: expiresAt ?? self.now.addingTimeInterval(30))
    }

    func seed(_ leases: [Lease]) async throws {
        try await self.runtime.leases.mutate { _ in (leases, ()) }
    }

    func run(_ arguments: [String]) async throws -> Data {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["leases"] + arguments + ["--json"])
        let result = try await CodexBarCLI.leasesOutput(
            request: LeasesCommandRequest(path: invocation.path, values: invocation.parsedValues),
            runtime: self.runtime,
            output: CLIOutputPreferences.from(values: invocation.parsedValues))
        return Data(result.utf8)
    }
}

private struct NoLeaseCLIUsage: UsageSource {
    func observations() async throws -> [AccountUsageObservation] {
        Issue.record("Lease commands must not fetch provider usage")
        return []
    }
}

private struct LeaseCLIClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

/// CLI list and status show local annotation text, and JSON uses the shared redacted document.
struct AccountAnnotationSurfaceTests {
    @Test
    func `list and status text show the local note while JSON uses the shared redacted document`() async throws {
        let fixture = try AnnotationFixture()
        defer { fixture.remove() }
        let note = "rotation fixture.person@example.test /Users/fixture-user/codex abt_"
            + String(repeating: "x", count: 43)
        _ = try AgentBarConfigFile(url: fixture.configURL).applyAnnotations(
            key: #require(AccountKey(rawValue: "codex-1")),
            patch: AccountAnnotationPatch(
                status: .disabled,
                expiresAt: .set(AccountExpiry(parsing: "2026-10-24")),
                note: .set(note)))
        let runtime = try fixture.runtime()
        let listText = try await CodexBarCLI.accountsOutput(
            request: Self.request(["list"]), runtime: runtime, output: .from(argv: []))
        #expect(listText.contains("status disabled"))
        #expect(listText.contains("expires 2026-10-25T00:00:00Z"))
        #expect(listText.contains("note \(note)"))
        let statusText = try await CodexBarCLI.accountsOutput(
            request: Self.request(["status"]), runtime: runtime, output: .from(argv: []))
        #expect(statusText.contains("account-disabled"))
        #expect(statusText.contains("status disabled"))
        #expect(statusText.contains("expires 2026-10-25T00:00:00Z"))
        #expect(statusText.contains(note))
        let listJSON = try await CodexBarCLI.accountsOutput(
            request: Self.request(["list"]), runtime: runtime, output: .from(argv: ["--json"]))
        let shared = try await AgentBarJSON.encodeRedacted(runtime.service.accounts())
        #expect(Data(listJSON.utf8) == shared)
        let account = try Self.account(Data(listJSON.utf8), key: "codex-1")
        #expect(account["status"] as? String == "disabled")
        #expect(account["expiresAt"] as? String == "2026-10-25T00:00:00Z")
        #expect(account["note"] as? String == "rotation [redacted-email] ~/codex [redacted-token]")
        let json = listJSON
        #expect(!json.contains("fixture.person@example.test"))
        #expect(!json.contains("/Users/fixture-user"))
        #expect(!json.contains("abt_"))
        #expect(account["note"] as? String != "[redacted]")
        let statusJSON = try await CodexBarCLI.accountsOutput(
            request: Self.request(["status", "--provider", "codex"]),
            runtime: runtime,
            output: .from(argv: ["--json"]))
        let statusAccount = try Self.account(Data(statusJSON.utf8), key: "codex-1")
        #expect(statusAccount["status"] as? String == "disabled")
        #expect(statusAccount["note"] as? String == account["note"] as? String)
        #expect(statusAccount["reason"] as? String == "account-disabled")
        #expect(statusAccount["allowedNow"] as? Bool == false)
    }

    private static func request(_ arguments: [String]) throws -> AccountsCommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["accounts"] + arguments)
        return try AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues)
    }

    private static func account(_ data: Data, key: String) throws -> [String: Any] {
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(root["accounts"] as? [[String: Any]])
        return try #require(rows.first { $0["accountKey"] as? String == key })
    }
}

private struct AnnotationFixture {
    let root: URL
    let configURL: URL
    let paths: AgentBarStatePaths
    let now = Date(timeIntervalSince1970: 1_792_842_000)

    init() throws {
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.configURL = self.root.appendingPathComponent("config.json")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let mappings = zip(Self.keys, Self.refs).map { key, ref in
            AccountMapping(
                accountKey: AccountKey(rawValue: key)!,
                provider: ref.provider,
                label: key,
                source: AccountSourceRef(kind: ref.source, id: ref.opaqueID))
        }
        let config = AgentBarConfig(
            machine: MachineConfig(id: MachineID(rawValue: "fixture-mac")!), accounts: mappings)
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = Data("[]".utf8)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }

    func runtime() throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: AgentBarHomes(baseEnvironment: ["HOME": self.root.path], userHome: self.root),
            configURL: self.configURL,
            usage: AnnotationUsage(rows: self.observations),
            clock: AnnotationClock(date: self.now),
            inUse: NoInUseProcesses())
    }

    private var observations: [AccountUsageObservation] {
        zip(Self.refs, [78.0, 36.0, 20.0, 9.0]).enumerated().map { index, entry in
            AccountUsageObservation(
                ref: entry.0,
                isActive: index == 0,
                canSwitchTo: true,
                credentialState: .ok,
                windows: [WindowSample(kind: .session, usedPercent: entry.1, resetsAt: self.now, windowMinutes: 300)],
                measuredAt: self.now)
        }
    }

    private static let keys = ["codex-1", "codex-2", "grok-1", "opencodego"]
    private static let refs = [
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000001"),
        AccountRef(provider: .codex, source: .codexManaged, opaqueID: "00000000-0000-4000-8000-000000000002"),
        AccountRef(provider: .grok, source: .grokSystem, opaqueID: "live"),
        AccountRef(provider: .opencodego, source: .opencodegoAmbient, opaqueID: "default"),
    ]
}

private struct AnnotationUsage: UsageSource {
    let rows: [AccountUsageObservation]
    func observations() async throws -> [AccountUsageObservation] { self.rows }
}

private struct AnnotationClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

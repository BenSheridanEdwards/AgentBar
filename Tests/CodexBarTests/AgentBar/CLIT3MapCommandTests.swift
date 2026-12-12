import AgentBarBridge
import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIT3MapCommandTests {
    @Test func `t3 defaults to map and parses instance flags`() throws {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(arguments: ["t3"])
        #expect(invocation.path == ["t3", "map"])
        let request = try Fixture.request(["--instance", "codex_work", "--account", "codex-2", "--apply"])
        #expect(request.id?.rawValue == "codex_work" && request.apply)
        #expect(request.target == AccountKey(rawValue: "codex-2").map(T3InstanceTarget.account))
    }

    @Test(arguments: [
        ["--instance", "x", "--account", "codex-1", "--follows-login", "claude"],
        ["--remove"], ["--apply"], ["--instance", "a b", "--remove"],
        ["--instance", "x", "--follows-login", "grok"], ["--instance", "x", "--follows-login", "nope"],
        ["--instance", "x", "--account", "Bad Key"], ["--instance", "x"],
    ])
    func `t3 map rejects invalid argument combinations`(_ args: [String]) {
        #expect(throws: T3CommandError.invalidArguments) { try Fixture.request(args) }
    }

    @Test func `map previews without writing then applies preserving unrelated bytes`() throws {
        let f = try Fixture(); defer { f.remove() }
        let original = try Data(contentsOf: f.file.url)
        #expect(try f.run(["--instance", "codex_work", "--account", "codex-2"]).contains("Would map"))
        #expect(try Data(contentsOf: f.file.url) == original)
        #expect(!FileManager.default.fileExists(atPath: f.file.url.path + ".lock"))
        let args = ["--instance", "codex_work", "--account", "codex-2", "--apply"]
        let change = try JSONDecoder().decode(T3InstanceChange.self, from: Data(f.run(args + ["--json"]).utf8))
        #expect(change.applied && change.changed && change.before == nil && change.after?.accountKey?
            .rawValue == "codex-2")
        #expect(try f.run(args) == "codex_work unchanged")
        let saved = try String(contentsOf: f.file.url, encoding: .utf8)
        #expect(saved.contains(Fixture.unrelated) && saved.contains(Fixture.providers))
    }

    @Test func `follows login entry round trips and remove deletes only that instance`() throws {
        let f = try Fixture(map: #"{"keep": { "accountKey" : "codex-1" }}"#); defer { f.remove() }
        _ = try f.run(["--instance", "claude_main", "--follows-login", "claude", "--apply"])
        #expect(try f.run([]).contains("claude_main → follows claude login"))
        #expect(try f.run(["--json"]).contains(#""followsLogin":"claude""#))
        _ = try f.run(["--instance", "claude_main", "--remove", "--apply"])
        #expect(try String(contentsOf: f.file.url, encoding: .utf8).contains(#"{ "accountKey" : "codex-1" }"#))
        _ = try f.run(["--instance", "keep", "--remove", "--apply"])
        #expect(try !String(contentsOf: f.file.url, encoding: .utf8).contains("t3Instances"))
    }

    @Test func `unknown account key is a usage error and writes nothing`() throws {
        let f = try Fixture(); defer { f.remove() }
        let original = try Data(contentsOf: f.file.url)
        let args = ["--instance", "x", "--account", "codex-9", "--apply"]
        #expect(throws: T3CommandError.unknownAccount) { try f.run(args) }
        #expect(try Data(contentsOf: f.file.url) == original)
    }

    @Test func `invalid t3Instances entries are reported as issues and do not break other commands`() throws {
        let raw = #"{"ok":{"accountKey":"codex-1"},"bad id":{},"y":5,"#
            + #""x":{"accountKey":"codex-1","followsLogin":"claude"}}"#
        let f = try Fixture(map: raw); defer { f.remove() }
        let (map, issues) = try f.file.t3Instances()
        #expect(map.rows.map(\.instanceId) == ["ok"] && issues.count == 3)
        #expect(Set(issues.map(\.path)) == ["t3Instances.bad id", "t3Instances.x", "t3Instances.y"])
        #expect(try f.file.load().issues.allSatisfy { !$0.path.hasPrefix("t3Instances") })
        let args = ["accounts", "map", "--key", "codex-1", "--account", "codex-system:live"]
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors()).resolve(arguments: args)
        #expect(try AccountsCommandRequest(path: invocation.path, values: invocation.parsedValues)
            .mapping(in: f.file).accountKey.rawValue == "codex-1")
        for data in [nil, Data("{}".utf8)] as [Data?] {
            #expect(T3InstanceMap.parse(data).map.rows.isEmpty && T3InstanceMap.parse(data).issues.isEmpty)
        }
        let sorted = T3InstanceMap.parse(Data(#"{"z":{"followsLogin":"codex"},"a":{"accountKey":"codex-1"}}"#.utf8))
        #expect(sorted.map.rows.map(\.instanceId) == ["a", "z"])
    }

    @Test func `t3Instances that is not an object lists empty with an issue and apply refuses`() throws {
        let f = try Fixture(map: "5"); defer { f.remove() }
        let original = try Data(contentsOf: f.file.url)
        #expect(try f.run([]).hasPrefix("No T3 instances mapped.\nwarning: t3Instances"))
        let args = ["--instance", "x", "--remove", "--apply"]
        #expect(throws: AccountConfigEditError.malformedAccounts) { try f.run(args) }
        #expect(try Data(contentsOf: f.file.url) == original)
    }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file: AgentBarConfigFile
    static let providers = #"[{"id":"codex","enabled":true}]"#
    static let unrelated = #"{"number":1.000000000000000001,"nested":[true,null]}"#
    init(map: String? = nil) throws {
        self.file = AgentBarConfigFile(url: self.root.appendingPathComponent("config.json"))
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        let accounts = #"[{"accountKey":"codex-1","provider":"codex","source":{"kind":"codex-system","id":"live"}},"#
            + #"{"accountKey":"codex-2","provider":"codex","source":{"kind":"codex-managed","#
            + #""id":"00000000-0000-4000-8000-000000000002"}},"#
            + #"{"accountKey":"claude-1","provider":"claude","source":{"kind":"claude-code","id":"fixture"}}]"#
        let extra = map.map { #", "t3Instances":\#($0)"# } ?? ""
        try Data(#"{"accounts":\#(accounts),"providers":\#(Self.providers),"unrelated":\#(Self.unrelated)\#(extra)}"#
            .utf8)
            .write(to: self.file.url)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
    static func request(_ args: [String]) throws -> T3CommandRequest {
        let invocation = try Program(descriptors: CodexBarCLI.commandDescriptors())
            .resolve(arguments: ["t3", "map"] + args)
        return try T3CommandRequest(path: invocation.path, values: invocation.parsedValues)
    }

    func run(_ args: [String]) throws -> String {
        let output = CLIOutputPreferences.from(argv: args)
        return try CodexBarCLI.t3Output(request: Self.request(args), configFile: self.file, output: output)
    }
}

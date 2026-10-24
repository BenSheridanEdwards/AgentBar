import AgentBarBridge
import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIMCPCommandTests {
    @Test
    func `stdio transcript preserves protocol order API parity redaction and default switch refusal`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let transcript = await CLIMCPFixtures.exchange(
            [
                CLIMCPFixtures.initialize,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
                CLIMCPFixtures.call("list_accounts", id: 2),
                CLIMCPFixtures.call("switch_account", id: 3, arguments: CLIMCPFixtures.apply),
            ],
            world: world)
        #expect(transcript.code == 0)
        let replies = try transcript.responses()
        #expect(replies.compactMap { $0["id"] as? Int } == [0, 1, 2, 3])
        let initialized = try CLIMCPFixtures.result(#require(replies.first))
        #expect(try CLIMCPFixtures.object(initialized["serverInfo"])["name"] as? String == "agentbar")
        #expect(try CLIMCPFixtures.object(initialized["serverInfo"])["version"] as? String == "fixture")
        let list = try CLIMCPFixtures.result(#require(replies.dropFirst().first))
        #expect((list["tools"] as? [[String: Any]])?.count == 8)
        let accounts = try #require(replies.first { $0["id"] as? Int == 2 })
        let http = await world.request("/api/v1/accounts", runtime: world.runtime())
        #expect(http.status == .ok)
        #expect(try CLIMCPFixtures.body(accounts) == http.body)
        let structured = try CLIMCPFixtures.result(accounts)["structuredContent"]
        #expect(try JSONSerialization.data(
            withJSONObject: #require(structured),
            options: [.sortedKeys, .withoutEscapingSlashes]) == http.body)
        let refused = try #require(replies.last)
        #expect(try CLIMCPFixtures.result(refused)["isError"] as? Bool == true)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: CLIMCPFixtures.body(refused))
        #expect(error.error == "insufficient-scope")
        #expect(error.requiredScope == "accounts:switch")
        #expect(transcript.stderr.split(separator: "\n").count == 1)
        #expect(!transcript.stderr.isEmpty)
        let output = try #require(String(bytes: transcript.stdout, encoding: .utf8))
        for marker in ["fixture.person@example.test", "/Users/fixture-user", world.root.path] {
            #expect(!output.contains(marker))
        }
        #expect(!FileManager.default.fileExists(atPath: world.paths.leases.path))
        #expect(!FileManager.default.fileExists(atPath: world.paths.audit.path))
    }

    @Test(arguments: ["flag", "config", "deny", "read-only"])
    func `startup grants honor flag precedence and read only restrictions`(source: String) async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        try AgentBarConfigFile(url: world.configURL).update {
            $0["mcp"] = Data((source == "flag" ? #"{"allowSwitch":false}"# : #"{"allowSwitch":true}"#).utf8)
        }
        let backend = try CLIMCPSwitchBackend(world: world)
        let flag = ["flag": "--allow-switch", "deny": "--no-allow-switch", "read-only": "--read-only"][source]
        let output = CLIMCPCapture()
        let code = await CLIMCPCommand.serve(
            values: ["mcp"] + (flag.map { [$0] } ?? []),
            input: CLIMCPFixtures.input([
                CLIMCPFixtures.initialize,
                CLIMCPFixtures.call("switch_account", id: 1, arguments: CLIMCPFixtures.apply),
            ]),
            write: { await output.write($0) },
            stderr: { await output.diagnose($0) },
            dependencies: .init(
                makeBackend: { _ in backend },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        let transcript = await output.transcript(code: code)
        #expect(code == 0)
        let result = try #require(transcript.responses().last)
        let enabled = source == "flag" || source == "config"
        #expect(try CLIMCPFixtures.result(result)["isError"] as? Bool == !enabled)
        if enabled {
            let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: CLIMCPFixtures.body(result))
            #expect(switched.applied)
            #expect(switched.env?.CODEX_HOME == world.root.appendingPathComponent("switch-home").path)
            #expect(switched.lease != nil)
        } else {
            let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: CLIMCPFixtures.body(result))
            #expect(error.requiredScope == "accounts:switch")
        }
    }

    @Test(arguments: [
        ["--read-only", "--allow-switch"], ["--allow-switch", "--no-allow-switch"], ["--bogus"],
        ["--refresh-interval", "nan"], ["--refresh-interval", "inf"], ["--refresh-interval", "-1"],
        ["--refresh-interval", "abc"], ["--refresh-interval"],
        ["--refresh-interval", "10", "--refresh-interval", "20"], ["unexpected"], ["--json"],
    ])
    func `invalid arguments exit usage without protocol output or loading config`(flags: [String]) async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let output = CLIMCPCapture()
        let sideEffect = world.root.appendingPathComponent("unexpected-config-read")
        let code = await CLIMCPCommand.serve(
            values: ["mcp"] + flags,
            input: CLIMCPFixtures.input([CLIMCPFixtures.initialize]),
            write: { await output.write($0) },
            stderr: { await output.diagnose($0) },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: {
                    try Data().write(to: sideEffect)
                    return try AgentBarConfigFile.load(url: world.configURL)
                }))
        let transcript = await output.transcript(code: code)
        #expect(code == 64)
        #expect(transcript.stdout.isEmpty)
        #expect(!transcript.stderr.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sideEffect.path))
    }

    @Test
    func `malformed config returns a tool error while ping and EOF remain available`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        try Data("{fixture.person@example.test /Users/fixture-user".utf8).write(to: world.configURL)
        let transcript = await CLIMCPFixtures.exchange(
            [
                CLIMCPFixtures.initialize, CLIMCPFixtures.call("list_accounts", id: 1),
                #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
            ],
            world: world)
        #expect(transcript.code == 0)
        let replies = try transcript.responses()
        #expect(replies.count == 3)
        let failed = try #require(replies.first { $0["id"] as? Int == 1 })
        #expect(try CLIMCPFixtures.result(failed)["isError"] as? Bool == true)
        #expect(try AgentBarJSON.decoder().decode(
            ErrorDTO.self,
            from: CLIMCPFixtures.body(failed)).error == "config-unavailable")
        #expect(try CLIMCPFixtures.result(#require(replies.last)).isEmpty)
        #expect(transcript.stderr.split(separator: "\n").count == 2)
        let stdout = try #require(String(bytes: transcript.stdout, encoding: .utf8))
        for marker in ["fixture.person", "/Users/fixture-user", world.root.path] {
            #expect(!stdout.contains(marker))
            #expect(!transcript.stderr.contains(marker))
        }
    }

    @Test
    func `output failure after initialize exits IO error without an extra protocol response`() async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let output = CLIMCPCapture()
        let code = await CLIMCPCommand.serve(
            values: ["mcp"],
            input: CLIMCPFixtures.input([
                CLIMCPFixtures.initialize, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
            ]),
            write: { data in
                if await output.transcript(code: 0).stdout.isEmpty { await output.write(data) } else {
                    throw CocoaError(.fileWriteUnknown)
                }
            },
            stderr: { await output.diagnose($0) },
            dependencies: .init(
                makeBackend: { CLIMCPFixtures.backend(world, interval: $0) },
                loadConfig: { try AgentBarConfigFile.load(url: world.configURL) }))
        let transcript = await output.transcript(code: code)
        #expect(code == 74)
        #expect(try transcript.responses().count == 1)
        #expect(transcript.stderr.split(separator: "\n").count == 2)
    }

    @Test(arguments: [[], ["--refresh-interval", "0"], ["--refresh-interval", "0.5"]])
    func `usage refresh interval controls the observations returned to consecutive calls`(
        flags: [String]) async throws
    {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let transcript = await CLIMCPFixtures.exchange(
            [
                CLIMCPFixtures.initialize, CLIMCPFixtures.call("get_usage", id: 1),
                CLIMCPFixtures.call("get_usage", id: 2),
            ],
            world: world,
            values: ["mcp"] + flags,
            usage: CLIMCPChangingUsage())
        #expect(transcript.code == 0)
        let replies = try transcript.responses()
        let first = try CLIMCPFixtures.body(#require(replies.first { $0["id"] as? Int == 1 }))
        let second = try CLIMCPFixtures.body(#require(replies.last))
        #expect(try CLIMCPFixtures.result(#require(replies.last))["isError"] as? Bool == false)
        #expect((first == second) == (flags.last != "0"))
    }

    @Test(arguments: [false, true])
    func `read only removes agent writes while the default grant registers agents`(readOnly: Bool) async throws {
        let world = try ServeAPIWorld()
        defer { world.remove() }
        let transcript = await CLIMCPFixtures.exchange(
            [
                CLIMCPFixtures.initialize,
                CLIMCPFixtures.call(
                    "register_agent",
                    id: 1,
                    arguments:
                    #"{"id":"worker","name":"Fixture","origin":"mcp-test","role":"executor","executor":null}"#),
            ],
            world: world,
            values: ["mcp"] + (readOnly ? ["--read-only"] : []))
        #expect(transcript.code == 0)
        let response = try #require(transcript.responses().last)
        #expect(try CLIMCPFixtures.result(response)["isError"] as? Bool == readOnly)
        let records = try await world.cliRuntime().registry.list(includeStale: false)
        #expect(records.map(\.id.rawValue) == (readOnly ? [] : ["worker"]))
        if readOnly {
            #expect(try AgentBarJSON.decoder().decode(
                ErrorDTO.self,
                from: CLIMCPFixtures.body(response)).requiredScope == "agents:write")
        }
    }
}

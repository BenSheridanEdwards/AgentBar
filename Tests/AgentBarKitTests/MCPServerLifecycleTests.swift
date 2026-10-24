import Foundation
import Testing
@testable import AgentBarKit

struct MCPServerLifecycleTests {
    private static let malformedInputs: [Data] = [
        Data("{".utf8), Data([0xFF]), Data([0x00]),
        Data([0xEF, 0xBB, 0xBF]) + Data("{}".utf8), Data("{} trailing".utf8),
        Data((String(repeating: "[", count: 17) + "0" + String(repeating: "]", count: 17)).utf8),
    ]

    @Test(arguments: ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"])
    func `initialize echoes supported versions and advertises only tools`(_ version: String) async throws {
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(version)"}}"#,
        ])
        let response = try #require(responses.first)
        #expect(response["id"] as? Int == 1)
        let result = try MCPFixtures.object(response["result"])
        #expect(result["protocolVersion"] as? String == version)
        #expect(try NSDictionary(dictionary: MCPFixtures.object(result["capabilities"])) ==
            NSDictionary(dictionary: ["tools": ["listChanged": false]]))
        let info = try MCPFixtures.object(result["serverInfo"])
        #expect(info["name"] as? String == "agentbar")
        #expect(info["version"] as? String == "1.2.3-fixture")
        #expect(info["title"] as? String == (version >= "2025-06-18" ? "Agent Bar" : nil))
        #expect(result["instructions"] as? String == "Agent Bar fixture.")
    }

    @Test(arguments: ["1999-01-01", "2099-01-01"])
    func `unsupported versions negotiate latest and missing app version uses development fallback`(
        _ version: String) async throws
    {
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(version)"}}"#,
        ], server: MCPFixtures.server(appVersion: nil))
        let result = try MCPFixtures.object(#require(responses.first)["result"])
        #expect(result["protocolVersion"] as? String == "2025-11-25")
        #expect(try MCPFixtures.object(result["serverInfo"])["version"] as? String == "0.0.0-dev")
    }

    @Test(arguments: ["null", "[]", "{}", #"{"protocolVersion":42}"#, #"{"protocolVersion":null}"#])
    func `invalid initialize params can be corrected without restarting`(_ params: String) async throws {
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":\#(params)}"#,
            MCPFixtures.initialize,
        ])
        #expect(responses.count == 2)
        try MCPFixtures.expectError(#require(responses.first), code: -32602)
        #expect(try #require(responses.last)["result"] != nil)
    }

    @Test
    func `second initialize is refused and retains the first negotiated version`() async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize.replacingOccurrences(of: "2025-11-25", with: "2024-11-05"),
            MCPFixtures.initialize.replacingOccurrences(of: #""id":0"#, with: #""id":1"#),
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ])
        try MCPFixtures.expectError(responses[1], code: -32600)
        let tools = try #require(MCPFixtures.object(responses[2]["result"])["tools"] as? [[String: Any]])
        #expect(tools.first?["description"] as? String == "2024-11-05")
    }

    @Test(arguments: ["tools/list", "tools/call"])
    func `tools require initialize but not the initialized notification`(_ method: String) async throws {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"name":"fixture_tool"}}"#
        let responses = try await MCPFixtures.exchange([request, MCPFixtures.initialize, request])
        #expect(responses.count == 3)
        try MCPFixtures.expectError(responses[0], code: -32600)
        #expect(responses[2]["result"] != nil)
    }

    @Test(arguments: [
        #""request-id""#,
        "0",
        "-42",
        "9007199254740993",
        "9223372036854775807",
        "-9223372036854775808",
        #""line\nbreak""#,
        "\"" + String(repeating: "é", count: 64) + "\"",
    ])
    func `ping echoes string and integer ids exactly before and after initialize`(_ id: String) async throws {
        let request = #"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#
        let responses = try await MCPFixtures.exchange([request, MCPFixtures.initialize, request])
        let expected = try JSONSerialization.jsonObject(with: Data(id.utf8), options: .fragmentsAllowed)
        for response in [responses[0], responses[2]] {
            #expect(try NSDictionary(dictionary: ["id": #require(response["id"])]) ==
                NSDictionary(dictionary: ["id": expected]))
            #expect(try MCPFixtures.object(response["result"]).isEmpty)
        }
    }

    @Test
    func `notifications and client responses never reply or initialize the server`() async throws {
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            #"{"jsonrpc":"2.0","method":"unknown/notification"}"#,
            #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"fixture_tool"}}"#,
            #"{"jsonrpc":"2.0","id":8,"result":{}}"#,
            #"{"jsonrpc":"2.0","id":9,"error":{"code":-32601,"message":"ignored"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#,
            #"{"jsonrpc":"2.0","method":"unknown/notification"}"#,
        ])
        #expect(responses.count == 2)
        try MCPFixtures.expectError(#require(responses.first), code: -32600)
        #expect(try #require(responses.last)["id"] as? Int == 0)
    }

    @Test
    func `client error responses with null ids are ignored without a response loop`() async throws {
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
        ])
        #expect(responses.count == 1)
        #expect(try #require(responses.last)["id"] as? Int == 1)
        #expect(try #require(responses.last)["result"] != nil)
    }

    @Test(arguments: ["resources/list", "prompts/list", "logging/setLevel", "bogus/method"])
    func `unsupported methods return method not found before and after initialize`(_ method: String) async throws {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)"}"#
        let responses = try await MCPFixtures.exchange([request, MCPFixtures.initialize, request])
        try MCPFixtures.expectError(responses[0], code: -32601)
        try MCPFixtures.expectError(responses[2], code: -32601)
    }

    @Test(arguments: Self.malformedInputs)
    func `malformed encoding JSON and depth return parse errors and keep serving`(_ input: Data) async throws {
        let (exit, lines) = await MCPFixtures.transcript([
            input + Data([0x0A]), Data(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#.utf8) + Data([0x0A]),
        ])
        #expect(exit == .eof)
        #expect(lines.count == 2)
        try MCPFixtures.expectError(MCPFixtures.response(#require(lines.first)), code: -32700, id: "null")
        #expect(try MCPFixtures.response(#require(lines.last))["id"] as? Int == 2)
    }

    @Test(arguments: [#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#, "[]", "null", "true", "42", #""text""#])
    func `batches and non object envelopes are invalid requests`(_ request: String) async throws {
        let responses = try await MCPFixtures.exchange([request])
        try MCPFixtures.expectError(#require(responses.first), code: -32600, id: "null")
    }

    @Test(arguments: [
        "null",
        "1.5",
        "1.0",
        "1e0",
        "true",
        "{}",
        "[]",
        "1e400",
        "\"" + String(repeating: "é", count: 65) + "\"",
    ])
    func `invalid ids are refused with a null response id`(_ id: String) async throws {
        let responses = try await MCPFixtures.exchange([#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#])
        try MCPFixtures.expectError(#require(responses.first), code: -32600, id: "null")
    }

    @Test(arguments: [
        #"{"jsonrpc":"1.0","id":1,"method":"ping"}"#,
        #"{"id":1,"method":"ping"}"#,
        #"{"jsonrpc":"2.0","id":1}"#,
        #"{"jsonrpc":"2.0","id":1,"method":42}"#,
        #"{"jsonrpc":"2.0","id":1,"method":"\#(String(repeating: "é", count: 65))"}"#,
    ])
    func `invalid envelope echoes an otherwise valid id`(_ request: String) async throws {
        let responses = try await MCPFixtures.exchange([request])
        try MCPFixtures.expectError(#require(responses.first), code: -32600)
    }

    @Test
    func `method byte limit and depth limit include their exact boundaries`() async throws {
        let depth16 = String(repeating: "[", count: 15) + "0" + String(repeating: "]", count: 15)
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"\#(String(repeating: "é", count: 64))"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping","extra":\#(depth16)}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"ping","extra":"[\"\\[[[[[[[[[[[[[[[[[[[[[[[[["}"#,
        ])
        try MCPFixtures.expectError(responses[0], code: -32601)
        #expect(responses[1]["result"] != nil)
        #expect(responses[2]["result"] != nil)
    }

    @Test(arguments: [
        "null",
        "[]",
        "42",
        "{}",
        #"{"name":42}"#,
        #"{"name":"fixture_tool","arguments":[]}"#,
        #"{"name":"fixture_tool","arguments":null}"#,
        #"{"name":"fixture_tool","arguments":true}"#,
    ])
    func `tool call protocol params must name a tool and use object arguments`(_ params: String) async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":\#(params)}"#,
        ])
        try MCPFixtures.expectError(#require(responses.last), code: -32602)
    }

    @Test(arguments: ["initialize", "tools/call"])
    func `required params cannot be omitted`(_ method: String) async throws {
        let prefix = method == "tools/call" ? [MCPFixtures.initialize] : []
        let responses = try await MCPFixtures.exchange(prefix + [
            #"{"jsonrpc":"2.0","id":1,"method":"\#(method)"}"#,
        ])
        try MCPFixtures.expectError(#require(responses.last), code: -32602)
    }

    @Test
    func `protocol version strings use the shared API string bound`() async throws {
        let version = String(repeating: "a", count: 48 * 1024 + 1)
        let responses = try await MCPFixtures.exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(version)"}}"#,
            MCPFixtures.initialize,
        ])
        try MCPFixtures.expectError(responses[0], code: -32602)
        #expect(responses[1]["result"] != nil)
    }

    @Test
    func `tool errors stay tool results with isError instead of JSON RPC errors`() async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fixture_error"}}"#,
        ])
        let response = try #require(responses.last)
        #expect(response["error"] == nil)
        let result = try MCPFixtures.object(response["result"])
        #expect(result["isError"] as? Bool == true)
        #expect(result["structuredContent"] == nil)
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == #"{"error":"unknown-agent","schemaVersion":1}"#)
    }

    @Test(arguments: ["null", "false", "0", #""next""#])
    func `tools list has no pagination and refuses non null cursors`(_ cursor: String) async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"cursor":\#(cursor),"ignored":true}}"#,
        ])
        let response = try #require(responses.last)
        if cursor == "null" {
            let result = try MCPFixtures.object(response["result"])
            #expect(result["nextCursor"] == nil)
            #expect((result["tools"] as? [Any])?.count == 1)
        } else {
            try MCPFixtures.expectError(response, code: -32602)
        }
    }

    @Test(arguments: ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"])
    func `tool list and calls use the negotiated version and preserve arguments`(_ version: String) async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize.replacingOccurrences(of: "2025-11-25", with: version),
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"fixture_tool","# +
                #""arguments":{"text":"a\nb","number":3},"_meta":{},"task":{}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"fixture_tool"}}"#,
        ])
        let tools = try #require(MCPFixtures.object(responses[1]["result"])["tools"] as? [[String: Any]])
        #expect(tools.first?["name"] as? String == "fixture_tool")
        #expect(tools.first?["description"] as? String == version)
        #expect(try NSDictionary(dictionary: MCPFixtures.object(tools.first?["inputSchema"])) ==
            NSDictionary(dictionary: ["type": "object", "additionalProperties": false]))
        for (index, expected) in [(2, ["text": "a\nb", "number": 3] as [String: Any]), (3, [:])] {
            let result = try MCPFixtures.object(responses[index]["result"])
            #expect(result["isError"] as? Bool == false)
            let content = try #require(result["content"] as? [[String: Any]])
            let text = try #require(content.first?["text"] as? String)
            let payload = try MCPFixtures.object(JSONSerialization.jsonObject(with: Data(text.utf8)))
            #expect(payload["version"] as? String == version)
            #expect(try NSDictionary(dictionary: MCPFixtures.object(payload["arguments"])) ==
                NSDictionary(dictionary: expected))
        }
    }

    @Test(arguments: ["missing_tool", String(repeating: "é", count: 32), String(repeating: "é", count: 33)])
    func `unknown tool errors echo only bounded names`(_ name: String) async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)"}}"#,
        ])
        let response = try #require(responses.last)
        try MCPFixtures.expectError(response, code: -32602)
        let message = try #require(MCPFixtures.object(response["error"])["message"] as? String)
        #expect(message.contains(name) == (name.utf8.count <= 64))
    }

    @Test(arguments: ["fixture@example.test", "/Users/fixture-user/private", "sk-abcdefghijklmnopqrstuvwx"])
    func `unknown tool diagnostics scrub identity markers`(_ name: String) async throws {
        let (exit, lines) = await MCPFixtures.transcript([
            Data((MCPFixtures.initialize + "\n").utf8),
            Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)"}}"#.utf8) + Data([10]),
        ])
        #expect(exit == .eof)
        let line = try #require(lines.last)
        try MCPFixtures.expectError(MCPFixtures.response(line), code: -32602)
        #expect(try !#require(String(bytes: line, encoding: .utf8)).contains(name))
    }

    @Test
    func `oversized lines report the cap once then resume queued requests`() async throws {
        let (exit, lines) = await MCPFixtures.transcript([
            Data(repeating: 0x61, count: 1_048_576), Data(repeating: 0x61, count: 42),
            Data("more discarded\n".utf8), Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8),
        ])
        #expect(exit == .eof)
        #expect(lines.count == 2)
        let error = try MCPFixtures.response(#require(lines.first))
        try MCPFixtures.expectError(error, code: -32600, id: "null")
        #expect(try MCPFixtures.object(MCPFixtures.object(error["error"])["data"])["maxBytes"] as? Int == 1_048_576)
        #expect(try MCPFixtures.response(#require(lines.last))["result"] != nil)
    }

    @Test(arguments: [0, 1], ["\n", "\r\n"])
    func `line cap accepts exactly one MiB and rejects one extra byte for either line ending`(
        _ extraBytes: Int, _ ending: String) async throws
    {
        let maxBytes = 1_048_576
        var payload = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        payload.append(Data(repeating: 0x20, count: maxBytes + extraBytes - payload.count))
        let next = Data((#"{"jsonrpc":"2.0","id":2,"method":"ping"}"# + ending).utf8)
        for fragmented in [false, true] {
            let chunks = fragmented
                ? [payload] + ending.utf8.map { Data([$0]) } + [next]
                : [payload + Data(ending.utf8) + next]
            let (exit, lines) = await MCPFixtures.transcript(chunks)
            #expect(exit == .eof)
            #expect(lines.count == 2)
            let first = try MCPFixtures.response(#require(lines.first))
            if extraBytes == 0 {
                #expect(first["id"] as? Int == 1)
                #expect(try MCPFixtures.object(first["result"]).isEmpty)
            } else {
                try MCPFixtures.expectError(first, code: -32600, id: "null")
                #expect(try MCPFixtures
                    .object(MCPFixtures.object(first["error"])["data"])["maxBytes"] as? Int == maxBytes)
            }
            let last = try MCPFixtures.response(#require(lines.last))
            #expect(last["id"] as? Int == 2)
            #expect(try MCPFixtures.object(last["result"]).isEmpty)
        }
    }

    @Test
    func `line cap also applies to direct handle callers`() async throws {
        let response = await MCPFixtures.server().handle(line: Data(repeating: 0x20, count: 1_048_577))
        try MCPFixtures.expectError(MCPFixtures.response(#require(response) + Data([10])), code: -32600, id: "null")
    }

    @Test
    func `run drains chunked requests and trailing fragments in order with JSON only output`() async throws {
        let transcript = " \t\r\n" + MCPFixtures.initialize + "\r\n" +
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"# + "\n" +
            #"{"jsonrpc":"2.0","id":"list","method":"tools/list"}"# + "\n" +
            #"{"jsonrpc":"2.0","id":"ping","method":"ping"}"#
        let data = Data(transcript.utf8)
        let chunks = stride(from: 0, to: data.count, by: 7).map { Data(data[$0..<min($0 + 7, data.count)]) }
        let (exit, lines) = await MCPFixtures.transcript(chunks)
        #expect(exit == .eof)
        #expect(lines.count == 3)
        let responses = try lines.map(MCPFixtures.response)
        #expect(responses[0]["id"] as? Int == 0)
        #expect(responses[1]["id"] as? String == "list")
        #expect(responses[2]["id"] as? String == "ping")
    }

    @Test
    func `empty input exits at EOF with no output`() async {
        let (exit, lines) = await MCPFixtures.transcript([])
        #expect(exit == .eof)
        #expect(lines.isEmpty)
    }

    @Test
    func `writer failure returns output closed and stops writing queued responses`() async {
        let input = AsyncStream<Data> { continuation in
            continuation.yield(Data((MCPFixtures.initialize + "\n" + MCPFixtures.initialize + "\n").utf8))
            continuation.finish()
        }
        let output = MCPFixtureOutput()
        let exit = await MCPFixtures.server().run(input: input) { line in
            await output.append(line)
            throw CocoaError(.fileWriteUnknown)
        }
        #expect(exit == .outputClosed)
        #expect(await output.lines.count == 1)
    }

    @Test(arguments: ["tools/list", "tools/call"])
    func `encoding failures return internal error without closing the session`(_ method: String) async throws {
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize,
            #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"name":"fixture_tool"}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ], server: MCPFixtures.server(tools: MCPUnencodableTools()))
        try MCPFixtures.expectError(responses[1], code: -32603)
        #expect(responses[2]["result"] != nil)
    }
}

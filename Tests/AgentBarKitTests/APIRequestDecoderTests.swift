import AgentBarKit
import Foundation
import Testing

struct APIRequestDecoderTests {
    private static let limit = 64 * 1024
    private static let utf16Body = Data(#"{"agentId":"worker"}"#.utf8.flatMap { [$0, 0] })

    @Test(arguments: ["foo", "planner.foo", "executor.foo", "current.foo"])
    func `registration refuses unknown keys at every object path`(_ path: String) throws {
        var object: [String: Any] = ["name": "Worker", "origin": "Fixture", "role": "executor", "executor": NSNull()]
        let parts = path.split(separator: ".").map(String.init)
        if parts.count == 1 {
            object[path] = "ignored"
        } else {
            object[parts[0]] = ["provider": "codex", "model": "fixture-model", "foo": true]
            if parts[0] == "current" { object[parts[0]] = ["provider": "codex", "foo": true] }
        }
        let body = try JSONSerialization.data(withJSONObject: object)
        Self.expectInvalid(RegisterAgentRequest.self, body, detail: "\(path): unknown-key")
    }

    @Test
    func `all request kinds refuse unknown keys`() {
        let body = Data(#"{"agentId":"worker","foo":true}"#.utf8)
        Self.expectInvalid(HeartbeatRequest.self, body, detail: "foo: unknown-key")
        Self.expectInvalid(UnregisterAgentRequest.self, body, detail: "foo: unknown-key")
        Self.expectInvalid(SwitchRequest.self, body, detail: "foo: unknown-key")
    }

    @Test
    func `depth seven is refused before decoding unknown fields`() {
        let body = Data(#"{"foo":[[[[[{}]]]]]}"#.utf8)
        Self.expectInvalid(SwitchRequest.self, body, detail: "body: too-deep")
    }

    @Test(arguments: [
        Data("[]".utf8),
        Data([0xEF, 0xBB, 0xBF]) + Data(#"{"agentId":"worker"}"#.utf8),
        Data(#"{"agentId":"worker","reason":""#.utf8) + Data([0xFF]) + Data(#""}"#.utf8),
        Data(#"{"agentId":"worker"}x"#.utf8),
        Self.utf16Body,
    ])
    func `non object BOM invalid UTF8 and trailing garbage are refused`(_ body: Data) {
        Self.expectInvalid(SwitchRequest.self, body)
    }

    @Test
    func `body at the cap is accepted and one extra byte is payload too large`() throws {
        var body = Data(#"{"agentId":"worker"}"#.utf8)
        body.append(Data(repeating: 0x20, count: Self.limit - body.count))
        #expect(try APIRequestDecoder.decode(SwitchRequest.self, from: body, maxBytes: Self.limit).agentId == "worker")
        body.append(0x20)
        do {
            _ = try APIRequestDecoder.decode(SwitchRequest.self, from: body, maxBytes: Self.limit)
            Issue.record("Oversized request was accepted")
        } catch {
            #expect(error.httpStatus == 413)
            #expect(error.dto.error == "payload-too-large")
            #expect(error.dto.schemaVersion == 1)
            #expect(!error.retryable)
        }
    }

    @Test(arguments: ["x", "é"])
    func `strings over forty eight KiB are refused before field validation`(_ character: String) throws {
        let value = String(repeating: character, count: 48 * 1024 / character.utf8.count + 1)
        let body = try AgentBarJSON.encoder().encode(SwitchRequest(agentId: "worker", reason: value))
        Self.expectInvalid(SwitchRequest.self, body, detail: "reason: string-too-long")
    }

    @Test(arguments: [#""yes""#, "1", "{}", "[]"])
    func `apply must be a JSON boolean`(_ value: String) {
        Self.expectInvalid(SwitchRequest.self, Data("{\"agentId\":\"worker\",\"apply\":\(value)}".utf8))
    }

    @Test(arguments: ["Bad Id", String(repeating: "a", count: 49)])
    func `agent identifiers are bounded on every request`(_ value: String) throws {
        let body = try AgentBarJSON.encoder().encode(["agentId": value])
        Self.expectInvalid(SwitchRequest.self, body, detail: "agentId: pattern")
        Self.expectInvalid(HeartbeatRequest.self, body, detail: "agentId: pattern")
        Self.expectInvalid(UnregisterAgentRequest.self, body, detail: "agentId: pattern")
    }

    @Test(arguments: [String(repeating: "a", count: 33), "Bad Target", "codex_1", ""])
    func `switch targets must be account keys`(_ value: String) throws {
        let body = try AgentBarJSON.encoder().encode(SwitchRequest(agentId: "worker", target: value))
        Self.expectInvalid(SwitchRequest.self, body, detail: "target: pattern")
    }

    @Test(arguments: ["recommended", "codex-1", String(repeating: "a", count: 32)])
    func `valid switch requests preserve fields and omitted apply`(_ target: String) throws {
        let request = SwitchRequest(agentId: String(repeating: "a", count: 48), target: target)
        let decoded = try APIRequestDecoder.decode(
            SwitchRequest.self, from: AgentBarJSON.encoder().encode(request), maxBytes: Self.limit)
        #expect(decoded == request)
        #expect(decoded.apply == nil)
    }

    @Test(arguments: [" worker ", "worker\u{0000}"])
    func `switch identifiers must match the raw pattern before sanitization`(_ value: String) throws {
        let body = try AgentBarJSON.encoder().encode(SwitchRequest(agentId: value))
        Self.expectInvalid(SwitchRequest.self, body, detail: "agentId: pattern")
    }

    @Test(arguments: [" codex-1 ", "codex-1\u{0000}", String(repeating: " ", count: 33) + "recommended"])
    func `switch targets must match the raw pattern before sanitization`(_ value: String) throws {
        let body = try AgentBarJSON.encoder().encode(SwitchRequest(agentId: "worker", target: value))
        Self.expectInvalid(SwitchRequest.self, body, detail: "target: pattern")
    }

    @Test(arguments: ["target", "provider", "role", "scope", "apply", "overrideFloor", "reason", "allowInUse"])
    func `optional switch fields cannot be null`(_ field: String) {
        let body = Data("{\"agentId\":\"worker\",\"\(field)\":null}".utf8)
        Self.expectInvalid(SwitchRequest.self, body)
    }

    @Test(arguments: ["id", "pid", "handoffFrom"])
    func `non nullable registration fields cannot be null`(_ field: String) {
        let body = Data((#"{"name":"Worker","origin":"Fixture","role":"executor","executor":null,"#
                + "\"\(field)\":null}").utf8)
        Self.expectInvalid(RegisterAgentRequest.self, body)
    }

    @Test
    func `brackets escaped quotes and backslashes inside strings do not count as depth`() throws {
        let request = SwitchRequest(agentId: "worker", reason: #"[[[[[[[ { \" \\ } ]]]]]]]"#)
        let decoded = try APIRequestDecoder.decode(
            SwitchRequest.self, from: AgentBarJSON.encoder().encode(request), maxBytes: Self.limit)
        #expect(decoded == request)
    }

    @Test
    func `registration and heartbeat preserve valid slots and null updates`() throws {
        let registration = RegisterAgentRequest(
            name: "Worker",
            origin: "Fixture",
            role: .executor,
            executor: ModelSlotRequest(model: "fixture-model", provider: .codex, accountKey: "codex-1"),
            id: "worker",
            avatar: "🤖",
            currentTask: "Task",
            planner: ModelSlotRequest(model: "fixture-planner", provider: .claude),
            current: CurrentAccountRequest(provider: .codex, accountKey: "codex-1"),
            pid: 42,
            handoffFrom: "previous")
        #expect(try APIRequestDecoder.decode(
            RegisterAgentRequest.self, from: AgentBarJSON.encoder().encode(registration), maxBytes: Self.limit)
            == registration)
        let heartbeat = HeartbeatRequest(agentId: "worker", currentTask: .some(nil), executor: .some(nil))
        #expect(try APIRequestDecoder.decode(
            HeartbeatRequest.self, from: AgentBarJSON.encoder().encode(heartbeat), maxBytes: Self.limit) == heartbeat)
        #expect(try APIRequestDecoder.decode(
            UnregisterAgentRequest.self, from: Data(#"{"agentId":"worker"}"#.utf8), maxBytes: Self.limit)
            == UnregisterAgentRequest(agentId: "worker"))
    }

    @Test
    func `existing registration and switch field limits apply during decoding`() throws {
        let registration = RegisterAgentRequest(
            name: String(repeating: "n", count: 65),
            origin: "Fixture",
            role: .executor,
            executor: nil)
        try Self.expectInvalid(
            RegisterAgentRequest.self,
            AgentBarJSON.encoder().encode(registration),
            detail: "name: too-long")
        let heartbeat = HeartbeatRequest(agentId: "worker", current: .some(.init(provider: .codex, accountKey: "Bad")))
        try Self.expectInvalid(
            HeartbeatRequest.self,
            AgentBarJSON.encoder().encode(heartbeat),
            detail: "current.accountKey: pattern")
        let request = SwitchRequest(agentId: "worker", reason: String(repeating: "x", count: 201))
        try Self.expectInvalid(SwitchRequest.self, AgentBarJSON.encoder().encode(request), detail: "reason: too-long")
    }

    private static func expectInvalid(
        _ type: (some StrictRequest).Type,
        _ body: Data,
        detail: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation)
    {
        do {
            _ = try APIRequestDecoder.decode(type, from: body, maxBytes: self.limit)
            Issue.record("Invalid request was accepted", sourceLocation: sourceLocation)
        } catch {
            #expect(error.httpStatus == 400, sourceLocation: sourceLocation)
            #expect(error.dto.schemaVersion == 1, sourceLocation: sourceLocation)
            #expect(error.dto.error == "invalid-request", sourceLocation: sourceLocation)
            if let detail { #expect(error.dto.detail == detail, sourceLocation: sourceLocation) }
        }
    }
}

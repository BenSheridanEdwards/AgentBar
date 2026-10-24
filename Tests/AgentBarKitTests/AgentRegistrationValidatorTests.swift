import AgentBarKit
import Foundation
import Testing

struct AgentRegistrationValidatorTests {
    @Test(arguments: [
        "name", "origin", "planner.model", "executor.model", "id", "handoffFrom",
        "planner.accountKey", "executor.accountKey", "current.accountKey", "current.accountId",
    ])
    func `raw short fields are byte bounded before sanitizing`(_ field: String) {
        for raw in [String(repeating: "\u{0000}", count: 1025), String(repeating: "é", count: 513)] {
            var request = Self.request()
            Self.setRaw(raw, field: field, request: &request)
            #expect(throws: RegistrationIssue.invalid(field: field, code: "too-long")) {
                try AgentRegistrationValidator.validate(request)
            }
            var heartbeat = HeartbeatRequest(agentId: "exec-1")
            switch field {
            case "id": heartbeat.agentId = raw
            case "planner.model", "planner.accountKey": heartbeat.planner = .some(request.planner)
            case "executor.model", "executor.accountKey": heartbeat.executor = .some(request.executor)
            case "current.accountKey", "current.accountId": heartbeat.current = .some(request.current)
            default: continue
            }
            #expect(throws: RegistrationIssue.invalid(field: field == "id" ? "agentId" : field, code: "too-long")) {
                try AgentRegistrationValidator.validate(heartbeat)
            }
        }
    }

    @Test(arguments: ["name", "origin", "planner.model", "executor.model", "id", "handoffFrom", "current.accountKey"])
    func `raw short field cap is inclusive`(_ field: String) throws {
        var request = Self.request()
        Self.setRaw("a" + String(repeating: "\u{0000}", count: 1023), field: field, request: &request)
        _ = try AgentRegistrationValidator.validate(request)
    }

    @Test(arguments: [String(repeating: "\u{0000}", count: 4097), String(repeating: "é", count: 2049)])
    func `raw tasks are byte bounded before normalization or truncation`(_ raw: String) {
        var request = Self.request()
        request.currentTask = raw
        #expect(throws: RegistrationIssue.invalid(field: "currentTask", code: "too-long")) {
            try AgentRegistrationValidator.validate(request)
        }
        #expect(throws: RegistrationIssue.invalid(field: "currentTask", code: "too-long")) {
            try AgentRegistrationValidator.validate(HeartbeatRequest(agentId: "exec-1", currentTask: .some(raw)))
        }
    }

    @Test(arguments: [String(repeating: "x", count: 4096), String(repeating: "é", count: 2048)])
    func `tasks at the raw byte cap truncate to one hundred forty scalars`(_ raw: String) throws {
        var request = Self.request()
        request.currentTask = raw
        let expected = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(139))) + "…"
        #expect(try AgentRegistrationValidator.validate(request).currentTask == expected)
        let heartbeat = try AgentRegistrationValidator.validate(HeartbeatRequest(
            agentId: "exec-1", currentTask: .some(raw)))
        #expect(heartbeat.currentTask == .some(expected))
    }

    @Test
    func `registration checks raw avatar bytes before stripping controls`() {
        var request = Self.request()
        request.avatar = String(repeating: "\u{0000}", count: 43801)
        #expect(throws: RegistrationIssue.invalid(field: "avatar", code: "avatar-too-long")) {
            try AgentRegistrationValidator.validate(request)
        }
    }

    @Test(arguments: [
        (String(repeating: "a", count: 128), nil),
        (String(repeating: "a", count: 129), "too-long"),
        ("", "pattern"), ("a b", "pattern"), ("a\tb", "pattern"), ("aéb", "pattern"),
        ("a\u{001B}b", "pattern"), (" account ", "pattern"), ("a\u{202E}b", "pattern"),
    ] as [(String, String?)])
    func `account identifiers require bounded printable ASCII without whitespace`(
        _ raw: String,
        _ code: String?) throws
    {
        var request = Self.request()
        request.current = CurrentAccountRequest(provider: .codex, accountId: raw)
        let heartbeat = HeartbeatRequest(agentId: "exec-1", current: .some(request.current))
        if let code {
            #expect(throws: RegistrationIssue.invalid(field: "current.accountId", code: code)) {
                try AgentRegistrationValidator.validate(request)
            }
            #expect(throws: RegistrationIssue.invalid(field: "current.accountId", code: code)) {
                try AgentRegistrationValidator.validate(heartbeat)
            }
        } else {
            #expect(try AgentRegistrationValidator.validate(request).current?.accountId == raw)
            #expect(try AgentRegistrationValidator.validate(heartbeat).current == .some(CurrentAccount(
                provider: .codex, accountId: raw)))
        }
    }

    @Test(arguments: [Int32.min, -1, 0, 1, 2, Int32.max])
    func `process identifiers exclude reserved and negative values`(_ pid: Int32) throws {
        var request = Self.request()
        request.pid = pid
        if pid < 2 {
            #expect(throws: RegistrationIssue.invalid(field: "pid", code: "range")) {
                try AgentRegistrationValidator.validate(request)
            }
        } else {
            #expect(try AgentRegistrationValidator.validate(request).pid == pid)
        }
    }

    @Test(arguments: ["planner", "executor"])
    func `raw slot account keys decode before reporting field specific validation errors`(_ field: String) throws {
        var object = try Self.requestObject()
        object[field] = ["model": "test-model", "provider": "codex", "accountKey": "Codex 1"]
        let request = try AgentBarJSON.decoder().decode(
            RegisterAgentRequest.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: RegistrationIssue.invalid(field: "\(field).accountKey", code: "pattern")) {
            try AgentRegistrationValidator.validate(request)
        }
        object = try ["agentId": "exec-1", field: #require(object[field])]
        let heartbeat = try AgentBarJSON.decoder().decode(
            HeartbeatRequest.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: RegistrationIssue.invalid(field: "\(field).accountKey", code: "pattern")) {
            try AgentRegistrationValidator.validate(heartbeat)
        }
    }

    @Test(arguments: [
        ("  x  ", "x"), ("a\u{202E}b", "ab"), ("e\u{301}", "é"),
        (" \t\na\u{0000}\u{007F}\u{0085}b\r ", "ab"),
        ("e\u{0000}\u{301}", "é"), ("👩‍💻", "👩‍💻"),
    ])
    func `names are normalized stripped and trimmed`(_ raw: String, _ expected: String) throws {
        var request = Self.request()
        request.name = raw
        let registration = try AgentRegistrationValidator.validate(request)
        #expect(registration.name == expected)
        #expect(Array(registration.name.unicodeScalars) == Array(expected.unicodeScalars))
        #expect(AgentRegistrationValidator.sanitize(registration.name) == expected)
    }

    @Test(arguments: [
        0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069, 0x206A, 0x206B, 0x206C, 0x206D, 0x206E, 0x206F,
    ])
    func `bidi controls are removed from display text`(_ scalar: Int) throws {
        let control = try #require(UnicodeScalar(scalar))
        #expect(AgentRegistrationValidator.sanitize("a\(control)b") == "ab")
    }

    @Test(arguments: ["name", "origin", "planner.model", "executor.model"])
    func `text limits reject empty and overlong values after sanitizing`(_ field: String) throws {
        let limit = field == "origin" ? 32 : 64
        let cases: [(String, String?)] = [
            ("", "empty"), (" \n\u{202E} ", "empty"),
            (String(repeating: "x", count: limit), nil),
            (String(repeating: "x", count: limit + 1), "too-long"),
            (String(repeating: "e\u{301}", count: limit), nil),
            (String(repeating: "👩‍💻", count: limit / 3 + 1), "too-long"),
        ]
        for (raw, code) in cases {
            var request = Self.request()
            Self.setText(raw, field: field, request: &request)
            if let code {
                #expect(throws: RegistrationIssue.invalid(field: field, code: code)) {
                    try AgentRegistrationValidator.validate(request)
                }
            } else {
                let registration = try AgentRegistrationValidator.validate(request)
                let actual: String? = switch field {
                case "name": registration.name
                case "origin": registration.origin
                case "planner.model": registration.planner?.model
                default: registration.executor?.model
                }
                #expect(actual == AgentRegistrationValidator.sanitize(raw))
            }
        }
    }

    @Test(arguments: [0, 1, 139, 140, 141, 200])
    func `task truncation counts scalars and reserves an ellipsis`(_ length: Int) throws {
        var request = Self.request()
        request.currentTask = "  " + String(repeating: "x", count: length) + " \n"
        let value = try #require(AgentRegistrationValidator.validate(request).currentTask)
        #expect(value.unicodeScalars.count == min(length, 140))
        #expect(value.hasSuffix("…") == (length > 140))
        #expect(value == String(repeating: "x", count: min(length, 139)) +
            (length > 140 ? "…" : length == 140 ? "x" : ""))
    }

    @Test
    func `task truncation follows normalization and uses scalar rather than grapheme counts`() throws {
        let normalized = AgentRegistrationValidator.truncateTask(String(repeating: "e\u{301}", count: 140))
        #expect(normalized.unicodeScalars.count == 140)
        #expect(!normalized.hasSuffix("…"))
        let emoji = AgentRegistrationValidator.truncateTask(String(repeating: "👩‍💻", count: 50))
        #expect(emoji.unicodeScalars.count == 140)
        #expect(emoji.hasSuffix("…"))
        let empty = try AgentRegistrationValidator.validate(Self.request())
        #expect(empty.currentTask == nil)
    }

    @Test(arguments: ["exec-1", "a.b_c-1", String(repeating: "a", count: 48), "  exec-1\u{202E}  "])
    func `registration and heartbeat accept sanitized valid agent identifiers`(_ raw: String) throws {
        var request = Self.request()
        request.id = raw
        let expected = AgentRegistrationValidator.sanitize(raw)
        #expect(try AgentRegistrationValidator.validate(request).id?.rawValue == expected)
        #expect(try AgentRegistrationValidator.validate(HeartbeatRequest(agentId: raw)).agentID.rawValue == expected)
    }

    @Test(arguments: ["", "_x", "Exec-1", "a/b", "a b", String(repeating: "a", count: 49)])
    func `registration and heartbeat reject invalid identifiers`(_ raw: String) {
        var request = Self.request()
        request.id = raw
        #expect(throws: RegistrationIssue.invalid(field: "id", code: "pattern")) {
            try AgentRegistrationValidator.validate(request)
        }
        #expect(throws: RegistrationIssue.invalid(field: "agentId", code: "pattern")) {
            try AgentRegistrationValidator.validate(HeartbeatRequest(agentId: raw))
        }
    }

    @Test(arguments: ["studio/exec-1", "exec-1", " mini/a.b_c-1 "])
    func `handoff references allow local or machine qualified identifiers`(_ raw: String) throws {
        var request = Self.request()
        request.handoffFrom = raw
        #expect(try AgentRegistrationValidator.validate(request).handoffFrom == raw
            .trimmingCharacters(in: .whitespaces))
    }

    @Test(arguments: ["Bad/ID", "", "/exec-1", "studio/", "mini/x/y", "Mini/exec-1", "mini/_x", "a//b"])
    func `invalid handoff references are rejected`(_ raw: String) {
        var request = Self.request()
        request.handoffFrom = raw
        #expect(throws: RegistrationIssue.invalid(field: "handoffFrom", code: "pattern")) {
            try AgentRegistrationValidator.validate(request)
        }
    }

    @Test(arguments: ["", "Bad", "codex_1", String(repeating: "a", count: 33)])
    func `invalid current keys report the same field for register and heartbeat`(_ raw: String) {
        let current = CurrentAccountRequest(provider: .codex, accountKey: raw)
        var request = Self.request()
        request.current = current
        #expect(throws: RegistrationIssue.invalid(field: "current.accountKey", code: "pattern")) {
            try AgentRegistrationValidator.validate(request)
        }
        #expect(throws: RegistrationIssue.invalid(field: "current.accountKey", code: "pattern")) {
            try AgentRegistrationValidator.validate(HeartbeatRequest(agentId: "exec-1", current: .some(current)))
        }
    }

    @Test
    func `optional registration fields and nested text are sanitized`() throws {
        var request = Self.request()
        request.origin = "  Grok\u{202E}Bot  "
        request.planner = ModelSlotRequest(model: "  test-planner\u{0000}  ", provider: .claude)
        request.executor = ModelSlotRequest(model: "  test-executor  ", provider: .grok)
        request.current = CurrentAccountRequest(
            provider: .grok,
            accountKey: " grok-1\u{202E} ",
            accountId: "grok-managed:fixture")
        request.avatar = "  https://avatars.githubusercontent.com/u/9919?s=64  "
        request.pid = 42
        let registration = try AgentRegistrationValidator.validate(request)
        #expect(registration.id == nil)
        #expect(registration.origin == "GrokBot")
        #expect(registration.planner == ModelSlot(model: "test-planner", provider: .claude))
        #expect(registration.executor == ModelSlot(model: "test-executor", provider: .grok))
        #expect(registration.current == CurrentAccount(
            provider: .grok,
            accountKey: key("grok-1"),
            accountId: "grok-managed:fixture"))
        #expect(registration.avatar == "https://avatars.githubusercontent.com/u/9919?s=64")
        #expect(registration.pid == 42)
        request.current = CurrentAccountRequest(provider: .opencodego)
        request.executor = nil
        request.planner = nil
        let withoutSlots = try AgentRegistrationValidator.validate(request)
        #expect(withoutSlots.current == CurrentAccount(provider: .opencodego))
        #expect(withoutSlots.executor == nil)
        #expect(withoutSlots.planner == nil)
    }

    @Test
    func `registration forwards avatar validation failures`() {
        var request = Self.request()
        request.avatar = "http://example.com/avatar.png"
        #expect(throws: RegistrationIssue.self) { try AgentRegistrationValidator.validate(request) }
    }

    @Test(arguments: ["planner", "executor", "current"])
    func `unknown nested providers fail decoding before registration`(_ field: String) throws {
        var object = try Self.requestObject()
        object[field] = ["model": "test-model", "provider": "openai"]
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: data) }
        let heartbeat = try JSONSerialization.data(withJSONObject: [
            "agentId": "exec-1",
            field: #require(object[field]),
        ])
        #expect(throws: DecodingError.self) { try AgentBarJSON.decoder().decode(HeartbeatRequest.self, from: heartbeat)
        }
    }

    @Test(arguments: ["name", "origin", "role", "executor"])
    func `required registration keys must be present`(_ field: String) throws {
        var object = try Self.requestObject()
        object.removeValue(forKey: field)
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: data) }
    }

    @Test
    func `a null executor is required nullable and round trips`() throws {
        let request = Self.request()
        let data = try AgentBarJSON.encoder().encode(request)
        #expect(try #require(String(bytes: data, encoding: .utf8)).contains("\"executor\":null"))
        #expect(try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: data) == request)
    }

    @Test(arguments: ["absent", "null", "value"])
    func `heartbeat decoding validation and encoding preserve each update state`(_ state: String) throws {
        var object: [String: Any] = ["agentId": "exec-1"]
        if state == "null" {
            for field in ["currentTask", "current", "planner", "executor"] {
                object[field] = NSNull()
            }
        } else if state == "value" {
            object["currentTask"] = "  " + String(repeating: "x", count: 200) + "  "
            object["current"] = ["provider": "codex", "accountKey": " codex-2 ", "accountId": "local"]
            object["planner"] = ["model": " test-planner ", "provider": "claude"]
            object["executor"] = ["model": " test-executor ", "provider": "codex"]
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        let request = try AgentBarJSON.decoder().decode(HeartbeatRequest.self, from: data)
        let roundTrip = try AgentBarJSON.encoder().encode(request)
        #expect(try AgentBarJSON.decoder().decode(HeartbeatRequest.self, from: roundTrip) == request)
        let encoded = try #require(JSONSerialization.jsonObject(with: roundTrip) as? [String: Any])
        let heartbeat = try AgentRegistrationValidator.validate(request)
        switch state {
        case "absent":
            #expect(encoded.count == 1)
            #expect(heartbeat.currentTask == nil)
            #expect(heartbeat.current == nil)
            #expect(heartbeat.planner == nil)
            #expect(heartbeat.executor == nil)
        case "null":
            for field in ["currentTask", "current", "planner", "executor"] {
                #expect(encoded[field] is NSNull)
            }
            #expect(heartbeat.currentTask == .some(nil))
            #expect(heartbeat.current == .some(nil))
            #expect(heartbeat.planner == .some(nil))
            #expect(heartbeat.executor == .some(nil))
        default:
            #expect(heartbeat.currentTask == .some(String(repeating: "x", count: 139) + "…"))
            #expect(heartbeat.current == .some(CurrentAccount(
                provider: .codex,
                accountKey: key("codex-2"),
                accountId: "local")))
            #expect(heartbeat.planner == .some(ModelSlot(model: "test-planner", provider: .claude)))
            #expect(heartbeat.executor == .some(ModelSlot(model: "test-executor", provider: .codex)))
        }
    }

    @Test(arguments: ["planner", "executor"])
    func `heartbeat model validation matches registration limits`(_ field: String) {
        for (model, code) in [("", "empty"), (String(repeating: "x", count: 65), "too-long")] {
            let slot = ModelSlotRequest(model: model, provider: .codex)
            var request = HeartbeatRequest(agentId: "exec-1")
            if field == "planner" {
                request.planner = .some(slot)
            } else {
                request.executor = .some(slot)
            }
            #expect(throws: RegistrationIssue.invalid(field: "\(field).model", code: code)) {
                try AgentRegistrationValidator.validate(request)
            }
        }
    }

    @Test
    func `document registration ignores client machine and derived fields`() async throws {
        let data = Data(Self.documentRegistration.utf8)
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: data)
        }
        // The schema permits an omitted handoff, but not an explicit null handoff.
        var input = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        input.removeValue(forKey: "handoffFrom")
        let request = try AgentBarJSON.decoder().decode(
            RegisterAgentRequest.self, from: JSONSerialization.data(withJSONObject: input))
        let registration = try AgentRegistrationValidator.validate(request)
        let store = InMemoryAgentRegistryStore(machine: Fixtures.mini, policy: AgentsPolicy(), clock: ManualClock())
        let record = try await store.register(registration)
        #expect(record.id.rawValue == "exec-auth-refactor")
        #expect(record.machine == Fixtures.mini)
        #expect(record.name == "Auth refactor")
        #expect(record.origin == "Claude Code")
        #expect(record.currentTask == "Split CLIServeAuth into scoped token checks")
        #expect(record.planner == ModelSlot(model: "claude-opus", provider: .claude))
        #expect(record.executor == ModelSlot(model: "gpt-5-codex", provider: .codex))
        #expect(record.current?.accountKey == key("codex-2"))
        #expect(record.current?.accountId == "codex-managed:6F0C2A1E-0000-4000-8000-000000000002")
        #expect(record.registeredAt == Fixtures.now)
        #expect(record.lastHeartbeat == Fixtures.now)
        #expect(record.expiresAt == Fixtures.now.addingTimeInterval(600))
        #expect(!record.isStale(at: Fixtures.now))
        let encoded = try AgentBarJSON.encoder().encode(record)
        #expect(try AgentBarJSON.decoder().decode(AgentRecord.self, from: encoded) == record)
        let encodedRequest = try AgentBarJSON.encoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: encodedRequest) as? [String: Any])
        #expect(object["machine"] == nil)
        #expect(object["tier"] == nil)
    }

    private static func request() -> RegisterAgentRequest {
        RegisterAgentRequest(name: "Test agent", origin: "Test harness", role: .executor, executor: nil)
    }

    private static func requestObject() throws -> [String: Any] {
        try #require(JSONSerialization
            .jsonObject(with: AgentBarJSON.encoder().encode(self.request())) as? [String: Any])
    }

    private static func setText(_ text: String, field: String, request: inout RegisterAgentRequest) {
        switch field {
        case "name": request.name = text
        case "origin": request.origin = text
        case "planner.model": request.planner = ModelSlotRequest(model: text, provider: .claude)
        default: request.executor = ModelSlotRequest(model: text, provider: .codex)
        }
    }

    private static func setRaw(_ text: String, field: String, request: inout RegisterAgentRequest) {
        switch field {
        case "id": request.id = text
        case "handoffFrom": request.handoffFrom = text
        case "planner.accountKey":
            request.planner = ModelSlotRequest(model: "test-model", provider: .claude, accountKey: text)
        case "executor.accountKey":
            request.executor = ModelSlotRequest(model: "test-model", provider: .codex, accountKey: text)
        case "current.accountKey": request.current = CurrentAccountRequest(provider: .codex, accountKey: text)
        case "current.accountId": request.current = CurrentAccountRequest(provider: .codex, accountId: text)
        default: self.setText(text, field: field, request: &request)
        }
    }

    private static let documentRegistration = #"""
    {
      "id": "exec-auth-refactor",
      "avatar": "https://avatars.githubusercontent.com/u/9919?s=64",
      "name": "Auth refactor", "origin": "Claude Code", "machine": "studio", "role": "executor",
      "currentTask": "Split CLIServeAuth into scoped token checks",
      "planner": { "model": "claude-opus", "provider": "claude" },
      "executor": { "model": "gpt-5-codex", "provider": "codex" },
      "current": { "provider": "codex", "accountKey": "codex-2",
                   "accountId": "codex-managed:6F0C2A1E-0000-4000-8000-000000000002" },
      "tier": "codex", "plannerTier": "claude", "preferenceRank": 2,
      "registeredAt": "2026-10-23T13:40:02Z", "lastHeartbeat": "2026-10-23T14:01:55Z",
      "expiresAt": "2026-10-23T14:11:55Z", "stale": false, "handoffFrom": null
    }
    """#
}

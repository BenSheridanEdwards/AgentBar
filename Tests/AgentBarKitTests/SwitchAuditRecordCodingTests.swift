import AgentBarKit
import Foundation
import Testing

struct SwitchAuditRecordCodingTests {
    @Test
    func `audit record matches the opaque documented shape`() throws {
        let record = self.record()
        let data = try AgentBarJSON.encoder().encode(record)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == [
            "ts", "machine", "actor", "surface", "action", "scope", "scopeSource", "applied", "provider",
            "from", "to", "policy", "lease", "inUse", "result", "warnings",
        ])
        #expect(json["ts"] as? String == "2026-10-23T14:02:00Z")
        #expect(json["machine"] as? String == "mini")
        #expect(json["actor"] as? [String: String] == [
            "kind": "agent", "agentId": "exec-auth-refactor", "role": "executor",
        ])
        #expect(json["surface"] as? String == "mcp")
        #expect(json["action"] as? String == "switch")
        #expect(json["scope"] as? String == "agent")
        #expect(json["scopeSource"] as? String == "default")
        #expect(json["applied"] as? Bool == true)
        #expect(json["provider"] as? String == "codex")
        #expect(json["from"] as? String == "codex-1")
        #expect(json["to"] as? String == "codex-2")
        let policy = try #require(json["policy"] as? [String: Any])
        #expect(Set(policy.keys) == ["fromBinding", "toBinding", "floor", "override"])
        #expect(policy["fromBinding"] as? Double == 22)
        #expect(policy["toBinding"] as? Double == 40)
        #expect(policy["floor"] as? Double == 25)
        #expect(policy["override"] as? Bool == false)
        #expect(json["lease"] as? String == "lse_7Q2M4K")
        #expect(json["inUse"] as? [String: Bool] == ["blocking": false])
        #expect(json["result"] as? String == "ok")
        #expect(json["warnings"] as? [String] == ["uses-default-home"])
        #expect(try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: data) == record)
        let text = try #require(String(data: data, encoding: .utf8))
        for privateMarker in ["@", "/Users/", "sk-", "CODEX_HOME", "detail", "reason", "label"] {
            #expect(!text.contains(privateMarker))
        }
    }

    @Test(arguments: SwitchRefusalCode.allCases)
    func `refused audit results encode only the refusal code`(_ code: SwitchRefusalCode) throws {
        let result = SwitchAuditResult.refused(code)
        let data = try AgentBarJSON.encoder().encode(result)
        #expect(String(data: data, encoding: .utf8) == "\"\(code.rawValue)\"")
        #expect(try AgentBarJSON.decoder().decode(SwitchAuditResult.self, from: data) == result)
    }

    @Test(arguments: [SwitchAuditResult.reverted, .diverged])
    func `post check results encode stable warning codes`(_ result: SwitchAuditResult) throws {
        let record = self.record(action: .postCheck, result: result)
        let data = try AgentBarJSON.encoder().encode(record)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["action"] as? String == "post-check")
        #expect(json["result"] as? String == result.rawValue)
        #expect(try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: data) == record)
    }

    @Test
    func `audit result rejects arbitrary error text`() throws {
        let data = try AgentBarJSON.encoder().encode("Provider failed for private@example.invalid")
        #expect(throws: DecodingError.self) {
            try AgentBarJSON.decoder().decode(SwitchAuditResult.self, from: data)
        }
    }

    @Test
    func `audit drops private data and malformed adapter warnings`() throws {
        let safe = ["uses-default-home", "provider-code-2", String(repeating: "a", count: 64)]
        let unsafe = [
            "private@example.invalid", "/Users/synthetic/private", "sk-synthetic-secret", "sk-",
            "Provider failed", "UPPERCASE", "line\nbreak", "café", "code_with_underscore", "code.with.dot",
            "", String(repeating: "a", count: 65),
        ]
        let record = SwitchAuditRecord(
            ts: Fixtures.now,
            machine: Fixtures.mini,
            actor: SwitchAuditActor(kind: .cli),
            surface: .cli,
            action: .switch,
            scope: .agent,
            scopeSource: .default,
            applied: true,
            provider: .codex,
            result: .ok,
            warnings: safe + unsafe)
        #expect(record.warnings == safe)
        let data = try AgentBarJSON.encoder().encode(record)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["warnings"] as? [String] == safe)
        let text = try #require(String(data: data, encoding: .utf8))
        for marker in ["@", "/Users/", "sk-", "private", "secret"] {
            #expect(!text.contains(marker))
        }
        #expect(try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: data) == record)
    }

    @Test
    func `optional audit metadata is omitted without adding private fields`() throws {
        let record = SwitchAuditRecord(
            ts: Fixtures.now,
            machine: Fixtures.mini,
            actor: SwitchAuditActor(kind: .user),
            surface: .menu,
            action: .leaseRelease,
            scope: .machine,
            scopeSource: .request,
            applied: true,
            provider: .codex,
            result: .ok)
        let data = try AgentBarJSON.encoder().encode(record)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["from"] == nil)
        #expect(json["to"] == nil)
        #expect(json["lease"] == nil)
        #expect(json["actor"] as? [String: String] == ["kind": "user"])
        #expect(json["policy"] as? [String: Bool] == ["override": false])
        #expect(json["action"] as? String == "lease-release")
        #expect(try AgentBarJSON.decoder().decode(SwitchAuditRecord.self, from: data) == record)
    }

    @Test
    func `in memory audit preserves appended record order`() async {
        let audit = InMemorySwitchAuditLog()
        let applied = self.record()
        let reverted = self.record(action: .postCheck, result: .reverted)
        await audit.append(applied)
        await audit.append(reverted)
        #expect(await audit.records == [applied, reverted])
    }

    private func record(
        action: SwitchAuditRecord.Action = .switch,
        result: SwitchAuditResult = .ok) -> SwitchAuditRecord
    {
        SwitchAuditRecord(
            ts: Fixtures.now,
            machine: Fixtures.mini,
            actor: SwitchAuditActor(
                kind: .agent,
                agentId: AgentID(rawValue: "exec-auth-refactor")!,
                role: .executor),
            surface: .mcp,
            action: action,
            scope: .agent,
            scopeSource: .default,
            applied: true,
            provider: .codex,
            from: key("codex-1"),
            to: key("codex-2"),
            policy: .init(fromBinding: 22, toBinding: 40, floor: 25),
            lease: LeaseID(rawValue: "lse_7Q2M4K"),
            result: result,
            warnings: ["uses-default-home"])
    }
}

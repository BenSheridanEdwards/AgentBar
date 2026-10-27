import AgentBarKit
import Foundation
import Testing

struct DTOEncodingTests {
    @Test(arguments: [AccountSelection.balanced, .priority])
    func `policy JSON exposes selection and configured balance`(_ selection: AccountSelection) throws {
        let policy = AccountPolicy(
            selection: selection,
            balance: BalancePolicy(stayMarginPercent: 9, leasePenaltyPercent: 3))
        let json = try self.object(PolicyDTO(policy: policy))
        #expect(json["selection"] as? String == selection.rawValue)
        let balance = try #require(json["balance"] as? [String: Any])
        #expect(balance["stayMarginPercent"] as? Double == 9)
        #expect(balance["leasePenaltyPercent"] as? Double == 3)
    }

    @Test func `legacy policy JSON still decodes after selection fields are added`() throws {
        var json = try self.object(PolicyDTO(policy: .default))
        json.removeValue(forKey: "selection")
        json.removeValue(forKey: "balance")
        let decoded = try AgentBarJSON.decoder().decode(
            PolicyDTO.self,
            from: JSONSerialization.data(withJSONObject: json))
        let encoded = try self.object(decoded)
        #expect(encoded["selection"] as? String == "priority")
        #expect(encoded["balance"] != nil)
    }

    @Test func `recommendation warnings are deduplicated sorted and round trip`() throws {
        let outcome = self.outcome(current: "codex-1")
        let warning = PolicyWarning("registry-update-failed")
        let document = RecommendationDocument(
            machine: Fixtures.mini, outcome: outcome, warnings: [warning, warning])
        #expect(document.warnings == Array(Set(outcome.warnings + [warning])).sorted { $0.rawValue < $1.rawValue })
        let data = try AgentBarJSON.encoder().encode(document)
        #expect(try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: data) == document)
        let object = try self.object(document)
        #expect(object["warnings"] as? [String] == document.warnings.map(\.rawValue))
    }

    @Test func `unmapped unrestricted usage explicitly encodes every nullable field`() throws {
        let observation = AccountUsageObservation(
            ref: AccountRef(provider: .opencodego, source: .opencodegoAmbient, opaqueID: "ambient"),
            windows: [WindowSample(kind: .session, usedPercent: nil, resetsAt: nil, windowMinutes: nil)])
        let views = AccountInventoryBuilder.build(mappings: [], observations: [observation])
        let evaluation = try #require(Fixtures.policyEngine().evaluate(
            PolicyInput(accounts: views, now: Fixtures.now)).accounts.first)
        let object = try self.object(AccountUsageDTO(evaluation: evaluation))
        for field in [
            "accountKey", "status", "expiresAt", "note", "bindingWindow", "remainingPercentBinding",
            "floorPercent", "eligibleAt", "preferenceRank", "dataConfidence", "measuredAt",
            "measuredBy", "error",
        ] {
            #expect(object[field] is NSNull, "Expected explicit null for \(field)")
        }
        #expect(object["reason"] as? String == "usage-unknown")
        let summary = try self.object(AccountSummaryDTO(view: evaluation.view))
        for field in ["accountKey", "status", "expiresAt", "note"] {
            #expect(summary[field] is NSNull, "Expected explicit null for \(field)")
        }
    }

    @Test func `windows encode as a keyed object and preserve nullable values`() throws {
        let outcome = self.outcome(current: "codex-1")
        let evaluated = try #require(outcome.evaluation.evaluation(for: key("codex-1")))
        let object = try self.object(AccountUsageDTO(evaluation: evaluated))
        let windows = try #require(object["windows"] as? [String: Any])
        #expect(Set(windows.keys) == ["session", "weekly"])
        let session = try #require(windows["session"] as? [String: Any])
        #expect(session["remainingPercent"] as? Double == 22)
        #expect(session["kind"] == nil)
        let empty = try self.object(WindowDTO(remainingPercent: nil, resetsAt: nil, windowMinutes: nil))
        #expect(Set(empty.keys) == ["remainingPercent", "resetsAt", "windowMinutes"])
        #expect(empty.values.allSatisfy { $0 is NSNull })
    }

    @Test func `redaction preserves required nulls booleans and numeric JSON bytes`() throws {
        let original = Data(#"{"eligibleAt":null,"error":null,"numbers":[22,22.5,4182],"ok":true}"#.utf8)
        let redacted = try AgentBarRedaction.redact(json: original)
        #expect(redacted == original)
        let object = try #require(JSONSerialization.jsonObject(with: redacted) as? [String: Any])
        #expect(object["eligibleAt"] is NSNull)
        #expect(object["error"] is NSNull)
        #expect(object["ok"] as? Bool == true)
        #expect(object["numbers"] as? [Double] == [22, 22.5, 4182])
    }

    @Test(arguments: [22.0, 22.5])
    func `redacted window DTO encoding preserves numbers dates and explicit nulls`(_ remaining: Double) throws {
        let values = [
            WindowDTO(remainingPercent: remaining, resetsAt: Fixtures.now, windowMinutes: 4182),
            WindowDTO(remainingPercent: nil, resetsAt: nil, windowMinutes: nil),
        ]
        let original = try AgentBarJSON.encoder().encode(values)
        let redacted = try AgentBarJSON.encodeRedacted(values)
        #expect(redacted == original)
        #expect(try AgentBarJSON.decoder().decode([WindowDTO].self, from: redacted) == values)
    }

    @Test func `redacted JSON keeps stable formatting options in compact and pretty output`() throws {
        let error = ErrorDTO(error: "failure", detail: "fixture.person@example.test /Users/fixture-user/x")
        let compact = try AgentBarJSON.encodeRedacted(error)
        let expected = #"{"detail":"[redacted-email] ~/x","error":"failure","schemaVersion":1}"#
        #expect(String(bytes: compact, encoding: .utf8) == expected)
        let pretty = try AgentBarJSON.encodeRedacted(error, pretty: true)
        let prettyText = try #require(String(bytes: pretty, encoding: .utf8))
        #expect(prettyText.contains("\n"))
        #expect(!prettyText.contains(#"\/"#))
        #expect(try AgentBarRedaction.redact(json: pretty) == compact)
        #expect(try AgentBarJSON.encodeRedacted(error, pretty: true) == pretty)
    }

    @Test(arguments: ["2026-10-23T14:01:55Z", "2026-10-23T14:01:55.123Z"])
    func `dates accept whole and fractional seconds and encode whole UTC seconds`(_ value: String) throws {
        let date = try AgentBarJSON.decoder().decode(Date.self, from: Data("\"\(value)\"".utf8))
        let expected = utc("2026-10-23T14:01:55Z")
        let fraction = value.contains(".123") ? 0.123 : 0
        #expect(abs(date.timeIntervalSince(expected) - fraction) < 0.00001)
        let encoded = try AgentBarJSON.encoder().encode(date)
        #expect(String(bytes: encoded, encoding: .utf8) == "\"2026-10-23T14:01:55Z\"")
    }

    @Test func `wire documents encode deterministically with sorted keys and unescaped slashes`() throws {
        let outcome = self.outcome(current: "codex-1")
        let agent = try self.agent()
        let values: [any Encodable] = [
            AccountsDocument(machine: Fixtures.mini, accounts: outcome.evaluation.accounts.map {
                AccountSummaryDTO(view: $0.view)
            }),
            RecommendationDocument(machine: Fixtures.mini, outcome: outcome),
            GuardResult(outcome: outcome),
            AgentsDocument(machine: Fixtures.mini, agents: [agent]),
            HeartbeatResult(agent: agent, shouldSwitch: true),
            UnregisterAgentResult(agentId: agent.id, registered: true, releasedLeases: []),
            PolicyDTO(policy: .default),
            ErrorDTO(error: "unknown-agent", detail: "mini/unknown"),
        ]
        for value in values {
            let first = try AgentBarJSON.encoder().encode(value)
            #expect(try first == (AgentBarJSON.encoder().encode(value)))
            #expect(try #require(String(bytes: first, encoding: .utf8)).contains(#"\/"#) == false)
        }
        let error = try AgentBarJSON.encoder().encode(ErrorDTO(error: "failure", detail: "mini/agent"))
        #expect(String(bytes: error, encoding: .utf8) ==
            #"{"detail":"mini/agent","error":"failure","schemaVersion":1}"#)
    }

    @Test func `agent response includes null fields and never exposes the local pid`() throws {
        let agent = try self.agent()
        let object = try self.object(agent)
        for field in [
            "avatar",
            "currentTask",
            "planner",
            "executor",
            "current",
            "plannerTier",
            "preferenceRank",
            "handoffFrom",
        ] {
            #expect(object[field] is NSNull, "Expected explicit null for \(field)")
        }
        #expect(object["pid"] == nil)
        let heartbeat = try self.object(HeartbeatResult(agent: agent, shouldSwitch: false))
        #expect(heartbeat["preferenceRank"] is NSNull)
        #expect(heartbeat["leaseConflict"] as? Bool == false)
        let current = try self.object(CurrentAccount(provider: .codex))
        #expect(current["accountKey"] is NSNull)
        #expect(current["accountId"] is NSNull)
    }

    @Test func `documented agent decodes and reencodes without changing keys or values`() throws {
        let data = Data(DTOExamples.agent.utf8)
        let agent = try AgentBarJSON.decoder().decode(AgentDTO.self, from: data)
        #expect(agent.id.rawValue == "exec-auth-refactor")
        #expect(agent.tier == .codex)
        #expect(agent.plannerTier == .claude)
        #expect(agent.preferenceRank == 2)
        #expect(agent.lastHeartbeat == utc("2026-10-23T14:01:55Z"))
        try self.expectRoundTrip(agent, original: data)
    }

    @Test(arguments: [false, true])
    func `heartbeat warnings round trip and absent warnings are omitted`(_ withWarnings: Bool) throws {
        let warnings = withWarnings ? [PolicyWarning("usage-unavailable"), PolicyWarning("usage-unknown")] : []
        let result = try HeartbeatResult(agent: self.agent(), shouldSwitch: false, warnings: warnings)
        let data = try AgentBarJSON.encoder().encode(result)
        let object = try self.object(result)
        #expect(object["warnings"] as? [String] == (withWarnings ? warnings.map(\.rawValue) : nil))
        #expect(try AgentBarJSON.decoder().decode(HeartbeatResult.self, from: data) == result)
    }

    @Test(arguments: [false, true])
    func `unregister results preserve removed record status and released lease IDs`(_ registered: Bool) throws {
        let leases = try registered ? [#require(LeaseID(rawValue: "lse_7Q2M4K"))] : []
        let result = try UnregisterAgentResult(
            agentId: AgentID(validating: "fixture-agent"), registered: registered, releasedLeases: leases)
        let data = try AgentBarJSON.encoder().encode(result)
        let object = try self.object(result)
        #expect(Set(object.keys) == ["schemaVersion", "ok", "agentId", "registered", "releasedLeases"])
        #expect(object["schemaVersion"] as? Int == 1)
        #expect(object["ok"] as? Bool == true)
        #expect(object["agentId"] as? String == "fixture-agent")
        #expect(object["registered"] as? Bool == registered)
        #expect(object["releasedLeases"] as? [String] == leases.map(\.rawValue))
        #expect(try AgentBarJSON.decoder().decode(UnregisterAgentResult.self, from: data) == result)
    }

    @Test func `unregister requests round trip the raw agent ID for service validation`() throws {
        let request = UnregisterAgentRequest(agentId: " Fixture Agent ")
        let data = try AgentBarJSON.encoder().encode(request)
        #expect(try Set(self.object(request).keys) == ["agentId"])
        #expect(try AgentBarJSON.decoder().decode(UnregisterAgentRequest.self, from: data) == request)
    }

    @Test(arguments: [nil, "codex-1"] as [String?])
    func `model slot account keys round trip and absent keys are omitted`(_ accountKey: String?) throws {
        let slot = ModelSlot(model: "fixture-executor", provider: .codex, accountKey: accountKey.map { key($0) })
        let data = try AgentBarJSON.encoder().encode(slot)
        let object = try self.object(slot)
        #expect(object["accountKey"] as? String == accountKey)
        #expect(Set(object.keys) == (accountKey == nil ? ["model", "provider"] : ["model", "provider", "accountKey"]))
        #expect(try AgentBarJSON.decoder().decode(ModelSlot.self, from: data) == slot)
    }

    @Test(arguments: [nil, "codex-1"] as [String?])
    func `slot request account keys survive registration and heartbeat encoding`(_ accountKey: String?) throws {
        let slot = ModelSlotRequest(model: "fixture-executor", provider: .codex, accountKey: accountKey)
        let registration = RegisterAgentRequest(
            name: "Fixture",
            origin: "Tests",
            role: .executor,
            executor: slot,
            planner: slot)
        let registrationData = try AgentBarJSON.encoder().encode(registration)
        #expect(try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: registrationData) == registration)
        let heartbeat = HeartbeatRequest(agentId: "fixture-agent", planner: .some(slot), executor: .some(slot))
        let heartbeatData = try AgentBarJSON.encoder().encode(heartbeat)
        #expect(try AgentBarJSON.decoder().decode(HeartbeatRequest.self, from: heartbeatData) == heartbeat)
        let validatedSlot = ModelSlot(
            model: slot.model, provider: slot.provider, accountKey: accountKey.map { key($0) })
        let validatedRegistration = try AgentRegistrationValidator.validate(registration)
        #expect(validatedRegistration.planner == validatedSlot)
        #expect(validatedRegistration.executor == validatedSlot)
        let validatedHeartbeat = try AgentRegistrationValidator.validate(heartbeat)
        #expect(validatedHeartbeat.planner == .some(validatedSlot))
        #expect(validatedHeartbeat.executor == .some(validatedSlot))
        for request in try [self.object(registration), self.object(heartbeat)] {
            for field in ["planner", "executor"] {
                let encodedSlot = try #require(request[field] as? [String: Any])
                #expect(encodedSlot["accountKey"] as? String == accountKey)
                if accountKey == nil { #expect(encodedSlot["accountKey"] == nil) }
            }
        }
    }

    @Test(arguments: DTOExamples.guards)
    func `documented guard examples decode and preserve wire values`(_ json: String) throws {
        let data = Data(json.utf8)
        let result = try AgentBarJSON.decoder().decode(GuardResult.self, from: data)
        #expect(!result.ok)
        #expect(result.urgency == .now)
        #expect(result.current?.floorPercent == 25)
        #expect(!result.leaseConflict)
        try self.expectRoundTrip(result, original: data)
    }

    @Test func `documented switch output decodes and preserves wire values`() throws {
        let data = Data(DTOExamples.switched.utf8)
        let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: data)
        #expect(result.applied)
        #expect(result.scope == .agent)
        #expect(result.scopeSource == .default)
        #expect(result.env?.CODEX_HOME?.hasSuffix("/6F0C...") == true)
        #expect(result.env?.unset == ["OPENAI_API_KEY"])
        #expect(result.lease?.leaseId == "lse_7Q2M4K")
        #expect(result.policy?.targetRemainingBinding == 40)
        #expect(result.refusal == nil)
        try self.expectRoundTrip(result, original: data)
    }

    @Test(arguments: [false, true])
    func `guard projection keeps stay targets null and reports unknown wait targets as null`(_ empty: Bool) throws {
        let outcome = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: empty ? [] : Fixtures.workedInventory,
            current: empty ? nil : key("codex-2"),
            now: Fixtures.now))
        let result = GuardResult(outcome: outcome)
        let object = try self.object(result)
        #expect(result.action == (empty ? .wait : .stay))
        #expect(result.ok == !empty)
        #expect(object["target"] is NSNull)
        if empty {
            #expect(object["current"] is NSNull)
            #expect(object["waitUntil"] is NSNull)
        }
    }

    @Test(arguments: [SwitchScope.agent, .machine])
    func `switch projection preserves supported environment only for agent scope`(_ scope: SwitchScope) throws {
        let outcome = self.outcome(current: "codex-1")
        let intent = try SwitchIntent(
            agentID: AgentID(validating: "exec-auth-refactor"),
            target: .account(key("codex-2")),
            scope: scope,
            from: key("codex-1"))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: .default).get()
        let result = SwitchResult(
            plan: plan,
            applied: true,
            outcome: SwitchOutcome(
                env: SwitchEnvironment(
                    codexHome: "fixture/codex",
                    grokHome: "fixture/grok",
                    unset: ["OPENAI_API_KEY"]),
                warnings: ["notice", "notice"]))
        #expect(result.warnings == ["notice"])
        let object = try self.object(result)
        #expect(object["lease"] is NSNull)
        #expect(object["refusal"] is NSNull)
        if scope == .agent {
            let environment = try #require(object["env"] as? [String: Any])
            #expect(Set(environment.keys) == ["CODEX_HOME", "GROK_HOME", "unset"])
            #expect(environment["CODEX_HOME"] as? String == "fixture/codex")
        } else {
            #expect(object["env"] is NSNull)
        }
    }

    @Test(arguments: [nil, false, true] as [Bool?])
    func `switch request preserves optional apply and defaults missing safety flags`(_ apply: Bool?) throws {
        let suffix = apply.map { ",\"apply\":\($0)" } ?? ""
        let data = Data("{\"agentId\":\"exec-auth-refactor\"\(suffix)}".utf8)
        let request = try AgentBarJSON.decoder().decode(SwitchRequest.self, from: data)
        #expect(request.apply == apply)
        #expect(!request.overrideFloor)
        #expect(!request.allowInUse)
        #expect(request.target == nil)
        #expect(request.scope == nil)
    }

    @Test func `error omits absent optional fields`() throws {
        let object = try self.object(ErrorDTO(error: "unknown-agent"))
        #expect(Set(object.keys) == ["schemaVersion", "error"])
    }

    @Test func `error scope and retry date round trip with the documented wire values`() throws {
        let retryAfter = utc("2026-10-23T14:02:00Z")
        let error = ErrorDTO(
            error: "insufficient-scope",
            detail: "A switch token is required",
            requiredScope: "accounts:switch",
            retryAfter: retryAfter)
        let data = try AgentBarJSON.encoder().encode(error)
        let object = try self.object(error)
        #expect(Set(object.keys) == ["schemaVersion", "error", "detail", "requiredScope", "retryAfter"])
        #expect(object["requiredScope"] as? String == "accounts:switch")
        #expect(object["retryAfter"] as? String == "2026-10-23T14:02:00Z")
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: data) == error)
    }

    @Test func `existing error documents decode with absent auth metadata`() throws {
        let data = Data(#"{"schemaVersion":1,"error":"invalid-request","detail":"Fixture"}"#.utf8)
        let error = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: data)
        #expect(error.requiredScope == nil)
        #expect(error.retryAfter == nil)
        try self.expectRoundTrip(error, original: data)
    }

    private func outcome(current: String) -> RecommendationOutcome {
        Fixtures.policyEngine().recommend(PolicyInput(
            accounts: Fixtures.workedInventory,
            current: key(current),
            now: Fixtures.now))
    }

    private func agent() throws -> AgentDTO {
        let record = try AgentRecord(
            id: AgentID(validating: "exec-auth-refactor"),
            registration: AgentRegistration(name: "Fixture", origin: "Tests", role: .executor, pid: 12345),
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
        return AgentDTO(record: record, policy: .default, evaluation: nil, now: Fixtures.now)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(value)) as? [String: Any])
    }

    private func expectRoundTrip(_ value: some Encodable, original: Data) throws {
        let before = try JSONSerialization.jsonObject(with: original)
        let after = try JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(value))
        #expect(try JSONSerialization.data(withJSONObject: before, options: [.sortedKeys]) ==
            JSONSerialization.data(withJSONObject: after, options: [.sortedKeys]))
    }
}

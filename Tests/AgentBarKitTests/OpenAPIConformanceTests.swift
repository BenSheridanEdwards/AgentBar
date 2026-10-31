import AgentBarKit
import Foundation
import Testing

struct OpenAPIConformanceTests {
    struct EnumCase: Sendable {
        let schema: String
        let property: String?
        let values: Set<String>

        init<E: CaseIterable & RawRepresentable>(_ schema: String, _ type: E.Type, property: String? = nil)
            where E.RawValue == String
        {
            self.schema = schema
            self.property = property
            self.values = Set(type.allCases.map(\.rawValue))
        }
    }

    static let enums: [EnumCase] = [
        EnumCase("Provider", AccountProvider.self),
        EnumCase("Role", AgentRole.self),
        EnumCase("Tier", Tier.self),
        EnumCase("WindowKind", QuotaWindowKind.self),
        EnumCase("SwitchScope", SwitchScope.self),
        EnumCase("SwitchRefusalCode", SwitchRefusalCode.self),
        EnumCase("Recommendation", RecommendationAction.self, property: "action"),
        EnumCase("Recommendation", Urgency.self, property: "urgency"),
        EnumCase("GuardResult", RecommendationAction.self, property: "action"),
        EnumCase("GuardResult", Urgency.self, property: "urgency"),
        EnumCase("AccountSummary", CredentialState.self, property: "credentialState"),
        EnumCase("RolePolicy", OnExhausted.self, property: "onExhausted"),
        EnumCase("SwitchResult", ScopeSource.self, property: "scopeSource"),
        EnumCase("Lease", Lease.Kind.self, property: "kind"),
    ]

    @Test(arguments: Self.enums)
    func `wire enum values exactly match OpenAPI`(_ item: EnumCase) throws {
        let index = try OpenAPISchemaIndex.load()
        #expect(try index.enumValues(schema: "RoleInput") == Set(AgentRole.acceptedNames))
        let values = try index.enumValues(schema: item.schema, property: item.property)
        #expect(values == item.values, "Enum drift in \(item.schema).\(item.property ?? "enum")")
    }

    enum ObjectSchema: String, CaseIterable, Sendable {
        case accountSummary = "AccountSummary"
        case accountsDocument = "AccountsDocument"
        case window = "Window"
        case accountUsage = "AccountUsage"
        case usageDocument = "UsageDocument"
        case chainEntry = "ChainEntry"
        case chainDocument = "ChainDocument"
        case recommendation = "Recommendation"
        case recommendationDocument = "RecommendationDocument"
        case modelSlot = "ModelSlot"
        case currentAccount = "CurrentAccount"
        case agent = "Agent"
        case agentsDocument = "AgentsDocument"
        case heartbeatResult = "HeartbeatResult"
        case unregisterAgentRequest = "UnregisterAgentRequest"
        case unregisterAgentResult = "UnregisterAgentResult"
        case switchResult = "SwitchResult"
        case guardResult = "GuardResult"
        case lease = "Lease"
        case leasesDocument = "LeasesDocument"
        case policy = "Policy"
        case rolePolicy = "RolePolicy"
        case error = "Error"
    }

    @Test(arguments: ObjectSchema.allCases)
    func `populated DTO keys satisfy OpenAPI properties and required fields`(_ schema: ObjectSchema) throws {
        let index = try OpenAPISchemaIndex.load()
        let shape = try index.objectShape(schema: schema.rawValue)
        for value in try Self.fixtures(for: schema) {
            let object = try Self.object(value)
            let keys = Set(object.keys)
            #expect(
                keys.isSubset(of: shape.properties),
                "Undeclared \(schema.rawValue) properties: \(keys.subtracting(shape.properties).sorted())")
            #expect(
                shape.required.isSubset(of: keys),
                "Missing required \(schema.rawValue) properties: \(shape.required.subtracting(keys).sorted())")
        }
    }

    @Test(arguments: ObjectSchema.allCases)
    func `populated DTO values satisfy the complete OpenAPI schema`(_ schema: ObjectSchema) throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex.load())
        for value in try Self.fixtures(for: schema) {
            let violations = try validator.validate(json: Self.object(value), schema: schema.rawValue)
            #expect(violations.isEmpty, "\(schema.rawValue): \(violations)")
        }
    }

    @Test func `all documented examples validate against their declared schemas`() throws {
        let index = try OpenAPISchemaIndex.load()
        let examples = try index.examples()
        #expect(!examples.isEmpty)
        let validator = OpenAPIValidator(index: index)
        for example in examples {
            let violations = try validator.validate(json: example.value.json, schema: example.schema)
            #expect(violations.isEmpty, "\(example.location): \(violations)")
        }
    }

    @Test func `account usage inherits summary properties and requirements through allOf`() throws {
        let index = try OpenAPISchemaIndex.load()
        let summary = try index.objectShape(schema: "AccountSummary")
        let usage = try index.objectShape(schema: "AccountUsage")
        #expect(summary.properties.isSubset(of: usage.properties))
        #expect(summary.required.isSubset(of: usage.required))
        #expect(usage.properties.contains("windows"))
        #expect(usage.required.contains("floorPercent"))
        #expect(usage.required.contains("preferenceRank"))
    }

    @Test func `model slot schema declares an optional account key`() throws {
        let shape = try OpenAPISchemaIndex.load().objectShape(schema: "ModelSlot")
        #expect(shape.properties == ["model", "provider", "accountKey"])
        #expect(shape.required == ["model", "provider"])
    }

    @Test func `health schema preserves the legacy status alongside the versioned liveness response`() throws {
        let shape = try OpenAPISchemaIndex.load().objectShape(schema: "HealthDocument")
        #expect(shape.properties == ["schemaVersion", "ok", "status", "version"])
        #expect(shape.required == shape.properties)
    }

    @Test func `version schema declares the machine app version and API version`() throws {
        let shape = try OpenAPISchemaIndex.load().objectShape(schema: "VersionDocument")
        #expect(shape.properties == ["schemaVersion", "machine", "version", "apiVersion"])
        #expect(shape.required == shape.properties)
    }

    /// Exercise absent nullable values as well as populated fixtures: required keys must survive null encoding.
    @Test func `required nullable properties remain present in wire objects`() throws {
        let observation = AccountUsageObservation(
            ref: AccountRef(provider: .opencodego, source: .opencodegoAmbient, opaqueID: "fixture"))
        let views = AccountInventoryBuilder.build(mappings: [], observations: [observation])
        let evaluation = try #require(Fixtures.policyEngine().evaluate(
            PolicyInput(accounts: views, now: Fixtures.now)).accounts.first)
        let record = try AgentRecord(
            id: AgentID(validating: "fixture-agent"),
            registration: AgentRegistration(name: "Fixture", origin: "Tests", role: .executor),
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
        let cases: [(String, any Encodable, Set<String>)] = [
            ("AccountSummary", AccountSummaryDTO(view: evaluation.view), ["accountKey"]),
            ("AccountUsage", AccountUsageDTO(evaluation: evaluation), ["accountKey", "floorPercent", "preferenceRank"]),
            ("Window", WindowDTO(remainingPercent: nil), ["remainingPercent"]),
            ("Agent", AgentDTO(record: record, policy: .default, evaluation: nil, now: Fixtures.now), ["executor"]),
        ]
        let index = try OpenAPISchemaIndex.load()
        for (schema, value, nullableKeys) in cases {
            let shape = try index.objectShape(schema: schema)
            let object = try Self.object(value)
            #expect(shape.required.isSubset(of: Set(object.keys)), "Required keys absent from \(schema)")
            #expect(nullableKeys.isSubset(of: shape.required))
            for field in nullableKeys {
                #expect(object[field] is NSNull, "Expected explicit null for \(schema).\(field)")
            }
        }
    }

    private static func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(value)) as? [String: Any])
    }

    private static func fixtures(for schema: ObjectSchema) throws -> [any Encodable] {
        let outcome = Self.outcome()
        let evaluation = try #require(outcome.current)
        let summary = AccountSummaryDTO(view: evaluation.view)
        let usage = AccountUsageDTO(evaluation: evaluation, inUseBy: ["mini/fixture-agent"])
        let agent = try Self.agent(evaluation: outcome.evaluation)
        let chains = Dictionary(uniqueKeysWithValues: AgentRole.allCases.map { ($0, outcome.evaluation.chain) })
        switch schema {
        case .accountSummary: return [summary]
        case .accountsDocument: return [AccountsDocument(machine: Fixtures.mini, accounts: [summary])]
        case .window:
            return [WindowDTO(remainingPercent: 22, resetsAt: Fixtures.now.addingTimeInterval(600), windowMinutes: 300)]
        case .accountUsage: return [usage]
        case .usageDocument:
            return [UsageDocument(
                generatedAt: Fixtures.now,
                machine: Fixtures.mini,
                evaluation: outcome.evaluation,
                policy: .default,
                accounts: [usage],
                agents: [agent],
                fallbackChains: chains,
                warnings: [PolicyWarning("usage-unavailable")])]
        case .chainEntry: return try [#require(outcome.evaluation.chain.first)]
        case .chainDocument:
            return [
                ChainDocument(machine: Fixtures.mini, role: .planner, fallbackChain: outcome.evaluation.chain),
                ChainDocument(machine: Fixtures.mini, fallbackChains: chains),
            ]
        case .recommendation: return [outcome.recommendation]
        case .recommendationDocument:
            return try [
                RecommendationDocument(
                    machine: Fixtures.mini, outcome: outcome, warnings: [PolicyWarning("registry-update-failed")]),
                AgentBarJSON.decoder().decode(
                    RecommendationDocument.self, from: Data(DTOExamples.exhaustedRecommendation.utf8)),
            ]
        case .modelSlot:
            return try [
                #require(agent.executor),
                ModelSlot(model: "fixture-executor", provider: .codex),
                ModelSlotRequest(model: "fixture-executor", provider: .codex, accountKey: "codex-2"),
            ]
        case .currentAccount: return try [#require(agent.current)]
        case .agent, .agentsDocument, .heartbeatResult, .unregisterAgentRequest, .unregisterAgentResult:
            return Self.agentFixtures(for: schema, agent: agent)
        case .switchResult: return try Self.switchResults(outcome: outcome)
        case .guardResult: return [GuardResult(outcome: outcome)]
        case .lease, .leasesDocument: return Self.leaseFixtures(for: schema)
        case .policy: return [PolicyDTO(policy: .default)]
        case .rolePolicy:
            return [
                RolePolicyDTO(onExhausted: .wait, fallbackChain: .role(.executor), maxWaitMinutes: 60),
                RolePolicyDTO(onExhausted: .fallback, fallbackChain: .links([.account(key("codex-1"))])),
                RolePolicyDTO(onExhausted: .wait),
            ]
        case .error:
            return [
                ErrorDTO(error: "invalid-request", detail: "Fixture validation error"),
                ErrorDTO(error: "insufficient-scope", requiredScope: "accounts:switch"),
                ErrorDTO(error: "rate-limited", retryAfter: Fixtures.now),
            ]
        }
    }

    private static func agentFixtures(for schema: ObjectSchema, agent: AgentDTO) -> [any Encodable] {
        switch schema {
        case .agent: [agent]
        case .agentsDocument: [AgentsDocument(machine: Fixtures.mini, agents: [agent])]
        case .heartbeatResult:
            [
                HeartbeatResult(agent: agent, shouldSwitch: true),
                HeartbeatResult(agent: agent, shouldSwitch: false, warnings: [PolicyWarning("usage-unavailable")]),
            ]
        case .unregisterAgentRequest: [UnregisterAgentRequest(agentId: agent.id.rawValue)]
        case .unregisterAgentResult:
            [
                UnregisterAgentResult(agentId: agent.id, registered: true, releasedLeases: [self.lease().leaseId]),
                UnregisterAgentResult(agentId: agent.id, registered: false, releasedLeases: []),
            ]
        default: preconditionFailure("Expected an agent schema")
        }
    }

    private static func outcome() -> RecommendationOutcome {
        let observation = Fixtures.observation(
            "claude-2",
            windows: [Fixtures.sample(.weekly, 12)],
            error: "Fixture diagnostic")
        let views = AccountInventoryBuilder.build(
            mappings: Fixtures.standardConfig.accounts,
            observations: Fixtures.observations.filter { $0.ref != observation.ref } + [observation])
        return Fixtures.policyEngine().recommend(PolicyInput(
            role: .planner,
            accounts: views,
            current: key("claude-2"),
            now: Fixtures.now))
    }

    private static func lease() -> Lease {
        Lease(
            leaseId: LeaseID(rawValue: "lse_7Q2M4K")!,
            accountKey: key("codex-2"),
            machine: Fixtures.mini,
            agentId: AgentID(rawValue: "fixture-agent")!,
            scope: .agent,
            claimedAt: Fixtures.now,
            expiresAt: Fixtures.now.addingTimeInterval(600))
    }

    private static func leaseFixtures(for schema: ObjectSchema) -> [any Encodable] {
        if schema == .lease { return [self.lease()] }
        return [LeasesDocument(
            machine: Fixtures.mini,
            leases: [self.lease()],
            revision: 3,
            cursor: "fixture-cursor",
            removed: [LeaseID(rawValue: "lse_000002")!])]
    }

    private static func agent(evaluation: PolicyEvaluation) throws -> AgentDTO {
        let registration = AgentRegistration(
            name: "Fixture agent",
            origin: "Tests",
            role: evaluation.role,
            avatar: "https://example.com/fixture.png",
            currentTask: "Validate wire contracts",
            planner: ModelSlot(model: "fixture-planner", provider: .claude, accountKey: key("claude-1")),
            executor: ModelSlot(model: "fixture-executor", provider: .opencodego, accountKey: key("opencodego")),
            current: CurrentAccount(provider: .opencodego, accountKey: key("opencodego"), accountId: "token-account:x"),
            pid: 12345,
            handoffFrom: "studio/fixture-parent")
        let record = try AgentRecord(
            id: AgentID(validating: "fixture-agent"),
            registration: registration,
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
        let agent = AgentDTO(record: record, policy: .default, evaluation: evaluation, now: Fixtures.now)
        _ = try #require(agent.preferenceRank)
        return agent
    }

    private static func switchResults(outcome: RecommendationOutcome) throws -> [SwitchResult] {
        let intent = try SwitchIntent(
            agentID: AgentID(validating: "fixture-agent"),
            target: .account(key("codex-2")),
            from: key("codex-1"))
        let plan = try SwitchPlanner.plan(intent, outcome: outcome, policy: .default).get()
        return [
            SwitchResult(
                plan: plan,
                applied: true,
                outcome: SwitchOutcome(
                    env: SwitchEnvironment(
                        codexHome: "fixture/codex",
                        grokHome: "fixture/grok",
                        unset: ["OPENAI_API_KEY"]),
                    leaseID: "fixture-lease",
                    leaseExpiresAt: Fixtures.now.addingTimeInterval(600),
                    warnings: ["fixture-warning"])),
        ] + SwitchRefusalCode.allCases.map { code in
            SwitchResult(
                plan: plan,
                applied: false,
                refusal: SwitchRefusal(code: code, detail: "Fixture refusal"))
        }
    }
}

struct OpenAPISchemaIndexTests {
    private static let fixture = #"""
    paths:
      schemas:
        Choices:
          enum: [outside]
    components:
      parameters:
        Choices:
          enum: [outside]
      schemas:
        Choices:
          type: string
          enum: [first, 'second', "third"]
        Base:
          type: object
          description: |
            properties:
              decoy: ignored
            required: [decoy]
            enum: [decoy]
          required: [id]
          properties:
            id: { type: string }
            inline: { type: string, enum: [first, 'second', "third"] }
            block:
              type: string
              enum: [first, 'second', "third"]
            nested:
              type: object
              required: [child]
              properties:
                child: { type: string, enum: [nested-only] }
        Derived:
          allOf:
            - $ref: '#/components/schemas/Base'
            - type: object
              required: [extra]
              properties:
                extra: { type: boolean }
        OptionalOnly:
          type: object
          properties:
            optional: { type: string }
        NoProperties:
          type: object
      responses:
        Choices:
          enum: [outside]
    """#

    @Test(arguments: [nil, "inline", "block"] as [String?])
    func `extracts root and property enums only within schemas`(_ property: String?) throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let values = try index.enumValues(schema: property == nil ? "Choices" : "Base", property: property)
        #expect(values == ["first", "second", "third"])
    }

    @Test func `extracts direct keys and allOf without nested or description leakage`() throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let base = try index.objectShape(schema: "Base")
        #expect(base.properties == ["id", "inline", "block", "nested"])
        #expect(base.required == ["id"])
        let derived = try index.objectShape(schema: "Derived")
        #expect(derived.properties == base.properties.union(["extra"]))
        #expect(derived.required == ["id", "extra"])
        let optional = try index.objectShape(schema: "OptionalOnly")
        #expect(optional.properties == ["optional"])
        #expect(optional.required.isEmpty)
    }

    @Test(arguments: ["Absent", "Choices", "NoProperties"])
    func `missing object declarations fail instead of passing empty checks`(_ schema: String) throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try index.objectShape(schema: schema)
        }
    }

    @Test(arguments: [nil, "id", "absent", "nested"] as [String?])
    func `missing enum declarations fail instead of returning an empty set`(_ property: String?) throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try index.enumValues(schema: "Base", property: property)
        }
    }

    @Test(arguments: ["", "components:\n  parameters:\n    Choices:\n      enum: [first]"])
    func `missing components schemas cannot produce an index`(_ yaml: String) {
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: yaml)
        }
    }

    @Test(arguments: ["enum: [first,", "enum: []", "enum: [first, first]", "enum:\n        - first"])
    func `malformed or unsupported enum lists fail loudly`(_ declaration: String) {
        let yaml = "components:\n  schemas:\n    Choices:\n      type: string\n      \(declaration)\n"
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: yaml).enumValues(schema: "Choices")
        }
    }

    @Test(arguments: ["Absent", "Derived"])
    func `unresolved or cyclic allOf references fail loudly`(_ reference: String) {
        let yaml = Self.fixture.replacingOccurrences(
            of: "- $ref: '#/components/schemas/Base'",
            with: "- $ref: '#/components/schemas/\(reference)'")
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: yaml).objectShape(schema: "Derived")
        }
    }

    @Test(arguments: [
        "required: [id,",
        "required: [undeclared]",
        "required:\n        - id",
    ])
    func `malformed or inconsistent object requirements fail loudly`(_ declaration: String) {
        let yaml = """
        components:
          schemas:
            Object:
              type: object
              \(declaration)
              properties:
                id: { type: string }
        """
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPISchemaIndex(yaml: yaml).objectShape(schema: "Object")
        }
    }
}

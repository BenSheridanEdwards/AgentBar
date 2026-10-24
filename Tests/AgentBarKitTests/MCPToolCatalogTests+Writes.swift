import Foundation
import Testing
@testable import AgentBarKit

extension MCPToolCatalogTests {
    @Test
    func `write tool input schemas preserve the complete OpenAPI request constraints`() async throws {
        let index = try OpenAPISchemaIndex.load()
        let tools = try await Self.catalog()
        let components = [
            "register_agent": "RegisterAgentRequest", "heartbeat": "HeartbeatRequest",
            "unregister_agent": "UnregisterAgentRequest", "switch_account": "SwitchRequest",
        ]
        for (name, component) in components {
            let tool = try #require(tools.first { $0["name"] as? String == name })
            let actual = try OpenAPIValue(json: #require(tool["inputSchema"]))
            let expected = try index.definition(named: component)
            #expect(
                try Self.requestConstraints(actual, index: index) ==
                    Self.requestConstraints(expected, index: index),
                "\(name) must match \(component)")
        }
    }

    @Test
    func `write annotations describe destructive and repeatable effects`() async throws {
        let tools = try await Self.catalog()
        let expected: [String: [String: Bool]] = [
            "register_agent": ["destructiveHint": false, "openWorldHint": false],
            "heartbeat": ["idempotentHint": true, "openWorldHint": false],
            "unregister_agent": ["destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            "switch_account": ["destructiveHint": true, "idempotentHint": false, "openWorldHint": false],
        ]
        for (name, annotations) in expected {
            let tool = try #require(tools.first { $0["name"] as? String == name })
            #expect(tool["annotations"] as? [String: Bool] == annotations)
        }
    }

    @Test(arguments: MCPProtocolVersion.allCases)
    func `initialize explains the static agent lifecycle without account identities`(
        _ version: MCPProtocolVersion) async throws
    {
        let ordinary = try await Self.instructions(service: ServiceFixture().service, version: version)
        let marked = try await Self.instructions(service: APILeakFixture().service, version: version)
        #expect(ordinary == marked)
        for fragment in [
            "guard", "before each unit", "register_agent", "start", "heartbeat", "120",
            "unregister_agent", "exit", "step boundaries", "handoffRequired", "switch-provider",
            "wait", "apply", "grant",
        ] {
            #expect(ordinary.contains(fragment), "Instructions must explain \(fragment)")
        }
        for pattern in [#"[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}"#, #"/(Users|home)/"#, #"\b(abt_|sk-)[A-Za-z0-9_-]+"#] {
            #expect(ordinary.range(of: pattern, options: .regularExpression) == nil)
        }
    }

    private static func instructions(service: AgentBarService, version: MCPProtocolVersion) async throws -> String {
        let server = try MCPToolFixtures.server(service: service)
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize.replacingOccurrences(of: MCPProtocolVersion.latest.rawValue, with: version.rawValue),
        ], server: server)
        #expect(responses.count == 1)
        let result = try MCPFixtures.object(#require(responses.first)["result"])
        return try #require(result["instructions"] as? String)
    }

    /// Resolve references and omit prose; redundant identifier bounds are already enforced by the API patterns.
    private static func requestConstraints(_ schema: OpenAPIValue, index: OpenAPISchemaIndex) throws -> OpenAPIValue {
        guard var fields = schema.object else {
            if let values = schema.array {
                return try .array(values.map { try Self.requestConstraints($0, index: index) })
            }
            return schema
        }
        if let reference = fields["$ref"]?.string {
            let component = String(reference.dropFirst("#/components/schemas/".count))
            return try Self.requestConstraints(index.definition(named: component), index: index)
        }
        if let branches = fields["allOf"]?.array, branches.count == 1 {
            return try Self.requestConstraints(branches[0], index: index)
        }
        fields.removeValue(forKey: "description")
        fields.removeValue(forKey: "examples")
        let lengths = ["^[a-z0-9][a-z0-9._-]{0,47}$": 48.0, "^[a-z0-9][a-z0-9-]{0,31}$": 32.0]
        if let pattern = fields["pattern"]?.string, let maximum = lengths[pattern] {
            fields["minLength"] = fields["minLength"] ?? .number(1)
            fields["maxLength"] = fields["maxLength"] ?? .number(maximum)
        }
        for key in ["type", "enum", "required"] {
            if let values = fields[key]?.array, values.allSatisfy({ $0.string != nil }) {
                fields[key] = .array(values.compactMap(\.string).sorted().map(OpenAPIValue.string))
            }
        }
        return try .object(fields.mapValues { try Self.requestConstraints($0, index: index) })
    }
}

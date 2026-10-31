import Foundation
import Testing
@testable import AgentBarKit

struct MCPToolCatalogTests {
    private static let names = [
        "get_usage", "list_accounts", "recommend_account", "guard",
        "switch_account", "register_agent", "heartbeat", "unregister_agent",
    ]
    private static let outputs = [
        "get_usage": "UsageDocument", "list_accounts": "AccountsDocument",
        "recommend_account": "RecommendationDocument", "guard": "GuardResult",
        "switch_account": "SwitchResult", "register_agent": "Agent",
        "heartbeat": "HeartbeatResult", "unregister_agent": "UnregisterAgentResult",
    ]

    @Test(arguments: MCPProtocolVersion.allCases)
    func `tools list has eight stable names and version appropriate metadata`(
        _ version: MCPProtocolVersion) async throws
    {
        let tools = try await Self.catalog(version: version)
        #expect(tools.compactMap { $0["name"] as? String } == Self.names)
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let documentation = try String(contentsOf: root.appendingPathComponent("docs/mcp.md"), encoding: .utf8)
        let reference = try #require(documentation.components(separatedBy: "## Tool reference\n").dropFirst().first)
            .components(separatedBy: "\n## ")[0]
        let documentedNames = reference.components(separatedBy: .newlines)
            .filter { $0.hasPrefix("| `") }
            .compactMap { $0.split(separator: "`").dropFirst().first.map(String.init) }
        #expect(documentedNames == tools.compactMap { $0["name"] as? String })
        for tool in tools {
            let input = try MCPFixtures.object(tool["inputSchema"])
            #expect(input["type"] as? String == "object")
            #expect(input["additionalProperties"] as? Bool == false)
            #expect(tool["description"] is String)
            #expect((tool["title"] is String) == (version >= .v2025_06_18))
            #expect((tool["outputSchema"] != nil) == (version >= .v2025_06_18))
            #expect((tool["annotations"] != nil) == (version >= .v2025_03_26))
            if version >= .v2025_03_26 {
                let annotations = try MCPFixtures.object(tool["annotations"])
                #expect(annotations["openWorldHint"] as? Bool == false)
            }
        }
    }

    @Test
    func `read tool input enums identifiers and required fields match the API contract`() async throws {
        let index = try OpenAPISchemaIndex.load()
        let tools = try await Self.catalog()
        try #require(tools.count == 8)
        let heartbeat = try #require(index.definition(named: "HeartbeatRequest").object?["properties"]?.object)
        let agentID = try #require(heartbeat["agentId"]?.object)
        let accountKey = try #require(index.definition(named: "AccountKey").object)
        let switchTarget = try #require(index.definition(named: "SwitchRequest")
            .object?["properties"]?.object?["target"]?.object)
        let expectedProperties: [String: Set<String>] = [
            "get_usage": ["role", "agentId", "provider", "include"],
            "list_accounts": ["provider"], "recommend_account": ["role", "agentId", "current"],
            "guard": ["agentId", "role", "current"],
        ]
        for tool in tools.prefix(4) {
            let name = try #require(tool["name"] as? String)
            let input = try MCPFixtures.object(tool["inputSchema"])
            let properties = try MCPFixtures.object(input["properties"])
            #expect(Set(properties.keys) == expectedProperties[name])
            #expect(Set(input["required"] as? [String] ?? []) == (name == "guard" ? ["agentId"] : []))
            for (property, schema) in [("role", "RoleInput"), ("provider", "Provider")]
                where properties[property] != nil
            {
                let values = try #require(MCPFixtures.object(properties[property])["enum"] as? [String])
                #expect(try Set(values) == (index.enumValues(schema: schema)))
            }
            if let identifier = properties["agentId"] {
                let shape = try MCPFixtures.object(identifier)
                #expect(shape["pattern"] as? String == agentID["pattern"]?.string)
                #expect(shape["maxLength"] as? Double == agentID["maxLength"]?.number)
                #expect(shape["minLength"] as? Int == 1)
            }
            if let current = properties["current"] {
                let shape = try MCPFixtures.object(current)
                #expect(shape["pattern"] as? String == accountKey["pattern"]?.string)
                #expect(shape["maxLength"] as? Double == switchTarget["maxLength"]?.number)
                #expect(shape["minLength"] as? Int == 1)
            }
        }
        let usage = try MCPFixtures.object(MCPFixtures.object(tools[0]["inputSchema"])["properties"])
        let include = try MCPFixtures.object(usage["include"])
        #expect(include["type"] as? String == "array")
        #expect(include["maxItems"] as? Int == 4)
        #expect(include["uniqueItems"] as? Bool == true)
        let included = try #require(MCPFixtures.object(include["items"])["enum"] as? [String])
        let paths = try OpenAPIValue.parse(#require(index.paths))
        let parameters = try #require(paths.object?["/api/v1/usage"]?.object?["get"]?
            .object?["parameters"]?.array)
        let documentedInclude = try #require(parameters.first { $0.object?["name"]?.string == "include" })
        let documentedValues = try #require(documentedInclude.object?["schema"]?.object?["items"]?
            .object?["enum"]?.array)
        #expect(Set(included) == Set(documentedValues.compactMap(\.string)))
    }

    @Test
    func `output schemas keep OpenAPI required fields types and recommendation enums`() async throws {
        let index = try OpenAPISchemaIndex.load()
        let tools = try await Self.catalog()
        try #require(tools.count == 8)
        for tool in tools {
            let name = try #require(tool["name"] as? String)
            let component = try #require(Self.outputs[name])
            let expected = try index.objectShape(schema: component)
            let output = try MCPFixtures.object(tool["outputSchema"])
            #expect(output["type"] as? String == "object")
            #expect(output["additionalProperties"] as? Bool == true)
            #expect(Set(output["required"] as? [String] ?? []) == expected.required)
            let properties = try MCPFixtures.object(output["properties"])
            #expect(expected.required.isSubset(of: Set(properties.keys)))
            #expect(Set(properties.keys).isSubset(of: expected.properties))
            let documented = try #require(index.definition(named: component).object?["properties"]?.object)
            for (key, value) in properties {
                let property = try MCPFixtures.object(value)
                let hasEnum = component == "RecommendationDocument" && ["modelHint", "exhaustedReason"].contains(key)
                #expect(Set(property.keys) == (hasEnum ? ["type", "enum"] : ["type"]))
                if hasEnum {
                    let values = try #require(property["enum"] as? [String])
                    #expect(try Set(values) == index.enumValues(schema: component, property: key))
                }
                #expect(try OpenAPIValue(json: #require(property["type"])) ==
                    Self.jsonType(#require(documented[key]), index: index))
            }
        }
    }

    @Test
    func `annotations warn that guard and recommendation may refresh agent heartbeats`() async throws {
        let tools = try await Self.catalog()
        try #require(tools.count == 8)
        for tool in tools.prefix(4) {
            let name = try #require(tool["name"] as? String)
            let annotations = try MCPFixtures.object(tool["annotations"])
            let readOnly = name == "get_usage" || name == "list_accounts"
            #expect(annotations["readOnlyHint"] as? Bool == readOnly)
            if !readOnly { #expect(annotations["idempotentHint"] as? Bool == true) }
        }
    }

    @Test(arguments: [false, true])
    func `all tools remain listed and descriptions state the session grant`(_ readOnly: Bool) async throws {
        let tools = try await Self.catalog(readOnly: readOnly)
        #expect(tools.compactMap { $0["name"] as? String } == Self.names)
        let switchTool = try #require(tools.first { $0["name"] as? String == "switch_account" })
        #expect(try #require(switchTool["description"] as? String).hasSuffix(
            "apply:true is disabled in this session; Agent Bar must be started with --allow-switch or mcp.allowSwitch"))
        for tool in tools.suffix(3) {
            let description = try #require(tool["description"] as? String)
            #expect(description.hasSuffix(readOnly
                    ? "Requires the agents:write grant; disabled in this session."
                    : "The agents:write grant is enabled in this session."))
        }
        let enabled = try await Self.catalog(allowSwitch: true)
        let enabledSwitch = try #require(enabled.first { $0["name"] as? String == "switch_account" })
        #expect(try #require(enabledSwitch["description"] as? String).hasSuffix(
            "apply:true is enabled in this session by the accounts:switch grant."))
    }

    static func catalog(
        version: MCPProtocolVersion = .latest,
        readOnly: Bool = false,
        allowSwitch: Bool? = nil) async throws -> [[String: Any]]
    {
        let grant = try MCPGrant.resolve(allowSwitchFlag: allowSwitch, readOnly: readOnly, config: nil).get()
        let server = AgentBarMCP.server(
            backend: APIFixtureBackend(value: ServiceFixture().service), grants: grant, appVersion: nil)
        let responses = try await MCPFixtures.exchange([
            MCPFixtures.initialize.replacingOccurrences(of: MCPProtocolVersion.latest.rawValue, with: version.rawValue),
            #"{"jsonrpc":"2.0","id":"catalog","method":"tools/list"}"#,
        ], server: server)
        #expect(responses.count == 2)
        let response = try #require(responses.last)
        #expect(response["id"] as? String == "catalog")
        let result = try MCPFixtures.object(response["result"])
        #expect(result["nextCursor"] == nil)
        return try #require(result["tools"] as? [[String: Any]])
    }

    private static func jsonType(_ schema: OpenAPIValue, index: OpenAPISchemaIndex) throws -> OpenAPIValue {
        let object = try #require(schema.object)
        if let type = object["type"] { return type }
        if let reference = object["$ref"]?.string {
            let name = String(reference.dropFirst("#/components/schemas/".count))
            return try self.jsonType(index.definition(named: name), index: index)
        }
        if let branches = object["allOf"]?.array, branches.count == 1 {
            return try self.jsonType(branches[0], index: index)
        }
        let branches = try #require(object["oneOf"]?.array)
        return try .array(branches.map { try self.jsonType($0, index: index) })
    }
}

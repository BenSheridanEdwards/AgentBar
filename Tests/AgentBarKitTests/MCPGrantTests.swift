import AgentBarKit
import Foundation
import Testing

struct MCPGrantTests {
    @Test(arguments: [nil, "{}", #"{"mcp":{}}"#] as [String?])
    func `missing or unreadable config grants read and agent writes by default`(json: String?) throws {
        let grant = try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: false, config: self.load(json)).get()
        #expect(grant.scopes == [.read, .agentsWrite])
        #expect(grant.switchSource.rawValue == "default")
    }

    @Test(arguments: [false, true])
    func `configured boolean determines switch grant and source`(allowSwitch: Bool) throws {
        let config = try self.load(#"{"mcp":{"allowSwitch":\#(allowSwitch)}}"#)
        let grant = try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: false, config: config).get()
        let expected: Set<APIScope> = allowSwitch ? [.read, .agentsWrite, .accountsSwitch] : [.read, .agentsWrite]
        #expect(grant.scopes == expected)
        #expect(grant.switchSource == .config)
    }

    @Test(arguments: [false, true], [
        nil,
        "{}",
        #"{"mcp":{"allowSwitch":false}}"#,
        #"{"mcp":{"allowSwitch":true}}"#,
    ] as [String?])
    func `explicit switch flags override config and unavailable config`(flag: Bool, json: String?) throws {
        let grant = try MCPGrant.resolve(allowSwitchFlag: flag, readOnly: false, config: self.load(json)).get()
        let expected: Set<APIScope> = flag ? [.read, .agentsWrite, .accountsSwitch] : [.read, .agentsWrite]
        #expect(grant.scopes == expected)
        #expect(grant.switchSource == .flag)
    }

    @Test(arguments: [nil, false] as [Bool?], [
        nil,
        "{}",
        #"{"mcp":{"allowSwitch":false}}"#,
        #"{"mcp":{"allowSwitch":true}}"#,
    ] as [String?])
    func `read only removes all write grants including configured switch opt in`(flag: Bool?, json: String?) throws {
        let grant = try MCPGrant.resolve(allowSwitchFlag: flag, readOnly: true, config: self.load(json)).get()
        #expect(grant.scopes == [.read])
        #expect(grant.switchSource == .flag)
    }

    @Test(arguments: [
        nil,
        "{}",
        #"{"mcp":{"allowSwitch":false}}"#,
        #"{"mcp":{"allowSwitch":true}}"#,
        #"{"mcp":{"allowSwitch":"yes"}}"#,
    ] as [String?])
    func `read only conflicts with explicit switch opt in regardless of config`(json: String?) throws {
        let result = try MCPGrant.resolve(allowSwitchFlag: true, readOnly: true, config: self.load(json))
        #expect(result == .failure(.conflict))
    }

    @Test(arguments: [#""yes""#, "1", "null", "[]", "{}"])
    func `invalid configured opt in cannot grant switching`(value: String) throws {
        let config = try #require(try self.load(#"{"mcp":{"allowSwitch":\#(value)}}"#))
        #expect(config.issues.contains { $0.path == "mcp.allowSwitch" && $0.code == .invalidValue })
        let grant = try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: false, config: config).get()
        #expect(grant.scopes == [.read, .agentsWrite])
        #expect(grant.switchSource == .defaultValue)
    }

    @Test
    func `unknown scope settings cannot grant peer access`() throws {
        let config = try self.load(#"{"mcp":{"allowSwitch":true,"scopes":["peer"]}}"#)
        let grant = try MCPGrant.resolve(allowSwitchFlag: nil, readOnly: false, config: config).get()
        #expect(grant.scopes == [.read, .agentsWrite, .accountsSwitch])
        #expect(!grant.scopes.contains(.peer))
    }

    private func load(_ json: String?) throws -> AgentBarConfigLoader.Loaded? {
        try json.map { try AgentBarConfigLoader.decode(Data($0.utf8)) }
    }
}

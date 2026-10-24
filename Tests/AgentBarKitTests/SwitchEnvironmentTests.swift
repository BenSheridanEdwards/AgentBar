import AgentBarKit
import Foundation
import Testing

struct SwitchEnvironmentTests {
    @Test func `automatic diagnostics redact switch paths including nested outcomes`() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let codexHome = root.appendingPathComponent("codex-home").path
        let grokHome = root.appendingPathComponent("grok-home").path
        let environment = SwitchEnvironment(
            codexHome: codexHome,
            grokHome: grokHome,
            unset: ["OPENAI_API_KEY", "GROK_OAUTH_TOKEN"])
        let outcome = SwitchOutcome(env: environment)
        var dumped = ""
        dump(outcome, to: &dumped)
        for diagnostic in [
            environment.description,
            environment.debugDescription,
            String(describing: environment),
            String(reflecting: environment),
            String(describing: outcome),
            String(reflecting: outcome),
            dumped,
        ] {
            #expect(!diagnostic.contains(codexHome))
            #expect(!diagnostic.contains(grokHome))
            #expect(!diagnostic.contains(root.path))
            #expect(!diagnostic.contains("OPENAI_API_KEY"))
            #expect(!diagnostic.contains("GROK_OAUTH_TOKEN"))
        }
        #expect(environment.description == "SwitchEnvironment(4 entries; redacted)")
        #expect(environment.debugDescription == environment.description)
        #expect(environment.codexHome == codexHome)
        #expect(environment.grokHome == grokHome)
        #expect(environment.unset == ["OPENAI_API_KEY", "GROK_OAUTH_TOKEN"])
    }

    @Test func `empty environment diagnostics remain count only`() {
        let environment = SwitchEnvironment()
        #expect(environment.description == "SwitchEnvironment(0 entries; redacted)")
        #expect(environment.debugDescription == environment.description)
        #expect(String(reflecting: environment) == environment.description)
    }

    @Test func `typed environment preserves the existing wire keys and values`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let codexHome = root.appendingPathComponent("codex-home").path
        let grokHome = root.appendingPathComponent("grok-home").path
        let environment = SwitchEnvironment(
            codexHome: codexHome,
            grokHome: grokHome,
            unset: ["OPENAI_API_KEY", "GROK_OAUTH_TOKEN"])
        let dto = SwitchEnvDTO(outcome: SwitchOutcome(env: environment))
        let data = try AgentBarJSON.encoder().encode(dto)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        let expected: NSDictionary = [
            "CODEX_HOME": codexHome,
            "GROK_HOME": grokHome,
            "unset": ["OPENAI_API_KEY", "GROK_OAUTH_TOKEN"],
        ]
        #expect(object == expected)
        #expect(try AgentBarJSON.decoder().decode(SwitchEnvDTO.self, from: data) == dto)
    }

    @Test(arguments: [SwitchScope.agent, .machine])
    func `unset only environment survives agent projection and is omitted for machine scope`(
        _ scope: SwitchScope) throws
    {
        let intent = try SwitchIntent(
            agentID: AgentID(validating: "fixture-agent"),
            target: .account(key("codex-2")),
            scope: scope,
            from: key("codex-1"))
        let recommendation = Fixtures.policyEngine().recommend(PolicyInput(
            accounts: Fixtures.workedInventory,
            current: key("codex-1"),
            now: Fixtures.now))
        let plan = try SwitchPlanner.plan(intent, outcome: recommendation, policy: .default).get()
        let outcome = SwitchOutcome(env: SwitchEnvironment(unset: ["CODEX_HOME", "OPENAI_API_KEY"]))
        let result = SwitchResult(plan: plan, applied: true, outcome: outcome)
        if scope == .agent {
            let dto = try #require(result.env)
            let data = try AgentBarJSON.encoder().encode(dto)
            #expect(String(bytes: data, encoding: .utf8) == #"{"unset":["CODEX_HOME","OPENAI_API_KEY"]}"#)
        } else {
            #expect(result.env == nil)
        }
        #expect(SwitchResult(plan: plan, applied: true, outcome: SwitchOutcome()).env == nil)
    }
}

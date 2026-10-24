import Foundation
import Testing
@testable import AgentBarKit

struct AgentBarAPIRedactionLeakTests {
    @Test(arguments: APILeakMarkers.values)
    func `leak checks reject seeded identities in a response`(_ marker: String) throws {
        let response = try APIResponse(
            status: 200,
            body: AgentBarJSON.encoder().encode(ErrorDTO(error: "fixture", detail: marker)))
        #expect(try !APILeakMarkers.leaks(in: response).isEmpty)
    }

    @Test(arguments: [200, 409, 422], [false, true])
    func `switch home exception is restricted to successful applied responses`(status: Int, applied: Bool) throws {
        let response = try APIResponse(status: status, body: JSONSerialization.data(withJSONObject: [
            "applied": applied, "env": ["CODEX_HOME": APILeakMarkers.switchHome],
        ]))
        let leaks = try APILeakMarkers.leaks(in: response, permitsSwitchHome: true)
        #expect(leaks.isEmpty == (status == 200 && applied))
    }

    @Test func `switch home exception never covers warning fields or other environment values`() throws {
        let response = try APIResponse(status: 200, body: JSONSerialization.data(withJSONObject: [
            "applied": true,
            "env": ["CODEX_HOME": APILeakMarkers.switchHome, "unexpected": APILeakMarkers.home],
            "warnings": [APILeakMarkers.email, APILeakMarkers.token],
        ]))
        let leaks = try APILeakMarkers.leaks(in: response, permitsSwitchHome: true)
        #expect(Set(leaks) == Set([APILeakMarkers.home, APILeakMarkers.email, APILeakMarkers.token]))
    }

    @Test(arguments: APIContractFixtures.entries, APIContractCredential.allCases)
    func `every route and token kind keeps seeded identities out of its response`(
        entry: APIRouteTable.Entry, credential: APIContractCredential) async throws
    {
        let fixture = APILeakFixture()
        try await fixture.seed()
        var request = try APIContractFixtures.request(entry: entry, credential: credential)
        if entry.route == .v1AgentsRegister {
            request.body = try AgentBarJSON.encoder().encode(APILeakFixture.registration())
        }
        let response = await fixture.handler(credential: credential).handle(request)
        #expect(try response.status == APIContractFixtures.expectedStatus(entry, credential: credential))
        try AgentBarAPIContractTests.validate(response, entry: entry)
        #expect(try APILeakMarkers.leaks(in: response).isEmpty)
    }

    @Test func `redacted agent fields remain useful and canonical account IDs and avatars survive`() async throws {
        let fixture = APILeakFixture()
        try await fixture.seed()
        let handler = fixture.handler()
        let response = await handler.handle(APIFixtures.request("/api/v1/usage", query: [("include", "agents")]))
        try #require(response.status == 200)
        let document = try AgentBarJSON.decoder().decode(UsageDocument.self, from: response.body)
        let agent = try #require(document.agents?.first)
        #expect(agent.id == ServiceFixture.id)
        #expect(agent.name == "[redacted-email]")
        #expect(agent.origin == "~")
        #expect(agent.planner?.model == "[redacted-email]")
        #expect(agent.executor?.model == "[redacted-token]")
        #expect(agent.current?.accountId == "redacted")
        #expect(agent.handoffFrom == "[redacted-token]")
        #expect(agent.avatar == APILeakFixture.avatar)
        #expect(agent.currentTask?.contains("[redacted-email]") == true)
        #expect(agent.currentTask?.contains("[redacted-token]") == true)
        let account = try #require(document.accounts.first { $0.accountKey == key("codex-1") })
        #expect(account.accountId == "codex-managed:6f0c2a1e-0000-4000-8000-000000000001")
        #expect(account.label == "[redacted-email]")
        #expect(account.error?.contains("[redacted-email]") == true)
        #expect(try APILeakMarkers.leaks(in: response).isEmpty)
    }

    @Test(arguments: APILeakScenario.allCases, APIContractCredential.allCases)
    func `errors refusals and conditional responses never disclose seeded identities`(
        scenario: APILeakScenario, credential: APIContractCredential) async throws
    {
        let fixture = APILeakFixture(refusal: scenario.refusal, failingUsage: scenario == .usageUnavailable)
        try await fixture.seed()
        let handler = fixture.handler(credential: credential)
        var request = try scenario.request(credential: credential)
        if scenario == .notModified {
            let initial = await handler.handle(request)
            request.ifNoneMatch = initial.headers.first { $0.0 == "ETag" }?.1
        }
        let response = await handler.handle(request)
        #expect(response.status == scenario.expectedStatus(credential: credential))
        if let entry = APIContractFixtures.entries.first(where: { $0.path == request.path }) {
            try AgentBarAPIContractTests.validate(response, entry: entry)
        }
        #expect(try APILeakMarkers.leaks(in: response).isEmpty)
        if [.conflict, .refusal, .switchUnavailable].contains(scenario), response.status == scenario.status {
            let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
            #expect(result.env == nil)
            #expect(!result.applied)
            #expect(result.refusal?.detail.contains("[redacted-email]") == true)
            #expect(result.refusal?.detail.contains("[redacted-token]") == true)
        }
    }

    @Test(arguments: APIContractCredential.allCases, [nil, false, true] as [Bool?])
    func `only an applied switch returns its home to a switch principal`(
        credential: APIContractCredential, apply: Bool?) async throws
    {
        let fixture = APILeakFixture()
        try await fixture.seed()
        var request = try APILeakScenario.refusal.request(credential: credential)
        request.body = try AgentBarJSON.encoder().encode(SwitchRequest(
            agentId: ServiceFixture.id.rawValue, target: "codex-2", scope: .agent, apply: apply))
        let response = await fixture.handler(credential: credential).handle(request)
        let expected = credential.authenticated ? (credential.scopes.contains(.accountsSwitch) ? 200 : 403) : 401
        try #require(response.status == expected)
        try AgentBarAPIContractTests.validate(response, entry: #require(APIContractFixtures.entries.first {
            $0.path == request.path
        }))
        let applied = expected == 200 && apply == true
        #expect(try APILeakMarkers.leaks(in: response, permitsSwitchHome: applied).isEmpty)
        if expected == 200 {
            let result = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
            #expect(result.applied == applied)
            #expect(result.env?.CODEX_HOME == (applied ? APILeakMarkers.switchHome : nil))
            if applied {
                #expect(result.warnings.contains("[redacted-email]"))
                #expect(result.warnings.contains("[redacted-token]"))
            }
        }
    }

    @Test(arguments: APIContractCredential.allCases)
    func `rate limit responses never echo credential or input identities`(
        _ credential: APIContractCredential) async throws
    {
        let fixture = APILeakFixture()
        let handler = fixture.handler(credential: credential)
        var request = APIFixtures.request("/api/v1/usage", query: [(APILeakMarkers.email, APILeakMarkers.token)])
        request.authorization = credential.authorization
        var response = await handler.handle(request)
        for _ in 0..<21 {
            response = await handler.handle(request)
            #expect(try APILeakMarkers.leaks(in: response).isEmpty)
        }
        #expect(response.status == 429)
        #expect(response.headers.contains { $0.0 == "Retry-After" })
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "rate-limited")
    }
}

enum APILeakMarkers {
    static let email = "fixture.person@example.test"
    static let home = "/Users/fixture-user"
    static let token = "abt_" + String(repeating: "x", count: 43)
    static let rawAccount = "chatgpt-acct-fixture"
    static let detail = email + " " + home + "/project " + token
    static let switchHome = home + "/agent-home"
    static let values = [email, home, token, rawAccount, APIFixtures.token]

    static func leaks(in response: APIResponse, permitsSwitchHome: Bool = false) throws -> [String] {
        guard !response.body.isEmpty else { return [] }
        var object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        if permitsSwitchHome, response.status == 200, object["applied"] as? Bool == true,
           var environment = object["env"] as? [String: Any],
           environment["CODEX_HOME"] as? String == self.switchHome
        {
            // Remove only the exact documented field and expected fixture path, never the entire env object.
            environment.removeValue(forKey: "CODEX_HOME")
            object["env"] = environment
        }
        let normalized = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        return self.values.filter { normalized.range(of: Data($0.utf8)) != nil }
    }
}

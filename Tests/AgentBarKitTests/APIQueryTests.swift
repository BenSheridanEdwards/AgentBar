import AgentBarKit
import Foundation
import Testing

struct APIQueryTests {
    @Test(arguments: [
        ("usage", [("role", "chef")]),
        ("usage", [("role", "planner"), ("role", "executor")]),
        ("usage", [("bogus", "1")]),
        ("usage", [("agent", "")]),
        ("usage", [("agent", "Bad Id")]),
        ("usage", [("provider", "unknown")]),
        ("usage", [("include", "agents,unknown")]),
        ("usage", [("include", "agents,")]),
        ("recommend", [("current", "Bad Key")]),
        ("agents", [("includeStale", "1")]),
        ("accounts", [("role", "planner")]),
        ("version", [("bogus", "1")]),
        ("peers", [("since", "c_1")]),
    ])
    func `invalid query values return a versioned bad request`(row: (String, [(String, String)])) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let response = await handler.handle(APIFixtures.request(
            "/api/v1/\(row.0)", query: row.1.map { ($0.0, Optional($0.1)) }))
        #expect(response.status == 400)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "invalid-request")
    }

    @Test(arguments: ["agents", "leases"])
    func `cursors require a fresh snapshot`(route: String) async throws {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        let response = await handler.handle(APIFixtures.request("/api/v1/\(route)", query: [("since", "c_1")]))
        #expect(response.status == 410)
        #expect(try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body).error == "cursor-expired")
    }

    @Test
    func `valueless and oversized query inputs are refused without echoing them`() async {
        let handler = APIFixtures.handler(service: ServiceFixture().service)
        for query: [(String, String?)] in [[("agent", nil)], [("agent", String(repeating: "x", count: 8193))]] {
            let response = await handler.handle(APIFixtures.request("/api/v1/usage", query: query))
            #expect(response.status == 400)
            #expect(response.body.count < 256)
        }
    }

    @Test
    func `valid query filters reach the shared service`() async throws {
        let fixture = ServiceFixture()
        try await fixture.register()
        let handler = APIFixtures.handler(service: fixture.service)
        let accounts = await handler.handle(APIFixtures.request("/api/v1/accounts", query: [("provider", "claude")]))
        #expect(accounts.status == 200)
        #expect(try await accounts.body == (AgentBarJSON.encodeRedacted(fixture.service.accounts(provider: .claude))))
        let chain = await handler.handle(APIFixtures.request("/api/v1/chain", query: [("role", "planner")]))
        #expect(try await chain.body == (AgentBarJSON.encodeRedacted(fixture.service.chain(role: .planner))))
        fixture.clock.advance(by: 91)
        let stale = await handler.handle(APIFixtures.request("/api/v1/agents", query: [("includeStale", "true")]))
        #expect(try await stale.body == (AgentBarJSON.encodeRedacted(fixture.service.agents(includeStale: true))))
    }
}

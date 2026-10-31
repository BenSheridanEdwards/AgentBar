import Foundation
import Testing
@testable import AgentBarKit

struct ExcludedProviderTests {
    @Test(arguments: [AgentRole.executor, .subagent])
    func `default work policy allows Grok when it is current and the only healthy account`(
        role: AgentRole) throws
    {
        let outcome = AccountPolicyEngine(policy: .default).recommend(PolicyInput(
            role: role,
            accounts: Fixtures.workedInventory.filter { $0.provider == .grok },
            current: key("grok-1"),
            now: Fixtures.now))
        #expect(AccountPolicy.default.excludedProviders.isEmpty)
        #expect(outcome.recommendation.accountKey == key("grok-1"))
        let grok = try #require(outcome.evaluation.evaluation(for: key("grok-1")))
        #expect(grok.allowedNow)
        #expect(grok.reason == nil)
        let row = try #require(outcome.evaluation.chain.first { $0.provider == .grok })
        #expect(row.allowedNow)
        let plan = try SwitchPlanner.plan(
            SwitchIntent(
                agentID: ServiceFixture.id,
                target: .account(key("grok-1")),
                role: role,
                allowInUse: true,
                from: key("grok-1")),
            outcome: outcome,
            policy: .default).get()
        #expect(plan.provider == .grok)
        #expect(plan.to == key("grok-1"))
    }

    @Test(arguments: AgentRole.allCases)
    func `explicit work exclusion refuses Grok even when it is current and the only healthy account`(
        role: AgentRole) throws
    {
        var policy = AccountPolicy(excludedProviders: [.grok])
        policy.roles[role] = RolePolicy(chain: .links([.account(key("grok-1"))]))
        let inventory = Fixtures.workedInventory.filter { $0.provider == .grok }
        let outcome = AccountPolicyEngine(policy: policy).recommend(PolicyInput(
            role: role, accounts: inventory, current: key("grok-1"), now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == nil)
        #expect(outcome.recommendation.detail == "No eligible account until provider exclusions or annotations change")
        let grok = try #require(outcome.evaluation.evaluation(for: key("grok-1")))
        #expect(!grok.allowedNow)
        #expect(grok.reason?.rawValue == "excluded-provider")
        #expect(grok.remainingPercentBinding == 80)
        let row = try #require(outcome.evaluation.chain.first { $0.provider == .grok })
        #expect(!row.allowedNow)
        #expect(row.reason?.rawValue == "excluded-provider")
        for overrideFloor in [false, true] {
            let plan = SwitchPlanner.plan(
                SwitchIntent(
                    agentID: ServiceFixture.id,
                    target: .account(key("grok-1")),
                    role: role,
                    overrideFloor: overrideFloor,
                    reason: "fixture exception",
                    allowInUse: true,
                    from: key("grok-1")),
                outcome: outcome,
                policy: policy)
            guard case let .failure(refusal) = plan else {
                Issue.record("Excluded target was accepted")
                continue
            }
            #expect(refusal.code.rawValue == "excluded-provider")
            #expect(refusal.code.exitCode == 1)
        }
        let recommended = SwitchPlanner.plan(
            SwitchIntent(agentID: ServiceFixture.id, role: role), outcome: outcome, policy: policy)
        #expect(throws: SwitchRefusal.self) { try recommended.get() }
    }

    @Test(arguments: ["", #", "policy":{"excludedProviders":[]}"#, #", "policy":{"excludedProviders":["grok"]}"#])
    func `config missing and empty exclusions allow Grok while an explicit list excludes it`(field: String) throws {
        let excluded = field.contains("grok")
        let loaded = try AgentBarConfigLoader.decode(Data("{\"machine\":{\"id\":\"mini\"}\(field)}".utf8))
        let outcome = AccountPolicyEngine(policy: loaded.config.accountPolicy).recommend(PolicyInput(
            role: .executor, accounts: Fixtures.workedInventory.filter { $0.provider == .grok }, now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == (excluded ? nil : key("grok-1")))
        #expect(outcome.evaluation.accounts.first?.allowedNow == !excluded)
        if !excluded {
            let plan = try SwitchPlanner.plan(
                SwitchIntent(
                    agentID: ServiceFixture.id, target: .account(key("grok-1"))),
                outcome: outcome,
                policy: loaded.config.accountPolicy).get()
            #expect(plan.provider == .grok)
        }
        let roundTrip = try AgentBarConfigLoader.decode(AgentBarJSON.encoder().encode(loaded.config))
        #expect(roundTrip.config.accountPolicy == loaded.config.accountPolicy)
    }

    @Test
    func `unknown excluded provider warns and retains the fail-closed exclusion`() throws {
        let loaded = try AgentBarConfigLoader
            .decode(Data(#"{"machine":{"id":"mini"},"policy":{"excludedProviders":["typo"]}}"#.utf8))
        #expect(loaded.issues.contains { $0.path == "policy.excludedProviders[0]" && $0.code == .unknownValue })
        let evaluated = AccountPolicyEngine(policy: loaded.config.accountPolicy).evaluate(PolicyInput(
            accounts: Fixtures.workedInventory, now: Fixtures.now))
        #expect(evaluated.evaluation(for: key("grok-1"))?.allowedNow == false)
    }

    @Test(
        arguments: [#"["Grok","opencodego"]"#, #"["xai","codex"]"#, #"["codex",null]"#],
        ["policy", "accountPolicy"])
    func `mixed invalid exclusions preserve valid exclusions and the fail-closed exclusion`(
        list: String, section: String) throws
    {
        let data = Data("{\"machine\":{\"id\":\"mini\"},\"\(section)\":{\"excludedProviders\":\(list)}}".utf8)
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(!loaded.issues.isEmpty)
        let evaluation = AccountPolicyEngine(policy: loaded.config.accountPolicy).evaluate(PolicyInput(
            accounts: Fixtures.workedInventory, now: Fixtures.now))
        for account in ["grok-1", list.contains("opencodego") ? "opencodego" : "codex-1"] {
            let row = try #require(evaluation.evaluation(for: key(account)))
            #expect(!row.allowedNow)
            #expect(row.reason == .excludedProvider)
        }
    }

    @Test(arguments: [#""grok""#, "null"], ["policy", "accountPolicy"])
    func `wrong exclusion types retain the fail-closed exclusion`(value: String, section: String) throws {
        let data = Data("{\"machine\":{\"id\":\"mini\"},\"\(section)\":{\"excludedProviders\":\(value)}}".utf8)
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(loaded.config.accountPolicy.excludedProviders == [.grok])
        #expect(loaded.issues.contains { $0.path == "\(section).excludedProviders" && $0.code == .invalidType })
    }

    @Test(arguments: [#""grok""#, "null", #"["xai","codex"]"#])
    func `invalid policy exclusions override an empty account policy list safely`(value: String) throws {
        let data = Data("""
        {"machine":{"id":"mini"},"accountPolicy":{"excludedProviders":[]},
         "policy":{"excludedProviders":\(value)}}
        """.utf8)
        let loaded = try AgentBarConfigLoader.decode(data)
        let evaluation = AccountPolicyEngine(policy: loaded.config.accountPolicy).evaluate(PolicyInput(
            accounts: Fixtures.workedInventory, now: Fixtures.now))
        #expect(evaluation.evaluation(for: key("grok-1"))?.reason == .excludedProvider)
        #expect(!loaded.issues.isEmpty)
    }

    @Test
    func `explicit empty policy exclusions override account policy and duplicate valid ids stay valid`() throws {
        let loaded = try AgentBarConfigLoader.decode(Data(#"""
        {"machine":{"id":"mini"},"accountPolicy":{"excludedProviders":["grok"]},
         "policy":{"excludedProviders":[]}}
        """#.utf8))
        #expect(loaded.config.accountPolicy.excludedProviders.isEmpty)
        let duplicate = try AgentBarConfigLoader.decode(Data(#"""
        {"machine":{"id":"mini"},"policy":{"excludedProviders":["codex","codex"]}}
        """#.utf8))
        #expect(duplicate.config.accountPolicy.excludedProviders == [.codex])
        #expect(duplicate.issues.contains { $0.code == .duplicateEntry })
    }

    @Test(arguments: ["null", #""invalid""#])
    func `malformed policy cannot inherit an empty legacy exclusion list`(value: String) throws {
        let data = Data("""
        {"machine":{"id":"mini"},"accountPolicy":{"excludedProviders":[]},"policy":\(value)}
        """.utf8)
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(loaded.config.accountPolicy.excludedProviders == [.grok])
        #expect(loaded.issues.contains { $0.path == "policy" && $0.code == .invalidType })
    }

    @Test(arguments: ["null", #""invalid""#])
    func `malformed legacy policy retains the fail-closed exclusion`(value: String) throws {
        let data = Data("{\"machine\":{\"id\":\"mini\"},\"accountPolicy\":\(value)}".utf8)
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(loaded.config.accountPolicy.excludedProviders == [.grok])
        #expect(loaded.issues.contains { $0.path == "accountPolicy" && $0.code == .invalidType })
    }

    @Test(arguments: ["null", #""invalid""#])
    func `malformed direct account policy retains the fail-closed exclusion`(value: String) throws {
        let policy = try AgentBarJSON.decoder().decode(AccountPolicy.self, from: Data(value.utf8))
        #expect(policy.excludedProviders == [.grok])
    }

    @Test(arguments: AgentRole.allCases)
    func `excluded current provider requires an immediate handoff to an eligible Codex account`(
        role: AgentRole) async throws
    {
        var config = Fixtures.standardConfig
        config.accountPolicy.roles[role] = config.accountPolicy.roles[.executor]
        config.accountPolicy.excludedProviders = [.grok]
        config.accounts = config.accounts.filter { [.codex, .grok].contains($0.provider) }
        let fixture = ServiceFixture(config: config)
        try await fixture.register(ServiceFixture.request(current: "grok-1", role: role, provider: .grok))
        let recommendation = try await fixture.service.recommend(agentID: ServiceFixture.id).recommendedNext
        #expect(recommendation.action == .switchProvider)
        #expect(recommendation.accountKey == key("codex-2"))
        #expect(recommendation.urgency == .now)
        #expect(recommendation.reason.rawValue == "current-provider-excluded")
        let result = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
        #expect(!result.ok)
        #expect(result.action == .switchProvider)
        #expect(result.urgency == .now)
        #expect(result.reason?.rawValue == "current-provider-excluded")
        #expect(result.target?.provider == .codex)
        #expect(result.target?.accountKey == key("codex-2"))
        #expect(result.target?.handoffRequired == true)
    }

    @Test(arguments: [false, true])
    func `heartbeat requires leaving an excluded provider even when its usage is unavailable`(
        allUsageUnavailable: Bool) async throws
    {
        let usage = StubUsageSource(Fixtures.observations.filter { $0.ref.provider != .grok })
        var config = Fixtures.standardConfig
        config.accountPolicy.excludedProviders = [.grok]
        let fixture = ServiceFixture(config: config, usage: usage)
        try await fixture.register(ServiceFixture.request(current: "grok-1", provider: .grok))
        await usage.setFailing(allUsageUnavailable)
        let result = try await fixture.service.heartbeat(HeartbeatRequest(agentId: ServiceFixture.id.rawValue))
        #expect(result.shouldSwitch)
        #expect(!result.leaseConflict)
        #expect(result.warnings?.contains(PolicyWarning("usage-unknown")) == true)
        if allUsageUnavailable {
            #expect(result.warnings?.contains(PolicyWarning("usage-unavailable")) == true)
        } else {
            let guardResult = try await fixture.service.guardCheck(agentID: ServiceFixture.id)
            #expect(!guardResult.ok)
            #expect(guardResult.target?.provider == .codex)
        }
    }

    @Test
    func `provider exclusion is configurable beyond Grok and overrides custom chains`() throws {
        let loaded = try AgentBarConfigLoader
            .decode(Data(#"{"machine":{"id":"mini"},"policy":{"excludedProviders":["codex","claude","opencodego"]}}"#
                    .utf8))
        let outcome = AccountPolicyEngine(policy: loaded.config.accountPolicy).recommend(PolicyInput(
            role: .executor, accounts: Fixtures.workedInventory, now: Fixtures.now))
        #expect(outcome.recommendation.provider == .grok)
        #expect(outcome.evaluation.accounts.filter { $0.provider != .grok }.allSatisfy {
            !$0.allowedNow && $0.reason?.rawValue == "excluded-provider" && $0.eligibleAt == nil
        })
    }

    @Test(arguments: AgentRole.allCases)
    func `HTTP and MCP work selection exclude Grok while read documents retain its usage`(
        role: AgentRole) async throws
    {
        var config = Fixtures.standardConfig
        config.accountPolicy.excludedProviders = [.grok]
        config.accounts = config.accounts.filter { $0.provider == .grok }
        config.accounts.append(AccountMapping(
            accountKey: key("grok-2"),
            provider: .grok,
            label: "Grok 2",
            source: AccountSourceRef(kind: .grokManaged, id: "6F0C2A1E-0000-4000-8000-000000000003")))
        let switcher = RecordingSwitcher()
        let fixture = ServiceFixture(
            config: config,
            usage: StubUsageSource(Fixtures.observations.filter { $0.ref.provider == .grok }),
            switcher: switcher)
        try await fixture.register(ServiceFixture.request(current: "grok-1", role: role))
        let handler = APIFixtures.handler(
            service: fixture.service,
            clock: fixture.clock,
            scopes: [.read, .accountsSwitch])
        let response = await handler.handle(APIFixtures.request("/api/v1/recommend", query: [
            ("role", role.rawValue), ("current", "grok-1"),
        ]))
        #expect(response.status == 200)
        let recommendation = try AgentBarJSON.decoder().decode(RecommendationDocument.self, from: response.body)
        #expect(recommendation.recommendedNext.action == .wait)
        for tool in ["recommend_account", "guard"] {
            let result = try await MCPToolFixtures.call(
                tool,
                arguments: "{\"agentId\":\"exec-auth-refactor\",\"role\":\"\(role.rawValue)\",\"current\":\"grok-1\"}",
                service: fixture.service)
            let body = try MCPFixtures.object(result["structuredContent"])
            let next = (body["recommendedNext"] as? [String: Any]) ?? body
            #expect(next["action"] as? String == "wait")
        }
        for target in ["grok-1", "grok-2", "recommended"] {
            fixture.clock.advance(by: 2)
            let request = try APIRequest(
                method: "POST",
                path: "/api/v1/accounts/switch",
                authorization: "Bearer \(APIFixtures.token)",
                contentType: "application/json",
                host: "127.0.0.1:8765",
                body: AgentBarJSON.encoder().encode(SwitchRequest(
                    agentId: ServiceFixture.id.rawValue, target: target, apply: true)),
                remoteKey: "127.0.0.1")
            let response = await handler.handle(request)
            #expect(response.status == 422)
            let switched = try AgentBarJSON.decoder().decode(SwitchResult.self, from: response.body)
            #expect(switched.refusal?.code
                .rawValue == (target == "recommended" ? "no-recommendation" : "excluded-provider"))
            let result = try await MCPWriteFixtures.call(
                "switch_account",
                arguments: "{\"agentId\":\"exec-auth-refactor\",\"target\":\"\(target)\",\"apply\":true}",
                service: fixture.service,
                allowSwitch: true)
            #expect(result["isError"] as? Bool == true)
            let mcp = try AgentBarJSON.decoder().decode(SwitchResult.self, from: MCPToolFixtures.body(result))
            #expect(mcp.refusal?.code == switched.refusal?.code)
        }
        #expect(await switcher.plans.isEmpty)
        for (path, tool) in [("/api/v1/accounts", "list_accounts"), ("/api/v1/usage", "get_usage")] {
            let response = await handler.handle(APIFixtures.request(path))
            #expect(response.status == 200)
            let http = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            let mcp = try await MCPToolFixtures.call(tool, service: fixture.service)
            let structured = try MCPFixtures.object(mcp["structuredContent"])
            for document in [http, structured] {
                let rows = try #require(document["accounts"] as? [[String: Any]])
                #expect(rows.contains { $0["accountKey"] as? String == "grok-1" })
                #expect(rows.contains { $0["accountKey"] as? String == "grok-2" })
                if tool == "get_usage" {
                    let row = try #require(rows.first { $0["accountKey"] as? String == "grok-1" })
                    #expect(row["allowedNow"] as? Bool == false)
                    #expect(row["reason"] as? String == "excluded-provider")
                    let windows = try #require(row["windows"] as? [String: Any])
                    let credits = try #require(windows["credits"] as? [String: Any])
                    #expect(credits["remainingPercent"] as? Double == 80)
                }
            }
        }
        let accounts = try await fixture.service.accounts()
        #expect(accounts.accounts.contains { $0.provider == .grok })
        let usage = try await fixture.service.usage()
        let grok = try #require(usage.accounts.first { $0.provider == .grok })
        #expect(!grok.allowedNow)
        #expect(grok.reason?.rawValue == "excluded-provider")
        let encoded = try #require(String(bytes: AgentBarJSON.encoder().encode(grok), encoding: .utf8))
        #expect(encoded.contains(#""remainingPercent":80"#))
    }
}

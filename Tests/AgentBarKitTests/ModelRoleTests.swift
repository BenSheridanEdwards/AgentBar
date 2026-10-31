import AgentBarKit
import Foundation
import Testing

struct ModelRoleTests {
    @Test(arguments: [("plan", AgentRole.planner), ("build", .executor), ("review", .reviewer)])
    func `aliases decode and emit canonical names`(_ name: String, _ role: AgentRole) throws {
        #expect(AgentRole(rawValue: name) == role)
        #expect(try AgentBarJSON.decoder().decode(AgentRole.self, from: Data("\"\(name)\"".utf8)) == role)
        #expect(try String(data: AgentBarJSON.encoder().encode(role), encoding: .utf8) == "\"\(role.rawValue)\"")
        #expect(try String(data: AgentBarJSON.encoder().encode(AgentRole.verify), encoding: .utf8) == #""verify""#)
    }

    @Test
    func `config aliases cover chains default role and canonical round trips`() throws {
        let loaded = try AgentBarConfigLoader.decode(Data(#"""
        {"accountPolicy":{"roles":{"build":{"chain":[{"accountKey":"opencodego"}]},
        "plan":{"chain":[{"accountKey":"claude-2"}]},"reviewer":{"chain":"plan"}},"defaultRole":"plan"}}
        """#.utf8))
        let policy = loaded.config.accountPolicy
        #expect(policy.resolvedRole(.executor).links == [.account(key("opencodego"))])
        #expect(policy.defaultRole == .planner)
        #expect(policy.roles[.reviewer]?.chain == .role(.planner))
        #expect(policy.resolvedRole(.verify) == AccountPolicy.default.resolvedRole(.verify))
        let encoded = try AgentBarJSON.encoder().encode(policy)
        #expect(String(data: encoded, encoding: .utf8)?.contains(#""planner""#) == true)
        #expect(try AgentBarJSON.decoder().decode(AccountPolicy.self, from: encoded) == policy)
    }

    @Test(arguments: [false, true])
    func `canonical config keys win over aliases in either input order`(_ reverse: Bool) throws {
        let entries = [
            #""plan":{"chain":[{"accountKey":"codex-1"}]}"#,
            #""planner":{"chain":[{"accountKey":"claude-2"}]}"#,
        ]
        let roles = (reverse ? Array(entries.reversed()) : entries).joined(separator: ",")
        let json = "{\"accountPolicy\":{\"roles\":{\(roles)}}}"
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        #expect(loaded.config.accountPolicy.resolvedRole(.planner).links == [.account(key("claude-2"))])
        #expect(loaded.issues.contains { $0.path == "accountPolicy.roles.plan" && $0.code == .duplicateEntry })
    }

    @Test(arguments: ["plan", "planner"])
    func `saved records accept old names and aliases`(_ name: String) throws {
        let registration = try AgentRegistrationValidator.validate(ServiceFixture.request(role: .planner))
        let record = AgentRecord(
            id: ServiceFixture.id,
            registration: registration,
            machine: Fixtures.mini,
            now: Fixtures.now,
            ttlSeconds: 600)
        let encoded = try AgentBarJSON.encoder().encode(record)
        let json = try #require(String(data: encoded, encoding: .utf8))
            .replacingOccurrences(of: #""role":"planner""#, with: "\"role\":\"\(name)\"")
        #expect(try AgentBarJSON.decoder().decode(AgentRecord.self, from: Data(json.utf8)) == record)
    }

    @Test
    func `registration accepts build`() throws {
        let request = try AgentBarJSON.decoder().decode(RegisterAgentRequest.self, from: Data(#"""
        {"name":"Fixture","origin":"Fixture","role":"build","executor":null}
        """#.utf8))
        #expect(try AgentRegistrationValidator.validate(request).role == .executor)
    }

    @Test(arguments: [
        (AgentRole.executor, ["codex-1"], "codex-2"),
        (.executor, ["codex-1", "codex-2"], "grok-1"),
        (.planner, ["claude-1", "claude-2"], "opencodego"),
        (.reviewer, ["claude-1", "claude-2"], "opencodego"),
        (.verify, ["claude-1", "claude-2"], "opencodego"),
        (.experiment, [], "opencodego"),
    ])
    func `default chains select eligible accounts without crossing roles`(
        _ role: AgentRole, _ atFloor: [String], _ expected: String)
    {
        let inventory = Self.inventory.map { view in
            atFloor.contains(view.accountKey!.rawValue) ? Fixtures.view(
                view.accountKey!.rawValue,
                windows: [Fixtures.sample(view.provider == .grok ? .credits : .session, 25)]) : view
        }
        let outcome = AccountPolicyEngine(policy: .default).recommend(
            PolicyInput(role: role, accounts: inventory, now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == key(expected))
        if [.planner, .reviewer, .verify].contains(role) {
            #expect(outcome.recommendation.reason.rawValue == "\(role.rawValue)-fallback")
            #expect(outcome.evaluation.evaluation(for: key("codex-1"))?.preferenceRank == nil)
        }
    }

    @Test
    func `build waits when only Claude is available`() {
        let inventory = Self.inventory.map { view in
            view.provider == .claude ? view : AccountUsageView(
                ref: view.ref,
                accountKey: view.accountKey,
                label: view.label,
                credentialState: .expired)
        }
        let outcome = AccountPolicyEngine(policy: .default).recommend(
            PolicyInput(role: .executor, accounts: inventory, now: Fixtures.now))
        #expect(outcome.recommendation.action == .wait)
        #expect(outcome.evaluation.accounts.allSatisfy { $0.preferenceRank == nil })
    }

    @Test
    func `experiment skips a disabled annotation and uses the second OpenCode account`() {
        let inventory = Self.inventory.map { view in
            view.accountKey == key("opencodego") ? AccountUsageView(
                ref: view.ref,
                accountKey: view.accountKey,
                label: view.label,
                credentialState: .ok,
                status: .disabled) : view
        }
        let outcome = AccountPolicyEngine(policy: .default).recommend(
            PolicyInput(role: .experiment, accounts: inventory, now: Fixtures.now))
        #expect(outcome.recommendation.accountKey == key("opencodego-2"))
        #expect(outcome.evaluation.evaluation(for: key("opencodego"))?.reason == .accountDisabled)
    }

    private static var inventory: [AccountUsageView] {
        Fixtures.standardConfig.accounts.map { mapping in
            Fixtures.view(mapping.accountKey.rawValue, windows: [Fixtures.sample(
                mapping.provider == .grok ? .credits : .session, 80)])
        } + [AccountUsageView(
            ref: AccountRef(provider: .opencodego, source: .tokenAccount, opaqueID: "fixture-go-2"),
            accountKey: key("opencodego-2"),
            label: "OpenCode Go 2",
            credentialState: .ok)]
    }
}

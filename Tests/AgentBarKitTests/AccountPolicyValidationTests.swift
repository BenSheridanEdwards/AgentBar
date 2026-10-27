import AgentBarKit
import Foundation
import Testing

struct AccountPolicyValidationTests {
    @Test
    func `default policy records the provisional decisions`() {
        let policy = AccountPolicy.default
        #expect(policy.switchFloorPercent == 15)
        #expect(policy.hysteresisPercent == 5)
        #expect(policy.maxUsageAgeSeconds == 600)
        #expect(policy.bindingWindows == [.session, .weekly])
        #expect(policy.defaultRole == .executor)
        #expect(policy.switching.dryRunByDefault)
        #expect(policy.switching.lockTimeoutMilliseconds == 500)
        #expect(policy.switching.postCheckSeconds == 600)
        #expect(policy.audit == AuditPolicy(enabled: true, logDryRuns: false, maxBytes: 1_048_576, keepFiles: 3))
        #expect(policy.agents.ttlSeconds == 600)
        #expect(policy.agents.maxAgents == 64)
        #expect(policy.leases.ttlSeconds == 600)
        #expect(policy.leases.maxClaimsPerAccount == 2)
        #expect(policy.resolvedRole(.subagent).links.last == .account(key("opencodego")))
        #expect(policy.resolvedRole(.planner).onExhausted == .fallback)
        #expect(policy.defaultScope(for: .codex) == .agent)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity, -1, 101])
    func `programmatic invalid percentages are replaced by defaults`(value: Double) {
        var config = AgentBarConfig.default
        config.accountPolicy.switchFloorPercent = value
        config.accountPolicy.hysteresisPercent = value
        config.accountPolicy.providers[.codex]?.floor = .percent(value)
        config.accountPolicy.providers[.opencodego]?.warnPercent = value
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.switchFloorPercent == 15)
        #expect(loaded.config.accountPolicy.hysteresisPercent == 5)
        #expect(loaded.config.accountPolicy.providerPolicy(.codex).floor == .inherit)
        #expect(loaded.config.accountPolicy.providerPolicy(.opencodego).warnPercent == 10)
        for path in [
            "switchFloorPercent", "hysteresisPercent",
            "providers.codex.floorPercent", "providers.opencodego.warnPercent",
        ] {
            #expect(loaded.issues.contains { $0.code == .outOfRange && $0.path == "accountPolicy.\(path)" })
        }
    }

    @Test(arguments: [0.0, 0.5, 25.0, 100.0])
    func `valid percentage boundaries are retained`(value: Double) {
        var config = AgentBarConfig.default
        config.accountPolicy.switchFloorPercent = value
        config.accountPolicy.hysteresisPercent = 0
        config.accountPolicy.providers[.codex]?.floor = .percent(value)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.switchFloorPercent == value)
        #expect(loaded.config.accountPolicy.floorPercent(for: .codex) == value)
        #expect(loaded.issues.contains { $0.code == .floorZero } == (value == 0))
        #expect(!loaded.issues.contains { $0.code == .outOfRange })
    }

    @Test
    func `legacy hysteresis no longer warns about headroom`() {
        var config = AgentBarConfig.default
        config.accountPolicy.switchFloorPercent = 98
        config.accountPolicy.hysteresisPercent = 5
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.switchFloorPercent == 98)
        #expect(loaded.config.accountPolicy.hysteresisPercent == 5)
        #expect(!loaded.issues.contains { $0.severity == .warning && $0.path.contains("hysteresis") })
    }

    @Test
    func `out of range provider floor inherits the fifteen percent default`() throws {
        let loaded = try AgentBarConfigLoader.decode(Data(
            #"{"accountPolicy":{"providers":{"codex":{"floorPercent":150}}}}"#.utf8))
        #expect(loaded.config.accountPolicy.floorPercent(for: .codex) == 15)
        #expect(loaded.issues.contains {
            $0.code == .outOfRange && $0.path == "accountPolicy.providers.codex.floorPercent"
        })
    }

    @Test(arguments: [false, true])
    func `null floors require an unrestricted provider`(unrestricted: Bool) {
        var config = AgentBarConfig.default
        config.accountPolicy.providers[.codex]?.floor = .none
        config.accountPolicy.providers[.codex]?.unrestricted = unrestricted
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.providerPolicy(.codex).floor == (unrestricted ? .none : .inherit))
        #expect(loaded.config.accountPolicy.floorPercent(for: .codex) == (unrestricted ? nil : 15))
        #expect(loaded.issues.contains {
            $0.code == .nullFloorRequiresUnrestricted && $0.severity == .error
        } == !unrestricted)
    }

    @Test
    func `windows are nonempty and duplicates retain their first position`() {
        var config = AgentBarConfig.default
        config.accountPolicy.bindingWindows = [.weekly, .session, .weekly]
        config.accountPolicy.providers[.grok]?.bindingWindows = []
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.bindingWindows == [.weekly, .session])
        #expect(loaded.config.accountPolicy.bindingWindows(for: .grok) == [.credits])
        #expect(loaded.issues.contains { $0.code == .duplicateEntry })
        #expect(loaded.issues.contains { $0.code == .emptyList })
    }

    @Test(arguments: [
        IntegerCase(section: "agents", field: "ttlSeconds", value: 5, expected: 600, invalid: true),
        IntegerCase(section: "agents", field: "ttlSeconds", value: 29, expected: 600, invalid: true),
        IntegerCase(section: "agents", field: "ttlSeconds", value: 30, expected: 30, invalid: false),
        IntegerCase(section: "agents", field: "ttlSeconds", value: 86400, expected: 86400, invalid: false),
        IntegerCase(section: "agents", field: "ttlSeconds", value: 86401, expected: 600, invalid: true),
        IntegerCase(section: "agents", field: "maxAgents", value: 0, expected: 64, invalid: true),
        IntegerCase(section: "agents", field: "maxAgents", value: 1, expected: 1, invalid: false),
        IntegerCase(section: "agents", field: "maxAgents", value: 64, expected: 64, invalid: false),
        IntegerCase(section: "agents", field: "maxAgents", value: 65, expected: 64, invalid: true),
        IntegerCase(section: "agents", field: "maxAgents", value: 1024, expected: 64, invalid: true),
        IntegerCase(section: "agents", field: "maxAgents", value: 1025, expected: 64, invalid: true),
        IntegerCase(section: "leases", field: "ttlSeconds", value: 29, expected: 600, invalid: true),
        IntegerCase(section: "leases", field: "ttlSeconds", value: 30, expected: 30, invalid: false),
        IntegerCase(section: "leases", field: "maxClaimsPerAccount", value: 0, expected: 2, invalid: true),
        IntegerCase(section: "leases", field: "maxClaimsPerAccount", value: 1, expected: 1, invalid: false),
    ])
    func `agent and lease integer boundaries are validated`(test: IntegerCase) throws {
        let json = """
        {"machine":{"id":"mini"},"accountPolicy":{"\(test.section)":{"\(test.field)":\(test.value)}}}
        """
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        let encoded = try AgentBarJSON.encoder().encode(loaded.config.accountPolicy)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let section = try #require(object[test.section] as? [String: Int])
        #expect(section[test.field] == test.expected)
        #expect(loaded.issues.contains {
            $0.code == .outOfRange && $0.path == "accountPolicy.\(test.section).\(test.field)"
        } == test.invalid)
    }

    @Test
    func `programmatic invalid integer settings use the same defaults`() {
        var config = AgentBarConfig.default
        config.accountPolicy.maxUsageAgeSeconds = 0
        config.accountPolicy.agents.ttlSeconds = 0
        config.accountPolicy.agents.maxAgents = 1025
        config.accountPolicy.leases.ttlSeconds = -1
        config.accountPolicy.leases.maxClaimsPerAccount = 0
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.filter { $0.code == .outOfRange }.count == 5)
    }

    @Test(arguments: [
        (30, 1, 30, 1), (86400, 64, 86400, 64),
        (86401, 65, 600, 64), (Int.max, Int.max, 600, 64),
    ])
    func `programmatic agent limits enforce upper bounds`(
        _ ttlSeconds: Int, _ maxAgents: Int, _ expectedTTL: Int, _ expectedMaxAgents: Int)
    {
        var config = AgentBarConfig.default
        config.accountPolicy.agents = AgentsPolicy(ttlSeconds: ttlSeconds, maxAgents: maxAgents)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.agents.ttlSeconds == expectedTTL)
        #expect(loaded.config.accountPolicy.agents.maxAgents == expectedMaxAgents)
        #expect(loaded.issues.contains {
            $0.code == .outOfRange && $0.path == "accountPolicy.agents.ttlSeconds"
        } == (ttlSeconds != expectedTTL))
        #expect(loaded.issues.contains {
            $0.code == .outOfRange && $0.path == "accountPolicy.agents.maxAgents"
        } == (maxAgents != expectedMaxAgents))
    }

    @Test(arguments: [Int.min, -1, 0, 24, 25, 500, 10000, 10001, Int.max])
    func `lock timeout clamps to the bounded retry budget`(value: Int) throws {
        let json = """
        {"machine":{"id":"mini"},"accountPolicy":{"switching":{"lockTimeoutMilliseconds":\(value)}}}
        """
        let decoded = try AgentBarConfigLoader.decode(Data(json.utf8))
        var config = AgentBarConfig.default
        config.accountPolicy.switching.lockTimeoutMilliseconds = value
        let validated = AgentBarConfigLoader.validate(config)
        for loaded in [decoded, validated] {
            #expect(loaded.config.accountPolicy.switching.lockTimeoutMilliseconds == min(10000, max(25, value)))
            #expect(loaded.issues.contains {
                $0.code == .outOfRange && $0.path == "accountPolicy.switching.lockTimeoutMilliseconds"
            } == !(25...10000).contains(value))
        }
    }

    @Test(arguments: [
        IntegerCase(section: "switching", field: "postCheckSeconds", value: -1, expected: 600, invalid: true),
        IntegerCase(section: "switching", field: "postCheckSeconds", value: 0, expected: 600, invalid: true),
        IntegerCase(section: "switching", field: "postCheckSeconds", value: 1, expected: 1, invalid: false),
        IntegerCase(section: "audit", field: "maxBytes", value: -1, expected: 1_048_576, invalid: true),
        IntegerCase(section: "audit", field: "maxBytes", value: 4095, expected: 1_048_576, invalid: true),
        IntegerCase(section: "audit", field: "maxBytes", value: 4096, expected: 4096, invalid: false),
        IntegerCase(section: "audit", field: "keepFiles", value: -1, expected: 3, invalid: true),
        IntegerCase(section: "audit", field: "keepFiles", value: 0, expected: 3, invalid: true),
        IntegerCase(section: "audit", field: "keepFiles", value: 1, expected: 1, invalid: false),
    ])
    func `post check and audit limits repair invalid values`(test: IntegerCase) throws {
        let json = """
        {"machine":{"id":"mini"},"accountPolicy":{"\(test.section)":{"\(test.field)":\(test.value)}}}
        """
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        let encoded = try AgentBarJSON.encoder().encode(loaded.config.accountPolicy)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let section = try #require(object[test.section] as? [String: Any])
        #expect(section[test.field] as? Int == test.expected)
        #expect(loaded.issues.contains {
            $0.code == .outOfRange && $0.path == "accountPolicy.\(test.section).\(test.field)"
        } == test.invalid)
    }

    @Test
    func `programmatic invalid audit and post check values use defaults`() {
        var config = AgentBarConfig.default
        config.accountPolicy.switching.postCheckSeconds = 0
        config.accountPolicy.audit.maxBytes = 4095
        config.accountPolicy.audit.keepFiles = 0
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.filter { $0.code == .outOfRange }.count == 3)
    }

    @Test
    func `duplicate account keys retain the first mapping`() {
        var config = Fixtures.standardConfig
        var duplicate = config.accounts[0]
        duplicate.label = "Duplicate"
        duplicate.source.id = "different-source"
        config.accounts.append(duplicate)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accounts.count == 6)
        #expect(loaded.config.accounts[0].label == "Codex 1")
        #expect(loaded.issues.contains { $0.code == .duplicateAccountKey && $0.path.hasPrefix("accounts[") })
    }

    @Test
    func `source uniqueness uses kind and opaque id`() {
        var config = Fixtures.standardConfig
        var duplicate = config.accounts[0]
        duplicate.accountKey = key("codex-3")
        config.accounts.append(duplicate)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accounts.count == 6)
        #expect(loaded.issues.contains { $0.code == .duplicateSource })

        duplicate.source.kind = .codexSystem
        config.accounts[config.accounts.count - 1] = duplicate
        let distinct = AgentBarConfigLoader.validate(config)
        #expect(distinct.config.accounts.count == 7)
        #expect(!distinct.issues.contains { $0.code == .duplicateSource })
    }

    @Test
    func `source provider mismatches are dropped`() {
        var config = Fixtures.standardConfig
        config.accounts[0].provider = .claude
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accounts.count == 5)
        #expect(!loaded.config.accounts.contains { $0.accountKey == key("codex-1") })
        #expect(loaded.issues.contains { $0.code == .sourceProviderMismatch })
    }

    @Test(arguments: ["", "Codex-1", "bad_key", String(repeating: "a", count: 33)])
    func `invalid account keys are reported and their mapping is dropped`(accountKey: String) throws {
        let json = """
        {"machine":{"id":"mini"},"accounts":[
        {"accountKey":"\(accountKey)","provider":"codex","label":"Bad",
         "source":{"kind":"codex-managed","id":"test"}}]}
        """
        let loaded = try AgentBarConfigLoader.decode(Data(json.utf8))
        #expect(loaded.config.accounts.isEmpty)
        #expect(loaded.issues.contains { $0.code == .invalidAccountKey })
    }

    @Test(arguments: [#"{"id":"Mini"}"#, #"{"id":""}"#, #"{"displayName":"Mac"}"#, #"{"id":42}"#])
    func `invalid or missing machine ids fall back to local`(machine: String) throws {
        let loaded = try AgentBarConfigLoader.decode(Data(#"{"machine":\#(machine)}"#.utf8))
        #expect(loaded.config.machine.id.rawValue == "local")
        #expect(loaded.issues.contains { $0.path.hasPrefix("machine") })
    }

    @Test
    func `unmapped chain keys warn only for a nonempty local mapping list`() {
        let empty = AgentBarConfigLoader.validate(.default)
        #expect(!empty.issues.contains { $0.code == .unmappedAccountKey })
        var config = Fixtures.standardConfig
        config.accounts.removeAll { $0.accountKey == key("codex-2") }
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.issues.contains { $0.code == .unmappedAccountKey && $0.detail.contains("codex-2") })
        #expect(loaded.config.accountPolicy.resolvedRole(.executor).links.contains(.account(key("codex-2"))))
    }

    @Test(arguments: [false, true])
    func `alias cycles are reported and repaired to defaults`(selfAlias: Bool) {
        var config = AgentBarConfig.default
        config.accountPolicy.roles[.planner]?.chain = .role(selfAlias ? .planner : .reviewer)
        if !selfAlias {
            config.accountPolicy.roles[.reviewer]?.chain = .role(.planner)
        }
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.issues.contains {
            $0.code == (selfAlias ? .roleAliasSelf : .roleAliasCycle) && $0.severity == .error
        })
        for role in [AgentRole.planner, .reviewer] {
            #expect(loaded.config.accountPolicy.resolvedRole(role) == AccountPolicy.default.resolvedRole(role))
        }
    }

    @Test
    func `programmatic unsupported scopes are coerced and handoff scope is removed`() {
        var config = AgentBarConfig.default
        config.accountPolicy.switching.defaultScope = [
            .codex: .machine, .claude: .agent, .grok: .machine, .opencodego: .agent,
        ]
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.defaultScope(for: .codex) == .machine)
        #expect(loaded.config.accountPolicy.defaultScope(for: .claude) == .machine)
        #expect(loaded.config.accountPolicy.defaultScope(for: .grok) == .agent)
        #expect(loaded.config.accountPolicy.defaultScope(for: .opencodego) == nil)
        #expect(loaded.issues.filter { $0.code == .scopeUnsupported }.count == 2)
        #expect(loaded.issues.filter { $0.code == .scopeIgnored }.count == 1)
    }

    @Test
    func `explicit fallback without a chain is reported`() {
        var config = AgentBarConfig.default
        config.accountPolicy.roles[.planner]?.fallbackChain = .some(nil)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.resolvedRole(.planner).fallbackLinks.isEmpty)
        #expect(loaded.issues.contains { $0.code == .fallbackWithoutChain })
    }

    @Test(arguments: [OnExhausted.wait, .fallback])
    func `maximum wait is retained but warns when mode ignores it`(mode: OnExhausted) {
        var config = AgentBarConfig.default
        config.accountPolicy.roles[.planner]?.onExhausted = mode
        config.accountPolicy.roles[.planner]?.maxWaitMinutes = .some(60)
        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.resolvedRole(.planner).maxWaitMinutes == 60)
        #expect(loaded.issues.contains { $0.code == .maxWaitIgnored } == (mode == .fallback))
    }

    @Test
    func `normalization and issue ordering are deterministic`() throws {
        var config = Fixtures.standardConfig
        config.accountPolicy.switchFloorPercent = -1
        config.accountPolicy.providers[.claude]?.floor = .none
        config.accountPolicy.switching.defaultScope[.grok] = .machine
        config.accountPolicy.bindingWindows = [.weekly, .weekly]
        let first = AgentBarConfigLoader.validate(config)
        let second = AgentBarConfigLoader.validate(config)
        #expect(first.issues == second.issues)
        #expect(first.config.accountPolicy == second.config.accountPolicy)
        #expect(try AgentBarJSON.encoder().encode(first.config) == AgentBarJSON.encoder().encode(second.config))
        let normalized = AgentBarConfigLoader.validate(first.config)
        #expect(normalized.config.accountPolicy == first.config.accountPolicy)
        #expect(!normalized.issues.contains { $0.severity == .error })
    }

    struct IntegerCase: Sendable {
        let section: String
        let field: String
        let value: Int
        let expected: Int
        let invalid: Bool
    }
}

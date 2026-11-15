import AgentBarKit
import Foundation
import Testing

struct AccountPolicyDecodingTests {
    @Test(arguments: [
        #"{"machine":{"id":"mini"}}"#,
        #"{"machine":{"id":"mini"},"accountPolicy":{}}"#,
        #"{"machine":{"id":"mini"},"accountPolicy":{"hysteresisPercent":5}}"#,
    ])
    func `default switch floor is fifteen percent remaining`(json: String) throws {
        let loaded = try self.load(json)
        let policy = loaded.config.accountPolicy
        #expect(AccountPolicy.default.switchFloorPercent == 15)
        #expect(AccountPolicy().switchFloorPercent == 15)
        #expect(policy.switchFloorPercent == 15)
        for provider in [AccountProvider.codex, .claude, .grok] {
            #expect(policy.floorPercent(for: provider) == 15)
        }
        #expect(policy.floorPercent(for: .opencodego) == nil)
        #expect(policy.excludedProviders == [.grok])
        #expect(policy.hysteresisPercent == 5)
    }

    @Test
    func `explicit and per-provider floors still override the default`() throws {
        let loaded = try self.policy(#""switchFloorPercent":25,"providers":{"claude":{"floorPercent":30}}"#)
        #expect(loaded.config.accountPolicy.floorPercent(for: .codex) == 25)
        #expect(loaded.config.accountPolicy.floorPercent(for: .claude) == 30)
        #expect(loaded.config.accountPolicy.floorPercent(for: .opencodego) == nil)
    }

    @Test(arguments: [false, true])
    func `mcp switch opt in round trips with reserved settings`(allowSwitch: Bool) throws {
        let loaded = try self.load("""
        {"machine":{"id":"mini"},"mcp":{"allowSwitch":\(allowSwitch),"future":{"values":[true,7,"kept",null]}}}
        """)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let mcp = try #require(object["mcp"] as? [String: Any])
        #expect(mcp["allowSwitch"] as? Bool == allowSwitch)
        let future = try #require(mcp["future"] as? NSDictionary)
        #expect(future == ["values": [true, 7, "kept", NSNull()]] as NSDictionary)
        #expect(loaded.issues.isEmpty)
        #expect(try AgentBarJSON.encoder().encode(AgentBarConfigLoader.decode(encoded).config) == encoded)
        let decoded = try AgentBarJSON.decoder().decode(AgentBarConfig.self, from: encoded)
        #expect(try AgentBarJSON.encoder().encode(decoded) == encoded)
    }

    @Test(arguments: [#""yes""#, #""true""#, "1", "0", "1.5", "null", "[]", "{}"])
    func `invalid mcp switch opt in is repaired with a field issue`(value: String) throws {
        let loaded = try self.load("""
        {"machine":{"id":"mini"},"mcp":{"allowSwitch":\(value),"future":"kept"},"serve":{"port":8080}}
        """)
        #expect(loaded.issues.contains { $0.path == "mcp.allowSwitch" && $0.code == .invalidValue })
        #expect(loaded.config.serve.port == 8080)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let mcp = try #require(object["mcp"] as? [String: Any])
        #expect(mcp["allowSwitch"] == nil)
        #expect(mcp["future"] as? String == "kept")
        #expect(try AgentBarConfigLoader.decode(encoded).issues.isEmpty)
    }

    @Test(arguments: ["{}", #"{"machine":{"id":"mini"}}"#, #"{"machine":{"id":"mini"},"mcp":{}}"#])
    func `unset mcp settings are omitted from encoded config`(json: String) throws {
        let loaded = try self.load(json)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["mcp"] == nil)
        #expect(!loaded.issues.contains { $0.path.hasPrefix("mcp") })
        #expect(try AgentBarJSON.encoder().encode(AgentBarConfigLoader.decode(encoded).config) == encoded)
    }

    @Test
    func `reserved mcp settings survive without adding switch opt in`() throws {
        let loaded = try self.load(#"{"machine":{"id":"mini"},"mcp":{"future":{"enabled":true}}}"#)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let mcp = try #require(object["mcp"] as? NSDictionary)
        #expect(mcp == ["future": ["enabled": true]] as NSDictionary)
        #expect(loaded.issues.isEmpty)
        #expect(try AgentBarJSON.encoder().encode(AgentBarConfigLoader.decode(encoded).config) == encoded)
    }

    @Test(arguments: ["null", "true", "1", "[]", #""invalid""#])
    func `malformed mcp sections preserve defaults and sibling config`(value: String) throws {
        let loaded = try self.load(#"{"machine":{"id":"mini"},"mcp":\#(value),"serve":{"port":8080}}"#)
        #expect(loaded.issues.contains { $0.path == "mcp" && $0.code == .invalidType })
        #expect(loaded.config.serve.port == 8080)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["mcp"] == nil)
    }

    @Test(arguments: [1, 8080, 8765, 65535])
    func `serve port round trips and reserved settings survive`(port: Int) throws {
        let loaded = try self.load("""
        {"machine":{"id":"mini"},"serve":{"port":\(port),"bind":"tailscale","webUI":false}}
        """)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let serve = try #require(object["serve"] as? [String: Any])
        #expect(serve["port"] as? Int == port)
        #expect(serve["bind"] as? String == "tailscale")
        #expect(serve["webUI"] as? Bool == false)
        #expect(loaded.issues.isEmpty)
        #expect(try AgentBarJSON.encoder().encode(AgentBarConfigLoader.decode(encoded).config) == encoded)
    }

    @Test(arguments: ["0", "65536", "-1", "1.5", #""x""#, "true", "null", "[]", "1e400"])
    func `invalid serve ports fall back with a field issue`(value: String) throws {
        let loaded = try self.load(#"{"machine":{"id":"mini"},"serve":{"port":\#(value)}}"#)
        #expect(loaded.issues.contains { $0.path == "serve.port" && $0.code.rawValue == "invalid-value" })
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let serve = try #require(object["serve"] as? [String: Any])
        #expect(serve["port"] == nil)
        #expect(loaded.config.serve.port == 8765)
        #expect(try AgentBarConfigLoader.decode(encoded).config.serve.port == 8765)
    }

    @Test(arguments: ["", #", "serve":{}"#, #", "serve":{"bind":"tailscale","webUI":false}"#])
    func `absent serve ports stay absent across config rewrites`(serveJSON: String) throws {
        let loaded = try self.load(#"{"machine":{"id":"mini"}\#(serveJSON)}"#)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let serve = try #require(object["serve"] as? [String: Any])
        #expect(serve["port"] == nil)
        if serveJSON.contains("bind") {
            #expect(serve["bind"] as? String == "tailscale")
            #expect(serve["webUI"] as? Bool == false)
        }
        let decoded = try AgentBarConfigLoader.decode(encoded)
        #expect(decoded.config.serve.port == 8765)
        #expect(try AgentBarJSON.encoder().encode(decoded.config) == encoded)
        #expect(loaded.issues.isEmpty)
    }

    @Test
    func `empty config uses defaults and reports missing machine`() throws {
        let loaded = try self.load("{}")
        #expect(loaded.config.machine.id.rawValue == "local")
        #expect(loaded.config.accounts.isEmpty)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.contains { $0.code == .missingMachine })
        #expect(!loaded.issues.contains { $0.code == .unmappedAccountKey })
    }

    @Test(arguments: ["[]", "null", "true", "42", #""text""#, "{", ""])
    func `only malformed JSON and nonobject roots throw`(json: String) {
        #expect(throws: (any Error).self) {
            try self.load(json)
        }
    }

    @Test
    func `upstream and unknown keys are ignored`() throws {
        let baseline = try self.load(#"{"machine":{"id":"mini"}}"#)
        let loaded = try self.load("""
        {"machine":{"id":"mini","future":true},"version":1,"providers":["upstream"],
         "serve":{"port":8765},"future":{"anything":true},"accountPolicy":{"futurePolicy":{"enabled":true}}}
        """)
        #expect(loaded.config.accountPolicy == baseline.config.accountPolicy)
        #expect(loaded.issues == baseline.issues)
    }

    @Test
    func `document config example decodes its fork keys`() throws {
        let loaded = try self.load(Self.documentConfig)
        let config = loaded.config
        #expect(config.machine.id.rawValue == "mini")
        #expect(config.machine.displayName == "Mac mini")
        #expect(config.accounts.map(\.accountKey) == [
            key("codex-1"), key("codex-2"), key("claude-1"), key("claude-2"), key("grok-1"), key("opencodego-2"),
            key("opencodego"),
        ])
        #expect(config.accounts.last?.credentialRef?.keychainAccount == "opencodego")
        #expect(config.accountPolicy.excludedProviders == [.grok])
        #expect(config.accountPolicy.resolvedRole(.executor).links == AccountPolicy.default.resolvedRole(.executor)
            .links)
        #expect(config.accountPolicy.floorPercent(for: .codex) == 15)
        #expect(config.accountPolicy.floorPercent(for: .opencodego) == nil)
        #expect(config.accountPolicy.resolvedRole(.reviewer).fallbackSource == .executor)
        #expect(!loaded.issues.contains { $0.severity == .error })
        #expect(loaded.issues.isEmpty)
    }

    @Test(arguments: [
        FloorCase(json: "{}", floor: .inherit),
        FloorCase(json: #"{"floorPercent":null,"unrestricted":true}"#, floor: .none),
        FloorCase(json: #"{"floorPercent":null}"#, floor: .inherit, issue: .nullFloorRequiresUnrestricted),
        FloorCase(json: #"{"floorPercent":0}"#, floor: .percent(0), issue: .floorZero),
        FloorCase(json: #"{"floorPercent":100}"#, floor: .percent(100)),
        FloorCase(json: #"{"floorPercent":25.5}"#, floor: .percent(25.5)),
        FloorCase(json: #"{"floorPercent":101}"#, floor: .inherit, issue: .outOfRange),
        FloorCase(json: #"{"floorPercent":-1}"#, floor: .inherit, issue: .outOfRange),
        FloorCase(json: #"{"floorPercent":"x"}"#, floor: .inherit, issue: .invalidType),
        FloorCase(json: #"{"floorPercent":true}"#, floor: .inherit, issue: .invalidType),
        FloorCase(json: #"{"floorPercent":[]}"#, floor: .inherit, issue: .invalidType),
    ])
    func `provider floors preserve absent null and numeric values`(test: FloorCase) throws {
        let loaded = try self.policy(#""providers":{"codex":\#(test.json)}"#)
        #expect(loaded.config.accountPolicy.providerPolicy(.codex).floor == test.floor)
        if let issue = test.issue {
            #expect(loaded.issues.contains {
                $0.code == issue && $0.path == "accountPolicy.providers.codex.floorPercent"
            })
        }
    }

    @Test
    func `partial provider settings retain provider defaults`() throws {
        let loaded = try self.policy(#""providers":{"opencodego":{"floorPercent":10},"grok":{}}"#)
        let policy = loaded.config.accountPolicy
        let go = policy.providerPolicy(.opencodego)
        #expect(go.floor == .percent(10))
        #expect(go.unrestricted)
        #expect(!go.requiresApproval)
        #expect(go.warnPercent == 10)
        #expect(policy.bindingWindows(for: .grok) == [.credits])
        #expect(policy.bindingWindows(for: .opencodego) == [.session, .weekly, .monthly])
    }

    @Test(arguments: [
        WindowsCase(json: "[]", expected: [.session, .weekly], issue: .emptyList),
        WindowsCase(json: #"["weekly","weekly"]"#, expected: [.weekly], issue: .duplicateEntry),
        WindowsCase(json: #"["hourly"]"#, expected: [.session, .weekly], issue: .unknownValue),
        WindowsCase(json: #"["weekly","hourly","session"]"#, expected: [.weekly, .session], issue: .unknownValue),
        WindowsCase(json: #""weekly""#, expected: [.session, .weekly], issue: .invalidType),
        WindowsCase(json: "null", expected: [.session, .weekly], issue: .invalidType),
        WindowsCase(json: #"["monthly","credits"]"#, expected: [.monthly, .credits]),
    ])
    func `binding windows are filtered and normalized`(test: WindowsCase) throws {
        let loaded = try self.policy(#""bindingWindows":\#(test.json)"#)
        #expect(loaded.config.accountPolicy.bindingWindows == test.expected)
        if let issue = test.issue {
            #expect(loaded.issues.contains { $0.code == issue && $0.path.hasPrefix("accountPolicy.bindingWindows") })
        }
    }

    @Test
    func `provider window defaults remain distinct from global defaults`() throws {
        let loaded = try self.policy(#""providers":{"grok":{"bindingWindows":[]}}"#)
        #expect(loaded.config.accountPolicy.bindingWindows(for: .grok) == [.credits])
        #expect(loaded.issues.contains { $0.code == .emptyList })
    }

    @Test
    func `unknown provider and role names produce issues`() throws {
        let loaded = try self.policy(#""providers":{"cursor":{}},"roles":{"tester":{}}"#)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.contains { $0.code == .unknownValue && $0.path == "accountPolicy.providers.cursor" })
        #expect(loaded.issues.contains { $0.code == .unknownValue && $0.path == "accountPolicy.roles.tester" })
    }

    @Test(arguments: [false, true])
    func `decision a preserves either subagent preference order`(goFirst: Bool) throws {
        let codex = #"{"accountKey":"codex-1"},{"accountKey":"codex-2"},{"provider":"grok","accounts":"all"}"#
        let go = #"{"accountKey":"opencodego"}"#
        let chain = goFirst ? "\(go),\(codex)" : "\(codex),\(go)"
        let loaded = try self.policy(#""roles":{"subagent":{"chain":[\#(chain)]}}"#)
        var expected: [ChainLink] = [.account(key("codex-1")), .account(key("codex-2")), .allAccounts(of: .grok)]
        expected.insert(.account(key("opencodego")), at: goFirst ? 0 : expected.count)
        #expect(loaded.config.accountPolicy.resolvedRole(.subagent).links == expected)
        let executorLinks = AccountPolicy.default.resolvedRole(.executor).links
        #expect(loaded.config.accountPolicy.resolvedRole(.executor).links == executorLinks)
    }

    @Test(arguments: [
        ExhaustionCase(mode: .fallback, maxWaitJSON: "null", expectedWait: nil),
        ExhaustionCase(mode: .wait, maxWaitJSON: "null", expectedWait: nil),
        ExhaustionCase(mode: .wait, maxWaitJSON: "60", expectedWait: 60),
        ExhaustionCase(mode: .wait, maxWaitJSON: "1", expectedWait: 1),
        ExhaustionCase(mode: .wait, maxWaitJSON: "0", expectedWait: nil, issue: .outOfRange),
        ExhaustionCase(mode: .wait, maxWaitJSON: "-1", expectedWait: nil, issue: .outOfRange),
        ExhaustionCase(mode: .wait, maxWaitJSON: "1.5", expectedWait: nil, issue: .invalidType),
        ExhaustionCase(mode: .fallback, maxWaitJSON: "60", expectedWait: 60, issue: .maxWaitIgnored),
    ])
    func `decision b preserves planner mode and validates maximum wait`(test: ExhaustionCase) throws {
        let loaded = try self.policy("""
        "roles":{"planner":{"onExhausted":"\(test.mode.rawValue)","maxWaitMinutes":\(test.maxWaitJSON)}}
        """)
        let resolved = loaded.config.accountPolicy.resolvedRole(.planner)
        #expect(resolved.onExhausted == test.mode)
        #expect(resolved.maxWaitMinutes == test.expectedWait)
        #expect(resolved.fallbackSource == nil)
        if let issue = test.issue {
            #expect(loaded.issues.contains { $0.code == issue })
        }
    }

    @Test(arguments: [false, true])
    func `reviewer alias inherits planner settings unless overridden`(overrides: Bool) throws {
        let suffix = overrides ? #", "onExhausted":"wait""# : ""
        let loaded = try self.policy(#""roles":{"reviewer":{"chain":"planner"\#(suffix)}}"#)
        let resolved = loaded.config.accountPolicy.resolvedRole(.reviewer)
        #expect(resolved.links == [.account(key("claude-1")), .account(key("claude-2"))])
        #expect(resolved.onExhausted == (overrides ? .wait : .fallback))
        #expect(resolved.fallbackSource == nil)
        #expect(resolved.fallbackLinks == AccountPolicy.default.resolvedRole(.planner).fallbackLinks)
    }

    @Test(arguments: [
        FallbackCase(json: #""executor""#, source: .executor),
        FallbackCase(json: #"[{"accountKey":"grok-1"}]"#, links: [.account(key("grok-1"))]),
        FallbackCase(json: "null", links: []),
        FallbackCase(
            json: #""nobody""#,
            links: AccountPolicy.default.resolvedRole(.planner).fallbackLinks,
            issue: .unknownValue),
        FallbackCase(
            json: "42",
            links: AccountPolicy.default.resolvedRole(.planner).fallbackLinks,
            issue: .invalidType),
    ])
    func `fallback chain accepts a role inline links or explicit null`(test: FallbackCase) throws {
        let loaded = try self.policy(#""roles":{"planner":{"fallbackChain":\#(test.json)}}"#)
        let resolved = loaded.config.accountPolicy.resolvedRole(.planner)
        #expect(resolved.fallbackSource == test.source)
        #expect(resolved.fallbackLinks == (test.links ?? AccountPolicy.default.resolvedRole(.executor).links))
        if let issue = test.issue {
            #expect(loaded.issues.contains { $0.code == issue })
        }
    }

    @Test
    func `invalid chain links are dropped without losing valid neighbors`() throws {
        let loaded = try self.policy("""
        "roles":{"executor":{"chain":[{"accountKey":"codex-2"},{"accountKey":"Bad"},
        {"provider":"cursor","accounts":"all"},{"provider":"grok","accounts":"one"},
        7,{"provider":"grok","accounts":"all"}]}}
        """)
        #expect(loaded.config.accountPolicy.resolvedRole(.executor).links == [
            .account(key("codex-2")), .allAccounts(of: .grok),
        ])
        #expect(loaded.issues.contains { $0.code == .invalidAccountKey })
        #expect(loaded.issues.contains { $0.code == .unknownValue })
        #expect(loaded.issues.contains { $0.code == .invalidType })
    }

    @Test
    func `chain links cannot mix account and provider selector fields`() throws {
        let loaded = try self.policy("""
        "roles":{"executor":{"chain":[
        {"accountKey":"codex-1","accounts":"all"},
        {"accountKey":"codex-1","provider":"codex","accounts":"all"},
        {"accountKey":"codex-2"}]}}
        """)
        #expect(loaded.config.accountPolicy.resolvedRole(.executor).links == [.account(key("codex-2"))])
        #expect(loaded.issues.filter { $0.code == .invalidAccountKey }.count == 2)
    }

    @Test(arguments: ["[]", #"[{"accountKey":"Bad"}]"#, #""nobody""#, "null", "42"])
    func `unusable role chains fall back to role defaults`(chain: String) throws {
        let loaded = try self.policy(#""roles":{"executor":{"chain":\#(chain)}}"#)
        let executorLinks = AccountPolicy.default.resolvedRole(.executor).links
        #expect(loaded.config.accountPolicy.resolvedRole(.executor).links == executorLinks)
        #expect(!loaded.issues.isEmpty)
    }

    @Test(arguments: [
        ScopeCase(provider: .codex, json: #""agent""#, expected: .agent),
        ScopeCase(provider: .codex, json: #""machine""#, expected: .machine),
        ScopeCase(provider: .claude, json: #""agent""#, expected: .machine, issue: .scopeUnsupported),
        ScopeCase(provider: .grok, json: #""machine""#, expected: .agent, issue: .scopeUnsupported),
        ScopeCase(provider: .opencodego, json: #""agent""#, expected: nil, issue: .scopeIgnored),
        ScopeCase(provider: .codex, json: #""global""#, expected: .agent, issue: .unknownValue),
        ScopeCase(provider: .codex, json: "false", expected: .agent, issue: .invalidType),
    ])
    func `decision c accepts both codex scopes and normalizes unsupported scopes`(test: ScopeCase) throws {
        let loaded = try self.policy("""
        "switching":{"defaultScope":{"\(test.provider.rawValue)":\(test.json)}}
        """)
        #expect(loaded.config.accountPolicy.defaultScope(for: test.provider) == test.expected)
        if let issue = test.issue {
            #expect(loaded.issues.contains { $0.code == issue })
        }
    }

    @Test
    func `switching and audit settings decode and round trip independently`() throws {
        let loaded = try self.policy("""
        "switching":{"lockTimeoutMilliseconds":125,"postCheckSeconds":900},
        "audit":{"enabled":false,"logDryRuns":true,"maxBytes":8192,"keepFiles":5}
        """)
        let policy = loaded.config.accountPolicy
        #expect(policy.switching.lockTimeoutMilliseconds == 125)
        #expect(policy.switching.postCheckSeconds == 900)
        #expect(policy.switching.dryRunByDefault)
        #expect(policy.defaultScope(for: .codex) == .agent)
        #expect(policy.audit == AuditPolicy(enabled: false, logDryRuns: true, maxBytes: 8192, keepFiles: 5))
        #expect(loaded.issues.isEmpty)
        let encoded = try AgentBarJSON.encoder().encode(loaded.config)
        let reloaded = try AgentBarConfigLoader.decode(encoded)
        #expect(reloaded.config.accountPolicy == policy)
        #expect(reloaded.issues.isEmpty)
    }

    @Test(arguments: ["null", "false", "[]", "42", #""invalid""#])
    func `malformed switching and audit sections preserve defaults`(value: String) throws {
        let loaded = try self.policy(#""switching":\#(value),"audit":\#(value)"#)
        #expect(loaded.config.accountPolicy == .default)
        for path in ["accountPolicy.switching", "accountPolicy.audit"] {
            #expect(loaded.issues.contains { $0.path == path && $0.code == .invalidType })
        }
    }

    @Test(arguments: ["null", "true", "1.5", "[]", #""600""#, "9223372036854775808", "1e400"])
    func `malformed switching and audit integers preserve valid sibling fields`(value: String) throws {
        let loaded = try self.policy("""
        "switching":{"lockTimeoutMilliseconds":\(value),"postCheckSeconds":\(value),"dryRunByDefault":false},
        "audit":{"enabled":false,"logDryRuns":true,"maxBytes":\(value),"keepFiles":\(value)}
        """)
        let policy = loaded.config.accountPolicy
        #expect(policy.switching.lockTimeoutMilliseconds == 500)
        #expect(policy.switching.postCheckSeconds == 600)
        #expect(!policy.switching.dryRunByDefault)
        #expect(policy.audit == AuditPolicy(enabled: false, logDryRuns: true))
        for field in [
            "switching.lockTimeoutMilliseconds",
            "switching.postCheckSeconds",
            "audit.maxBytes",
            "audit.keepFiles",
        ] {
            #expect(loaded.issues.contains { $0.path == "accountPolicy.\(field)" && $0.code == .invalidType })
        }
    }

    @Test
    func `malformed audit booleans preserve valid size settings`() throws {
        let loaded = try self.policy("""
        "audit":{"enabled":"false","logDryRuns":1,"maxBytes":4096,"keepFiles":1}
        """)
        #expect(loaded.config.accountPolicy.audit == AuditPolicy(maxBytes: 4096, keepFiles: 1))
        for field in ["enabled", "logDryRuns"] {
            #expect(loaded.issues.contains { $0.path == "accountPolicy.audit.\(field)" && $0.code == .invalidType })
        }
    }

    @Test
    func `shipped config example has complete mappings and decided defaults`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("docs/agentbar-config.example.json"))
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(loaded.issues.isEmpty)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.config.accounts.map(\.accountKey) == [
            key("codex-1"), key("codex-2"), key("claude-1"), key("claude-2"),
            key("grok-1"), key("grok-2"), key("opencodego"), key("opencodego-2"),
        ])
        #expect(loaded.config.accounts.first { $0.accountKey == key("grok-1") }?.source ==
            AccountSourceRef(kind: .grokSystem, id: "live"))
        #expect(loaded.config.accounts.first { $0.accountKey == key("grok-2") }?.source.kind == .grokManaged)
    }

    @Test(arguments: ["0", "-1", "1.5", "true", #""600""#, "null", "[]", "9223372036854775808"])
    func `invalid freshness durations fall back while retired lease limits are ignored`(value: String) throws {
        let loaded = try self.policy(#""maxUsageAgeSeconds":\#(value),"leases":{"maxClaimsPerAccount":\#(value)}"#)
        #expect(loaded.config.accountPolicy.maxUsageAgeSeconds == 600)
        #expect(!loaded.issues.contains { $0.path == "accountPolicy.leases.maxClaimsPerAccount" })
        #expect(loaded.issues.contains { $0.path == "accountPolicy.maxUsageAgeSeconds" })
    }

    @Test(arguments: [9_007_199_254_740_993, Int.max])
    func `large valid integer settings retain their exact values`(value: Int) throws {
        let loaded = try self.policy(#""maxUsageAgeSeconds":\#(value),"leases":{"maxClaimsPerAccount":\#(value)}"#)
        #expect(loaded.config.accountPolicy.maxUsageAgeSeconds == value)
        let data = try AgentBarJSON.encoder().encode(loaded.config)
        let reloaded = try AgentBarConfigLoader.decode(data)
        #expect(reloaded.config.accountPolicy.maxUsageAgeSeconds == value)
    }

    @Test(arguments: ["1e400", "-1e400"])
    func `unrepresentable JSON numbers fall back without rejecting the object`(value: String) throws {
        let loaded = try self.policy(#""switchFloorPercent":\#(value),"maxUsageAgeSeconds":\#(value)"#)
        #expect(loaded.config.accountPolicy.switchFloorPercent == 15)
        #expect(loaded.config.accountPolicy.maxUsageAgeSeconds == 600)
        #expect(loaded.issues.contains { $0.path == "accountPolicy.switchFloorPercent" })
        #expect(loaded.issues.contains { $0.path == "accountPolicy.maxUsageAgeSeconds" })
    }

    @Test
    func `unrepresentable numbers in ignored upstream fields are harmless`() throws {
        let loaded = try self.load("""
        {"machine":{"id":"mini"},"future":{"number":1e400,"list":[-1e400]}}
        """)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.isEmpty)
    }

    @Test(arguments: ["-1", "101", #""25""#, "true", "null", "[]"])
    func `global percentages reject invalid values`(value: String) throws {
        let loaded = try self.policy(#""switchFloorPercent":\#(value),"hysteresisPercent":\#(value)"#)
        #expect(loaded.config.accountPolicy.switchFloorPercent == 15)
        #expect(loaded.config.accountPolicy.hysteresisPercent == 5)
        #expect(loaded.issues.contains { $0.path == "accountPolicy.switchFloorPercent" })
        #expect(loaded.issues.contains { $0.path == "accountPolicy.hysteresisPercent" })
    }

    @Test(arguments: ["null", "false", "[]", "42", #""invalid""#])
    func `malformed nested sections fall back without throwing`(value: String) throws {
        let loaded = try self.load("""
        {"machine":\(value),"accounts":\(value),"accountPolicy":\(value)}
        """)
        #expect(loaded.config.machine.id.rawValue == "local")
        #expect(loaded.config.accounts.isEmpty)
        #expect(loaded.config.accountPolicy == AccountPolicy(excludedProviders: [.grok]))
        #expect(!loaded.issues.isEmpty)
    }

    @Test
    func `malformed policy sections and booleans preserve defaults`() throws {
        let loaded = try self.policy("""
        "providers":[],"roles":false,"defaultRole":"tester","switching":{"dryRunByDefault":"false"},
        "agents":null,"leases":"invalid"
        """)
        #expect(loaded.config.accountPolicy == .default)
        #expect(loaded.issues.contains { $0.code == .invalidType })
        #expect(loaded.issues.contains { $0.code == .unknownValue })
    }

    @Test
    func `plain Codable entry points use the same lenient config decoding`() throws {
        let decoder = AgentBarJSON.decoder()
        let policy = try decoder.decode(AccountPolicy.self, from: Data(#"{"switchFloorPercent":"invalid"}"#.utf8))
        let config = try decoder.decode(AgentBarConfig.self, from: Data("{}".utf8))
        #expect(policy == .default)
        #expect(config.accountPolicy == .default)
        #expect(config.machine.id.rawValue == "local")
    }

    @Test
    func `default config round trip preserves floor and role presence states`() throws {
        let encoder = AgentBarJSON.encoder()
        let data = try encoder.encode(AgentBarConfig.default)
        let loaded = try AgentBarConfigLoader.decode(data)
        #expect(loaded.config.accountPolicy == .default)
        #expect(try encoder.encode(loaded.config) == data)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let policy = try #require(object["accountPolicy"] as? [String: Any])
        let providers = try #require(policy["providers"] as? [String: [String: Any]])
        #expect(providers["codex"]?["floorPercent"] == nil)
        #expect(providers["opencodego"]?["floorPercent"] is NSNull)
    }

    @Test(arguments: [
        #"{"chain":"planner"}"#,
        #"{"chain":"planner","fallbackChain":null,"maxWaitMinutes":null}"#,
        #"{"chain":"planner","fallbackChain":"executor","maxWaitMinutes":60}"#,
    ])
    func `role coding preserves absent null and value overrides`(json: String) throws {
        let first = try AgentBarJSON.decoder().decode(RolePolicy.self, from: Data(json.utf8))
        let data = try AgentBarJSON.encoder().encode(first)
        let second = try AgentBarJSON.decoder().decode(RolePolicy.self, from: data)
        #expect(first == second)
        let original = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
        let encoded = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        #expect(original == encoded)
    }

    private func load(_ json: String) throws -> AgentBarConfigLoader.Loaded {
        try AgentBarConfigLoader.decode(Data(json.utf8))
    }

    private func policy(_ fields: String) throws -> AgentBarConfigLoader.Loaded {
        try self.load(#"{"machine":{"id":"mini"},"accountPolicy":{\#(fields)}}"#)
    }

    struct FloorCase: Sendable {
        let json: String
        let floor: FloorSetting
        var issue: PolicyIssueCode?
    }

    struct WindowsCase: Sendable {
        let json: String
        let expected: [QuotaWindowKind]
        var issue: PolicyIssueCode?
    }

    struct ExhaustionCase: Sendable {
        let mode: OnExhausted
        let maxWaitJSON: String
        let expectedWait: Int?
        var issue: PolicyIssueCode?
    }

    struct FallbackCase: Sendable {
        let json: String
        var links: [ChainLink]?
        var source: AgentRole?
        var issue: PolicyIssueCode?
    }

    struct ScopeCase: Sendable {
        let provider: AccountProvider
        let json: String
        let expected: SwitchScope?
        var issue: PolicyIssueCode?
    }

    private static let documentConfig = """
    {
      "version": 1, "providers": [],
      "machine": { "id": "mini", "displayName": "Mac mini" },
      "accounts": [
        { "accountKey": "codex-1", "provider": "codex", "label": "Codex 1",
          "source": { "kind": "codex-managed", "id": "6F0C2A1E-0000-4000-8000-000000000001" } },
        { "accountKey": "codex-2", "provider": "codex", "label": "Codex 2",
          "source": { "kind": "codex-managed", "id": "6F0C2A1E-0000-4000-8000-000000000002" } },
        { "accountKey": "claude-1", "provider": "claude", "label": "Claude 1",
          "source": { "kind": "claude-swap", "id": "1" } },
        { "accountKey": "claude-2", "provider": "claude", "label": "Claude 2",
          "source": { "kind": "claude-swap", "id": "2" } },
        { "accountKey": "grok-1", "provider": "grok", "label": "Grok 1",
          "source": { "kind": "grok-system", "id": "live" } },
        { "accountKey": "opencodego-2", "provider": "opencodego", "label": "OpenCode Go 2",
          "source": { "kind": "token-account", "id": "fixture-go-2" } },
        { "accountKey": "opencodego", "provider": "opencodego", "label": "OpenCode Go",
          "source": { "kind": "token-account", "id": "B1D9..." },
          "credentialRef": { "keychainService": "com.bensheridanedwards.agentbar.accounts",
                             "keychainAccount": "opencodego" } }
      ],
      "accountPolicy": {
        "switchFloorPercent": 15, "hysteresisPercent": 5, "maxUsageAgeSeconds": 600,
        "bindingWindows": ["session", "weekly"],
        "providers": {
          "codex": { "floorPercent": 15 }, "claude": { "floorPercent": 15 },
          "grok": { "floorPercent": 15, "bindingWindows": ["credits"] },
          "opencodego": { "unrestricted": true, "floorPercent": null, "requiresApproval": false,
                          "warnPercent": 10, "bindingWindows": ["session", "weekly", "monthly"] }
        },
        "roles": {
          "executor": { "chain": [ { "accountKey": "codex-1" }, { "accountKey": "codex-2" },
                                   { "accountKey": "claude-1" }, { "accountKey": "claude-2" },
                                   { "accountKey": "opencodego" },
                                   { "accountKey": "opencodego-2" } ], "fallbackChain": null },
          "subagent": { "chain": [ { "accountKey": "codex-1" }, { "accountKey": "codex-2" },
                                   { "accountKey": "claude-1" }, { "accountKey": "claude-2" },
                                   { "accountKey": "opencodego" },
                                   { "accountKey": "opencodego-2" } ], "fallbackChain": null },
          "planner": { "chain": [ { "accountKey": "claude-1" }, { "accountKey": "claude-2" } ],
                       "onExhausted": "fallback", "fallbackChain": "executor", "maxWaitMinutes": null },
          "reviewer": { "chain": "planner" }
        },
        "defaultRole": "executor",
        "switching": { "defaultScope": { "codex": "agent", "claude": "machine", "grok": "agent" },
                       "dryRunByDefault": true },
        "agents": { "ttlSeconds": 600, "maxAgents": 64 },
        "leases": { "ttlSeconds": 600, "maxClaimsPerAccount": 1000 },
        "audit": { "enabled": true, "logDryRuns": false, "maxBytes": 1048576, "keepFiles": 3 }
      },
      "serve": { "bind": "tailscale", "port": 8765, "webUI": false },
      "peers": [ { "machine": "studio", "baseURL": "http://100.101.102.103:8765",
                   "tokenRef": { "keychainService": "com.bensheridanedwards.agentbar.peers",
                                 "keychainAccount": "studio" } } ]
    }
    """
}

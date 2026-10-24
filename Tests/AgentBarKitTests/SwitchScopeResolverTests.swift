import AgentBarKit
import Foundation
import Testing

struct SwitchScopeResolverTests {
    @Test(arguments: [
        CapabilityCase(provider: .codex, scopes: [.agent, .machine]),
        CapabilityCase(provider: .claude, scopes: [.machine]),
        CapabilityCase(provider: .grok, scopes: [.agent]),
        CapabilityCase(provider: .opencodego, scopes: []),
    ])
    func `current capabilities describe every supported provider scope`(test: CapabilityCase) {
        let capabilities = SwitchCapabilities.current
        #expect(capabilities.supportedScopes[test.provider] == test.scopes)
        #expect(capabilities.isHandoffOnly(test.provider) == test.scopes.isEmpty)
        for scope in SwitchScope.allCases {
            #expect(capabilities.supports(scope, for: test.provider) == test.scopes.contains(scope))
        }
    }

    @Test(arguments: SwitchScope.allCases, [SwitchScope?.none, .agent, .machine])
    func `both Codex defaults allow explicit requests to take precedence`(
        defaultScope: SwitchScope,
        requested: SwitchScope?)
    {
        var policy = SwitchingPolicy()
        policy.defaultScope[.codex] = defaultScope
        for from in [AccountProvider?.none, .codex] {
            let decision = SwitchScopeResolver.resolve(requested: requested, from: from, to: .codex, policy: policy)
            #expect(decision == .credentialSwitch(
                scope: requested ?? defaultScope,
                source: requested == nil ? .default : .request))
        }
    }

    @Test(arguments: SwitchScope.allCases, [
        ScopeCase(provider: .claude, requested: nil, decision: .credentialSwitch(scope: .machine, source: .default)),
        ScopeCase(
            provider: .claude,
            requested: .machine,
            decision: .credentialSwitch(scope: .machine, source: .request)),
        ScopeCase(provider: .claude, requested: .agent, decision: .refused(
            code: .scopeUnsupported, detail: "claude does not support scope agent")),
        ScopeCase(provider: .grok, requested: nil, decision: .credentialSwitch(scope: .agent, source: .default)),
        ScopeCase(provider: .grok, requested: .agent, decision: .credentialSwitch(scope: .agent, source: .request)),
        ScopeCase(provider: .grok, requested: .machine, decision: .refused(
            code: .scopeUnsupported, detail: "grok does not support scope machine")),
    ])
    func `Claude and Grok scope support is independent of the Codex default`(
        codexDefault: SwitchScope,
        test: ScopeCase)
    {
        var policy = SwitchingPolicy()
        policy.defaultScope[.codex] = codexDefault
        for from in [nil, test.provider] {
            #expect(SwitchScopeResolver.resolve(
                requested: test.requested,
                from: from,
                to: test.provider,
                policy: policy) == test.decision)
        }
    }

    @Test(arguments: [
        ScopeCase(provider: .codex, requested: nil, decision: .credentialSwitch(scope: .agent, source: .default)),
        ScopeCase(provider: .claude, requested: nil, decision: .credentialSwitch(scope: .machine, source: .default)),
        ScopeCase(provider: .grok, requested: nil, decision: .credentialSwitch(scope: .agent, source: .default)),
        ScopeCase(provider: .opencodego, requested: nil, decision: .handoff(source: .default, warnings: [])),
    ])
    func `missing configured scopes use the provider fallback`(test: ScopeCase) {
        let decision = SwitchScopeResolver.resolve(
            requested: nil,
            from: test.provider,
            to: test.provider,
            policy: SwitchingPolicy(defaultScope: [:]))
        #expect(decision == test.decision)
    }

    @Test(arguments: AccountProvider.allCases, [
        FallbackCase(scopes: [.agent], expected: .agent),
        FallbackCase(scopes: [.machine], expected: .machine),
        FallbackCase(scopes: [.agent, .machine], expected: .agent),
    ])
    func `missing configured scopes follow injected capabilities for every provider`(
        provider: AccountProvider,
        test: FallbackCase)
    {
        let capabilities = SwitchCapabilities(supportedScopes: [provider: test.scopes])
        let decision = SwitchScopeResolver.resolve(
            requested: nil,
            from: provider,
            to: provider,
            policy: SwitchingPolicy(defaultScope: [:]),
            capabilities: capabilities)
        #expect(decision == .credentialSwitch(scope: test.expected, source: .default))
    }

    @Test(arguments: SwitchScope.allCases, [SwitchScope?.none, .agent, .machine])
    func `all provider changes are handoffs under either Codex default`(
        codexDefault: SwitchScope,
        requested: SwitchScope?)
    {
        var policy = SwitchingPolicy()
        policy.defaultScope[.codex] = codexDefault
        for from in AccountProvider.allCases {
            for to in AccountProvider.allCases where from != to {
                let decision = SwitchScopeResolver.resolve(requested: requested, from: from, to: to, policy: policy)
                #expect(decision == .handoff(
                    source: requested == nil ? .default : .request,
                    warnings: requested == .machine ? [PolicyWarning("scope-ignored-for-handoff")] : []))
            }
        }
    }

    @Test(arguments: SwitchScope.allCases, [SwitchScope?.none, .agent, .machine])
    func `OpenCode Go is always a handoff including without a current provider`(
        codexDefault: SwitchScope,
        requested: SwitchScope?)
    {
        var policy = SwitchingPolicy()
        policy.defaultScope[.codex] = codexDefault
        policy.defaultScope[.opencodego] = .machine
        for from in [AccountProvider?.none, .opencodego] {
            let decision = SwitchScopeResolver.resolve(
                requested: requested,
                from: from,
                to: .opencodego,
                policy: policy)
            #expect(decision == .handoff(
                source: requested == nil ? .default : .request,
                warnings: requested == .machine ? [PolicyWarning("scope-ignored-for-handoff")] : []))
        }
    }

    @Test(arguments: [AccountProvider.claude, .grok])
    func `unsupported configured defaults refuse until configuration is validated`(provider: AccountProvider) {
        let unsupported: SwitchScope = provider == .claude ? .agent : .machine
        let supported: SwitchScope = provider == .claude ? .machine : .agent
        var config = AgentBarConfig.default
        config.accountPolicy.switching.defaultScope[provider] = unsupported
        let refused = SwitchScopeResolver.resolve(
            requested: nil,
            from: provider,
            to: provider,
            policy: config.accountPolicy.switching)
        #expect(refused == .refused(
            code: .scopeUnsupported,
            detail: "\(provider.rawValue) does not support scope \(unsupported.rawValue)"))

        let loaded = AgentBarConfigLoader.validate(config)
        #expect(loaded.config.accountPolicy.defaultScope(for: provider) == supported)
        #expect(loaded.issues.contains {
            $0.code == .scopeUnsupported && $0.path == "accountPolicy.switching.defaultScope.\(provider.rawValue)"
        })
        #expect(SwitchScopeResolver.resolve(
            requested: nil,
            from: provider,
            to: provider,
            policy: loaded.config.accountPolicy.switching) == .credentialSwitch(scope: supported, source: .default))
    }

    @Test(arguments: [SwitchScope?.none, .agent, .machine])
    func `future Claude agent support requires only a capabilities change`(requested: SwitchScope?) {
        var capabilities = SwitchCapabilities.current
        capabilities.supportedScopes[.claude] = [.agent, .machine]
        var policy = SwitchingPolicy()
        policy.defaultScope[.claude] = .agent
        let decision = SwitchScopeResolver.resolve(
            requested: requested,
            from: .claude,
            to: .claude,
            policy: policy,
            capabilities: capabilities)
        #expect(decision == .credentialSwitch(
            scope: requested ?? .agent,
            source: requested == nil ? .default : .request))
    }

    @Test(arguments: [false, true])
    func `empty or omitted capabilities refuse account switches but allow provider handoffs`(includeEmptyEntry: Bool) {
        let capabilities = SwitchCapabilities(supportedScopes: includeEmptyEntry ? [.codex: []] : [:])
        #expect(capabilities.isHandoffOnly(.codex))
        #expect(!capabilities.supports(.agent, for: .codex))
        #expect(!capabilities.supports(.machine, for: .codex))
        #expect(SwitchScopeResolver.resolve(
            requested: .machine,
            from: .codex,
            to: .codex,
            policy: SwitchingPolicy(),
            capabilities: capabilities) == .refused(
            code: .switcherUnavailable,
            detail: "No Agent Bar switch adapter is available for this account"))
        #expect(SwitchScopeResolver.resolve(
            requested: .machine,
            from: .claude,
            to: .codex,
            policy: SwitchingPolicy(),
            capabilities: capabilities) == .handoff(
            source: .request,
            warnings: [PolicyWarning("scope-ignored-for-handoff")]))
    }

    @Test
    func `scope provenance has stable wire values`() throws {
        #expect(ScopeSource.allCases.map(\.rawValue) == ["request", "default"])
        for source in ScopeSource.allCases {
            let data = try AgentBarJSON.encoder().encode(source)
            #expect(String(bytes: data, encoding: .utf8) == "\"\(source.rawValue)\"")
            #expect(try AgentBarJSON.decoder().decode(ScopeSource.self, from: data) == source)
        }
    }

    struct CapabilityCase: Sendable {
        let provider: AccountProvider
        let scopes: Set<SwitchScope>
    }

    struct FallbackCase: Sendable {
        let scopes: Set<SwitchScope>
        let expected: SwitchScope
    }

    struct ScopeCase: Sendable {
        let provider: AccountProvider
        let requested: SwitchScope?
        let decision: ScopeDecision
    }
}

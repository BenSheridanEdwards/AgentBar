import AgentBarKit
import Testing

struct SwitchAvailabilityTests {
    @Test(arguments: [nil, AccountProvider.claude])
    func `missing adapter refuses account switches without inventing a provider handoff`(
        _ current: AccountProvider?)
    {
        var capabilities = SwitchCapabilities.current
        capabilities.supportedScopes[.claude] = []
        let result = SwitchScopeResolver.resolve(
            requested: nil, from: current, to: .claude, policy: .init(), capabilities: capabilities)
        guard case let .refused(code, _) = result else {
            Issue.record("An unavailable account switch must be refused")
            return
        }
        #expect(code == .switcherUnavailable)
    }

    @Test
    func `a provider handoff remains available without a credential switch adapter`() {
        var capabilities = SwitchCapabilities.current
        capabilities.supportedScopes[.claude] = []
        let result = SwitchScopeResolver.resolve(
            requested: nil, from: .codex, to: .claude, policy: .init(), capabilities: capabilities)
        #expect(result == .handoff(source: .default, warnings: []))
    }

    @Test(arguments: [nil, AccountProvider.opencodego])
    func `an intrinsically handoff only provider remains available`(_ current: AccountProvider?) {
        let result = SwitchScopeResolver.resolve(requested: nil, from: current, to: .opencodego, policy: .init())
        #expect(result == .handoff(source: .default, warnings: []))
    }
}

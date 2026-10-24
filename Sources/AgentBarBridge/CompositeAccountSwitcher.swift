import AgentBarKit

public struct CompositeAccountSwitcher: AccountSwitcher {
    private let codex: any AccountSwitcher
    private let claude: any AccountSwitcher
    private let grok: any AccountSwitcher
    private let openCodeGo: any AccountSwitcher

    public init(
        codex: any AccountSwitcher,
        claude: any AccountSwitcher = UnavailableAccountSwitcher(),
        grok: any AccountSwitcher = UnavailableAccountSwitcher(),
        openCodeGo: any AccountSwitcher = OpenCodeGoHandoff())
    {
        self.codex = codex
        self.claude = claude
        self.grok = grok
        self.openCodeGo = openCodeGo
    }

    public func perform(_ plan: SwitchPlan) async throws(SwitchRefusal) -> SwitchOutcome {
        // Provider-specific by design: dispatch each plan to its provider's switch or handoff mechanism.
        switch plan.provider {
        case .codex:
            try await self.codex.perform(plan)
        case .opencodego:
            try await self.openCodeGo.perform(plan)
        case .claude:
            try await self.claude.perform(plan)
        case .grok:
            try await self.grok.perform(plan)
        }
    }
}

import CodexBarCore

extension UsageStore {
    func style(for provider: UsageProvider) -> IconStyle {
        self.providerSpecs[provider]?.style ?? .codex
    }
}

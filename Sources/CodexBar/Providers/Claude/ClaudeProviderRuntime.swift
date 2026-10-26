import CodexBarCore

@MainActor
final class ClaudeProviderRuntime: ProviderRuntime {
    let id: UsageProvider = .claude
    func start(context: ProviderRuntimeContext) { context.store.startClaudeNativeDiscovery() }
    func stop(context: ProviderRuntimeContext) { context.store.stopClaudeNativeDiscovery() }
    func settingsDidChange(context: ProviderRuntimeContext) {
        if context.store.isEnabled(.claude) {
            context.store.startClaudeNativeDiscovery()
            context.store.scheduleClaudeSwapAccountRefresh()
        } else { context.store.stopClaudeNativeDiscovery() }
    }
}

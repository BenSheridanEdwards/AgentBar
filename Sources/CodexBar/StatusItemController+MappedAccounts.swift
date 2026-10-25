import AppKit

extension StatusItemController {
    func addMappedAccountMenuCards(to menu: NSMenu, context: MenuCardContext) -> Bool {
        guard self.settings.multiAccountMenuLayout == .stacked else { return false }
        // Keep Codex's account interaction and capture-menu wiring on its established renderer.
        if context.currentProvider == .codex, context.codexAccountDisplay != nil { return false }
        let mapped = self.store.mappedAccountMenuRows(for: context.currentProvider)
        guard !mapped.isEmpty else { return false }
        self.addStackedMenuCards(mapped.compactMap(\.model), to: menu, context: context)
        self.addAccountAgnosticCostMenuSection(to: menu, context: context)
        return true
    }
}

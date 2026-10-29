import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore

extension StatusItemController {
    var liveAccountDetection: AppLiveAccountDetection {
        get { self.store.appLiveAccountDetection }
        set { self.store.appLiveAccountDetection = newValue }
    }

    func makeCodexAccountSwitcherItem(
        display: CodexAccountMenuDisplay,
        menu: NSMenu,
        width: CGFloat) -> NSMenuItem
    {
        let labels = self.settings.agentBarAccountLabels
        let mapped = display.accounts.filter {
            CodexAccountSwitcherLabeling.configuredLabel(for: $0, accountLabels: labels) != nil
        }
        let view = CodexAccountSwitcherView(
            accounts: mapped.isEmpty ? display.accounts : mapped,
            selectedAccountID: display.activeVisibleAccountID,
            width: width,
            hidePersonalInfo: self.settings.hidePersonalInfo,
            accountLabels: self.settings.agentBarAccountLabels,
            onSelect: { [weak self, weak menu] account in
                guard let self else { return }
                self.handleCodexVisibleAccountSelection(account, menu: menu)
            })
        let item = NSMenuItem()
        item.title = ""
        item.view = view
        item.isEnabled = false
        return item
    }

    func addLiveAccountSwitcher(to menu: NSMenu, provider: UsageProvider, captureMenu: NSMenu) {
        // Provider-specific by design: Grok and Go use this menu; Codex and Claude have their own account switchers.
        guard [.grok, .opencodego].contains(provider),
              self.settings.agentBarAccountLabels.entries
                  .contains(where: { $0.ref.provider.rawValue == provider.rawValue })
        else { return }
        self.refreshLiveAccountDetectionIfNeeded(menu: captureMenu, provider: provider)
        do {
            let model = try self.liveAccountMenuModel(for: provider)
            for option in model.options {
                let item = AppLiveAccountMenuItem(title: option.title) { [weak self, weak captureMenu] in
                    self?.startLiveAccountSwitch(model: model, id: option.id, provider: provider, menu: captureMenu)
                }
                item.isEnabled = !option.isLive && option.disabledReason == nil && self.loginTask == nil
                item.state = option.isLive ? .on : .off
                item.toolTip = option.disabledReason ?? "Switch the machine's live account"
                menu.addItem(item)
                if let reason = option.disabledReason {
                    let explanation = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
                    explanation.isEnabled = false
                    menu.addItem(explanation)
                }
            }
        } catch {
            let item = NSMenuItem(
                title: "Live account switch unavailable: \(error.localizedDescription)",
                action: nil,
                keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
    }

    func liveAccountMenuModel(for provider: UsageProvider) throws -> AppLiveAccountMenuModel {
        let entries = self.settings.agentBarAccountLabels.entries
            .filter { $0.ref.provider.rawValue == provider.rawValue }
        // Provider-specific by design: Codex options come from its reconciled live and managed account projection.
        switch provider {
        case .codex:
            let accounts = self.settings.codexVisibleAccountProjectionForMenuDisplay?.visibleAccounts ?? []
            let options = entries.map { entry in
                let account = accounts.first {
                    entry.ref.source == .codexSystem ? $0.isLive && $0.storedAccountID == nil
                        : $0.storedAccountID?.uuidString.lowercased() == entry.ref.opaqueID
                }
                return AppLiveAccountMenuModel.Option(
                    id: entry.ref.opaqueID,
                    label: entry.label,
                    isLive: account?.isLive == true,
                    disabledReason: account == nil ? "Saved Codex account is unavailable." : nil)
            }
            return AppLiveAccountMenuModel(options: options) { [weak self] id in
                guard let self, let uuid = UUID(uuidString: id) else { return }
                let result = await self.codexAccountPromotionCoordinator.promote(managedAccountID: uuid)
                if case let .failure(error) = result { throw error }
            }
        // Provider-specific by design: Grok live identity and promotion use managed-home ownership, not token rows.
        case .grok:
            guard let context = self.liveAccountDetection.context else {
                throw AppAccountPromotionError(message: "Checking the live account…")
            }
            let coordinator = context.grok
            let liveID = self.liveAccountDetection.liveGrokID
            return AppLiveAccountMenuModel(options: entries.map {
                .init(
                    id: $0.ref.opaqueID,
                    label: $0.label,
                    isLive: $0.ref.opaqueID == liveID,
                    disabledReason: $0.ref
                        .source == .grokManaged ? self.liveAccountDetection
                        .grokError : "Import this Grok login as a managed account first.")
            }) { [weak self] id in
                guard let uuid = UUID(uuidString: id) else { return }
                let warning = try await coordinator.promote(managedAccountID: uuid)
                // Provider-specific by design: Grok CLI selection must follow live after app promotion.
                self?.settings.updateProviderConfig(provider: .grok) { $0.grokActiveSource = .liveSystem }
                self?.lastLiveAccountSwitchNote = warning
            }
        case .opencodego:
            guard let context = self.liveAccountDetection.context else {
                throw AppAccountPromotionError(message: "Checking the live account…")
            }
            let coordinator = context.go
            let accounts = self.settings.tokenAccounts(for: .opencodego)
            var options = entries.map { entry in
                let account = accounts.first { $0.id.uuidString.lowercased() == entry.ref.opaqueID }
                return AppLiveAccountMenuModel.Option(
                    id: entry.ref.opaqueID,
                    label: entry.label,
                    isLive: self.liveAccountDetection.liveGoIDs.contains(entry.ref.opaqueID),
                    disabledReason: account == nil ? "No saved CLI API key is available for this account."
                        : account.flatMap { OpenCodeGoAccountPromotionCoordinator.disabledReason(account: $0) }
                        ?? self.liveAccountDetection.goError)
            }
            let mappedIDs = Set(options.map(\.id))
            // Provider-specific by design: Go API-key rows use token-account labels and retain the selected Go index.
            options += accounts.filter { !mappedIDs.contains($0.id.uuidString.lowercased()) }.map { account in
                .init(
                    id: account.id.uuidString.lowercased(),
                    label: self.settings.accountLabel(for: .opencodego, tokenAccount: account).displayName,
                    isLive: self.liveAccountDetection.liveGoIDs.contains(account.id.uuidString.lowercased()),
                    disabledReason: OpenCodeGoAccountPromotionCoordinator.disabledReason(account: account)
                        ?? self.liveAccountDetection.goError)
            }
            return AppLiveAccountMenuModel(options: options) { [weak self] id in
                guard let self else { return }
                let current = self.settings.tokenAccounts(for: .opencodego)
                guard let account = current.first(where: { $0.id.uuidString.lowercased() == id }) else {
                    throw AppAccountPromotionError(
                        message: "The selected account is no longer available.",
                        refusal: .unknownTarget)
                }
                self.lastLiveAccountSwitchNote = try await coordinator.promote(account: account, knownAccounts: current)
                // Resolve again after the asynchronous write; the settings list may have changed meanwhile.
                if let index = self.settings.tokenAccounts(for: .opencodego)
                    .firstIndex(where: { $0.id == account.id })
                {
                    self.settings.setActiveTokenAccountIndex(index, for: .opencodego)
                }
            }
        default: return AppLiveAccountMenuModel(options: []) { _ in }
        }
    }

    func refreshLiveAccountDetectionIfNeeded(menu: NSMenu, provider: UsageProvider) {
        guard self.settings.agentBarAccountLabels.entries
            .contains(where: { [.grok, .opencodego].contains($0.ref.provider) }),
            !self.liveAccountDetection.isRefreshing,
            self.liveAccountDetection.refreshedAt.map({ Date().timeIntervalSince($0) >= 5 }) ?? true else { return }
        let accounts = self.settings.tokenAccounts(for: .opencodego)
        Task { @MainActor [weak self, weak menu] in
            guard let self else { return }
            await self.liveAccountDetection.refresh(goAccounts: accounts)
            self.store.mappedAccountSnapshotsRevision &+= 1
            if let menu { self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: provider) }
        }
    }

    func switchLiveCodexAccount(_ account: CodexVisibleAccount, menu: NSMenu?) {
        guard !account.isLive, let id = account.storedAccountID else { return }
        let coordinator = self.codexAccountPromotionCoordinator
        let model = AppLiveAccountMenuModel(options: [.init(id: id.uuidString, label: "Codex", isLive: false)]) { _ in
            let result = await coordinator.promote(managedAccountID: id)
            if case let .failure(error) = result { throw error }
        }
        // Provider-specific by design: Codex promotion uses the managed UUID and its live-switch confirmation flow.
        self.startLiveAccountSwitch(model: model, id: id.uuidString, provider: .codex, menu: menu)
    }

    private func startLiveAccountSwitch(
        model: AppLiveAccountMenuModel,
        id: String,
        provider: UsageProvider,
        menu: NSMenu?)
    {
        guard self.loginTask == nil else { return }
        if provider == .codex {
            let confirmed: Bool
            if let confirmation = self.liveAccountSwitchConfirmation {
                confirmed = confirmation(id)
            } else {
                let alert = NSAlert()
                alert.messageText = "Switch the live Codex account?"
                alert.informativeText = "This rewrites the live Codex login used by CLI sessions on this Mac. " +
                    "Restart running codex sessions and bots afterwards. Linked managed homes use the live " +
                    "Codex configuration, sessions and MCP settings."
                alert.addButton(withTitle: "Switch Account")
                alert.addButton(withTitle: "Cancel")
                confirmed = alert.runModal() == .alertFirstButtonReturn
            }
            guard confirmed else { return }
        }
        self.lastLiveAccountSwitchNote = nil
        self.advanceMenuInteraction(for: menu)
        self.loginTask = Task { @MainActor [weak self, weak menu] in
            guard let self else { return }
            defer { self.loginTask = nil }
            do {
                try await model.select(id: id)
                // Provider-specific by design: Codex refreshes itself; Go and Grok need a usage refresh.
                if provider != .codex {
                    await ProviderInteractionContext.$current.withValue(.userInitiated) {
                        await self.store.refreshProvider(provider)
                    }
                }
                await self.liveAccountDetection.refresh(goAccounts: self.settings.tokenAccounts(for: .opencodego))
                let note = provider == .codex ? self.codexAccountPromotionCoordinator.daemonRestartNote : self
                    .lastLiveAccountSwitchNote
                if let note { self.presentLoginAlert(title: "Live account switched", message: note) }
            } catch {
                self.presentLoginAlert(title: "Could not switch live account", message: error.localizedDescription)
            }
            if let menu { self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: provider) }
        }
    }
}

@MainActor
private final class AppLiveAccountMenuItem: NSMenuItem {
    let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(self.activate), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError("Use init(title:handler:)") }

    @objc private func activate() { self.handler() }
}

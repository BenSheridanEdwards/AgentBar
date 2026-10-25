import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore

extension StatusItemController {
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
                self.switchLiveCodexAccount(account, menu: menu)
            })
        let item = NSMenuItem()
        item.title = ""
        item.view = view
        item.isEnabled = false
        return item
    }

    func addLiveAccountSwitcher(to menu: NSMenu, provider: UsageProvider, captureMenu: NSMenu) {
        guard [.codex, .grok, .opencodego].contains(provider),
              self.settings.agentBarAccountLabels.entries
                  .contains(where: { $0.ref.provider.rawValue == provider.rawValue })
        else { return }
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
        case .grok:
            let paths = try AgentBarStatePaths.production()
            let coordinator = GrokAccountPromotionCoordinator(
                store: .init(fileURL: paths.managedGrokAccounts),
                homes: .init(baseEnvironment: [:], userHome: FileManager.default.homeDirectoryForCurrentUser),
                audit: .production())
            let liveID = try coordinator.liveManagedAccountID()?.uuidString.lowercased()
            return AppLiveAccountMenuModel(options: entries.map {
                .init(
                    id: $0.ref.opaqueID,
                    label: $0.label,
                    isLive: $0.ref.opaqueID == liveID,
                    disabledReason: $0.ref
                        .source == .grokManaged ? nil : "Import this Grok login as a managed account first.")
            }) { [weak self] id in
                guard let uuid = UUID(uuidString: id) else { return }
                let warning = try await coordinator.promote(managedAccountID: uuid)
                // The CLI must follow default .grok after an app promotion, rather than its old managed selection.
                self?.settings.updateProviderConfig(provider: .grok) { $0.grokActiveSource = .liveSystem }
                if let warning { self?.presentLoginAlert(title: "Grok account switched", message: warning) }
            }
        case .opencodego:
            let coordinator = try self.openCodeGoPromotionCoordinator()
            let accounts = self.settings.tokenAccounts(for: .opencodego)
            let options = try entries.map { entry in
                let account = accounts.first { $0.id.uuidString.lowercased() == entry.ref.opaqueID }
                return try AppLiveAccountMenuModel.Option(
                    id: entry.ref.opaqueID,
                    label: entry.label,
                    isLive: account.map { try coordinator.isLive(account: $0) } ?? false,
                    disabledReason: account.map { OpenCodeGoAccountPromotionCoordinator.disabledReason(account: $0) }
                        ?? "No saved CLI API key is available for this account.")
            }
            return AppLiveAccountMenuModel(options: options) { [weak self] id in
                guard let self,
                      let index = accounts.firstIndex(where: { $0.id.uuidString.lowercased() == id }) else { return }
                let warning = try await coordinator.promote(account: accounts[index])
                self.settings.setActiveTokenAccountIndex(index, for: .opencodego)
                if let warning { self.presentLoginAlert(title: "OpenCode Go account switched", message: warning) }
            }
        default: return AppLiveAccountMenuModel(options: []) { _ in }
        }
    }

    private func openCodeGoPromotionCoordinator() throws -> OpenCodeGoAccountPromotionCoordinator {
        // This also prevents menu rendering in tests from discovering a real CLI home.
        _ = try AgentBarStatePaths.production()
        let environment = ProcessInfo.processInfo.environment
        let userHome = FileManager.default.homeDirectoryForCurrentUser
        let dataHome = environment["XDG_DATA_HOME"].flatMap { path in
            (path as NSString).isAbsolutePath ? URL(fileURLWithPath: path) : nil
        } ?? userHome.appendingPathComponent(".local/share")
        let root = dataHome.appendingPathComponent("opencode").resolvingSymlinksInPath()
        return .init(
            authURL: root.appendingPathComponent("auth.json"),
            databaseURL: root.appendingPathComponent("opencode.db"),
            audit: .production(),
            environment: environment)
    }

    func switchLiveCodexAccount(_ account: CodexVisibleAccount, menu: NSMenu?) {
        guard !account.isLive, let id = account.storedAccountID else { return }
        let coordinator = self.codexAccountPromotionCoordinator
        let model = AppLiveAccountMenuModel(options: [.init(id: id.uuidString, label: "Codex", isLive: false)]) { _ in
            let result = await coordinator.promote(managedAccountID: id)
            if case let .failure(error) = result { throw error }
        }
        self.startLiveAccountSwitch(model: model, id: id.uuidString, provider: .codex, menu: menu)
    }

    private func startLiveAccountSwitch(
        model: AppLiveAccountMenuModel,
        id: String,
        provider: UsageProvider,
        menu: NSMenu?)
    {
        guard self.loginTask == nil else { return }
        self.advanceMenuInteraction(for: menu)
        self.loginTask = Task { @MainActor [weak self, weak menu] in
            guard let self else { return }
            defer { self.loginTask = nil }
            do {
                try await model.select(id: id)
                if provider != .codex {
                    await ProviderInteractionContext.$current.withValue(.userInitiated) {
                        await self.store.refreshProvider(provider)
                    }
                }
                if let note = self.codexAccountPromotionCoordinator.daemonRestartNote, provider == .codex {
                    self.presentLoginAlert(title: "Codex account switched", message: note)
                }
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

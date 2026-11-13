import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

extension UsageStore {
    /// Consume already owned account measurements; never initiate a provider/auth read for an alarm.
    func checkFloorBreaches() {
        guard !SettingsStore.isRunningTests else { return }
        var observations: [AccountUsageObservation] = self.codexAccountSnapshots.compactMap { account in
            let identity: ProviderAccountIdentity
            if let id = account.account.storedAccountID {
                identity = .init(source: "codex-managed", opaqueID: id.uuidString.lowercased())
            } else if account.account.selectionSource == .liveSystem {
                identity = .init(source: "codex", opaqueID: "live")
            } else { return nil }
            return AccountObservationMapper.map(
                provider: .codex,
                identity: identity,
                snapshot: account.snapshot,
                error: account.error)
        }
        if self.settings.codexActiveSource == .liveSystem,
           self.lastCodexUsagePublicationGuard?.source == .liveSystem,
           !observations.contains(where: { $0.ref.source == .codexSystem }),
           let usage = self.snapshot(for: .codex)
        {
            if let observation = AccountObservationMapper.map(
                provider: .codex,
                snapshot: usage)
            { observations.append(observation) }
        }
        observations += self.claudeSwapAccountSnapshots.compactMap { AccountObservationMapper.map($0) }
        for provider in [UsageProvider.codex, .claude] {
            observations += (self.accountSnapshots[provider.instanceID] ?? []).compactMap { account in
                AccountObservationMapper.map(
                    provider: provider,
                    identity: .init(
                        source: "token",
                        opaqueID: account.account.id.uuidString.lowercased()),
                    snapshot: account.snapshot,
                    error: account.error)
            }
        }
        let observationsToCheck = observations
        let configURL = self.settings.configStore.fileURL
        let previous = self.floorBreachTask
        self.floorBreachTask = Task.detached(priority: .utility) {
            await previous?.value
            do {
                let paths = try AgentBarStatePaths.production()
                let config = try AgentBarConfigFile.load(url: configURL).config
                let accounts = AccountInventoryBuilder.build(
                    mappings: config.accounts,
                    observations: observationsToCheck)
                try await FloorBreachNotifier.check(
                    accounts: accounts,
                    policy: config.accountPolicy,
                    now: Date(),
                    store: FileFloorBreachStore(fileURL: paths.floorBreaches),
                    post: { breach in
                        await MainActor.run {
                            AppNotifications.shared.post(
                                idPrefix: "agentbar-floor-breach-\(breach.id)",
                                title: "Account used past its floor",
                                body: "\(breach.accountKey.rawValue) continued using its " +
                                    "\(breach.window.kind.rawValue) window after reaching " +
                                    "\(breach.floorPercent)% remaining.")
                        }
                    })
            } catch {
                CodexBarLog.logger(LogCategories.notifications).error("Floor alarm state is unavailable")
            }
        }
    }
}

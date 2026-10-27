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
            let usage = account.snapshot.map { CodexExtraUsageCost.attaching(to: $0, credits: account.credits) }
            return AccountObservationMapper.map(
                provider: .codex,
                identity: identity,
                snapshot: usage,
                error: account.error)
        }
        if self.settings.codexActiveSource == .liveSystem,
           self.lastCodexUsagePublicationGuard?.source == .liveSystem,
           !observations.contains(where: { $0.ref.source == .codexSystem }),
           let usage = self.snapshot(for: .codex)
        {
            if let observation = AccountObservationMapper.map(
                provider: .codex,
                snapshot: CodexExtraUsageCost.attaching(to: usage, credits: self.credits))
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
                let config = try AgentBarConfigFile(url: configURL).load().config
                let homes = AgentBarHomes(
                    baseEnvironment: ProcessInfo.processInfo.environment,
                    userHome: FileManager.default.homeDirectoryForCurrentUser)
                let store = FileFloorLatchStore(fileURL: paths.latches)
                let now = Date()
                let updated = await FloorBreachMonitor.refreshLatches(
                    observations: observationsToCheck, config: config, store: store, now: now)
                if !updated.persisted {
                    CodexBarLog.logger(LogCategories.notifications).error("Floor cooldown could not be saved")
                }
                let monitor = FloorBreachMonitor(
                    paths: paths,
                    homes: homes,
                    audit: JSONLSwitchAuditLog(fileURL: paths.audit),
                    actor: .init(kind: .user),
                    surface: .menu,
                    notify: { breach in await MainActor.run { AppNotifications.shared.postFloorBreach(breach) } })
                _ = try await monitor.check(
                    snapshots: FloorUsageSnapshot.from(observations: observationsToCheck, mappings: config.accounts),
                    config: config,
                    latches: updated.latches,
                    now: now)
            } catch {
                CodexBarLog.logger(LogCategories.notifications).error("Floor alarm state is unavailable")
            }
        }
    }
}

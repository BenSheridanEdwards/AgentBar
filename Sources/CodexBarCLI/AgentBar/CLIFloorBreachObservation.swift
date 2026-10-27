import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

extension CodexBarCLI {
    /// Serve consumes the results it already fetched. No extra provider or credential discovery.
    static func observeFloorUsage(observations: [AccountUsageObservation], config: CodexBarConfig) async {
        guard !TestProcessSafety.isRunning, !observations.isEmpty else { return }
        do {
            let paths = try AgentBarStatePaths.production()
            let kit = try AgentBarConfigLoader.decode(config.encodedData()).config
            let homes = AgentBarHomes(
                baseEnvironment: ProcessInfo.processInfo.environment,
                userHome: FileManager.default.homeDirectoryForCurrentUser)
            let store = FileFloorLatchStore(fileURL: paths.latches)
            let now = Date()
            let updated = await FloorBreachMonitor.refreshLatches(
                observations: observations, config: kit, store: store, now: now)
            if !updated.persisted { self.writeStderr("Agent Bar warning: floor-cooldown-not-persisted\n") }
            let monitor = FloorBreachMonitor(
                paths: paths,
                homes: homes,
                audit: JSONLSwitchAuditLog(fileURL: paths.audit),
                surface: .http,
                notify: { FloorBreachNotificationRelay.post($0) })
            _ = try await monitor.check(
                snapshots: FloorUsageSnapshot.from(observations: observations, mappings: kit.accounts),
                config: kit,
                latches: updated.latches,
                now: now)
        } catch {
            self.writeStderr("Agent Bar warning: floor-alarm-unavailable\n")
        }
    }
}

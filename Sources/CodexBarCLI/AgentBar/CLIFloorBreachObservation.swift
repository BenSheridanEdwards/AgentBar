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
            let latches = await AccountPolicyEngine(policy: kit.accountPolicy).updatedLatches(
                previous: store.load(),
                accounts: AccountInventoryBuilder.build(mappings: kit.accounts, observations: observations),
                now: now)
            await store.save(latches)
            let monitor = FloorBreachMonitor(
                paths: paths,
                homes: homes,
                audit: JSONLSwitchAuditLog(fileURL: paths.audit),
                notify: { FloorBreachNotificationRelay.post($0) })
            _ = try await monitor.check(
                snapshots: FloorUsageSnapshot.from(observations: observations, mappings: kit.accounts),
                config: kit,
                latches: latches,
                now: now)
        } catch {
            self.writeStderr("Agent Bar warning: floor-alarm-unavailable\n")
        }
    }
}

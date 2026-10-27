import AgentBarKit
import CodexBarCore
import Foundation

/// The headless CLI/serve process forwards alarms to the app's existing notification path.
public enum FloorBreachNotificationRelay {
    public static let name = Notification.Name("ai.agentbar.floor-breach")

    /// The distributed relay is local and unauthenticated; reject delayed and future-dated payloads.
    public static func isRecent(_ breach: FloorBreach, now: Date) -> Bool {
        (0...60).contains(now.timeIntervalSince(breach.time))
    }

    public static func post(_ breach: FloorBreach) {
        guard !TestProcessSafety.isRunning,
              let data = try? AgentBarJSON.encoder().encode(breach),
              let json = String(data: data, encoding: .utf8) else { return }
        #if os(macOS)
        DistributedNotificationCenter.default().postNotificationName(
            self.name,
            object: json,
            userInfo: nil,
            deliverImmediately: true)
        #endif
    }
}

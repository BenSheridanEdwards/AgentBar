import AgentBarKit
import Foundation

public enum FloorBreachNotifier {
    public static func check(
        accounts: [AccountUsageView],
        policy: AccountPolicy,
        now: Date,
        store: FileFloorBreachStore,
        post: @Sendable (FloorBreach) async -> Void) async throws
    {
        _ = try await store.mutate {
            FloorBreachDetector.update(state: $0, accounts: accounts, policy: policy, now: now)
        }
        for breach in try await store.claimUnnotified(now: now) {
            await post(breach)
        }
    }
}

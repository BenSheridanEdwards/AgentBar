import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AgentBarMappedAccountRefreshTests {
    @Test
    func `late mapped results and errors update open menu readiness without a primary refresh`() {
        AgentBarReviewFixesTests().withStore { store in
            enableTestProviders([.grok, .opencodego], settings: store.settings)
            withStatusItemControllerForTesting(
                store: store,
                settings: store.settings,
                fetcher: UsageFetcher(environment: [:]),
                account: AccountInfo(email: nil, plan: nil))
            { controller in
                let initial = controller.menuAdjunctReadinessSignature()
                #expect(controller.menuAdjunctReadinessSignature() == initial)
                let id = UUID().uuidString
                func managed(error: String?) -> ProviderAccountUsageSnapshot {
                    .init(
                        id: .init(source: "grok-managed", opaqueID: id),
                        provider: .grok,
                        displayLabel: "Mapped",
                        isActive: false,
                        snapshot: nil,
                        error: error,
                        sourceLabel: "fixture")
                }
                store.grokManagedAccountSnapshots[id] = managed(error: "First failure")
                let failed = controller.menuAdjunctReadinessSignature()
                #expect(failed != initial)
                store.grokManagedAccountSnapshots[id] = managed(error: "Changed failure")
                let changed = controller.menuAdjunctReadinessSignature()
                #expect(changed != failed)
                store.mappedAmbientAccountSnapshots[.opencodego] = .init(
                    snapshot: AgentBarAccountMenuTests().usage(percent: 23),
                    error: nil,
                    sourceLabel: "fixture",
                    configRevision: store.settings.providerConfigRevision(for: .opencodego))
                let ambient = controller.menuAdjunctReadinessSignature()
                #expect(ambient != changed)
                #expect(controller.menuAdjunctReadinessSignature() == ambient)
                store.mappedAmbientAccountSnapshots.removeAll()
                let removedAmbient = controller.menuAdjunctReadinessSignature()
                #expect(removedAmbient != ambient)
                store.grokManagedAccountSnapshots.removeAll()
                #expect(controller.menuAdjunctReadinessSignature() != removedAmbient)
            }
        }
    }
}

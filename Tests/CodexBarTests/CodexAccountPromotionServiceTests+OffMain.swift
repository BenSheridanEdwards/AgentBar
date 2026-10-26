import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension CodexAccountPromotionServiceTests {
    @Test
    func `promotion credential reads preservation and publication run off the main thread`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "codex-promotion-off-main")
        defer { fixture.tearDown() }
        let target = try fixture.createManagedAccount(persistedEmail: "target@example.com", authAccountID: "target")
        try fixture.persistAccounts([target])
        _ = try fixture.writeLiveOAuthAuthFile(email: "owner@example.com", accountID: "owner")
        let snapshot = fixture.settings.codexAccountReconciliationSnapshot
        let store = RecordingManagedCodexAccountStore(base: fixture.fileStore) { _ in
            #expect(!Thread.isMainThread)
        }
        let swapper = RecordingCodexLiveAuthSwapper(onSwap: { _, _ in
            #expect(!Thread.isMainThread)
        })
        let service = CodexAccountPromotionService(
            store: store,
            homeFactory: fixture.homeFactory,
            workspaceResolver: fixture.workspaceResolver,
            snapshotLoader: StaticCodexAccountReconciliationSnapshotLoader(snapshot: snapshot),
            authMaterialReader: OffMainPromotionReader(),
            liveAuthSwapper: swapper,
            activeSourceWriter: fixture.settings,
            accountScopedRefresher: fixture.usageStore,
            baseEnvironment: fixture.baseEnvironment)
        let result = try await service.promoteManagedAccount(id: target.id)
        #expect(result.outcome == .promoted)
        #expect(swapper.swapCallCount == 1)
        #expect(!store.storedSnapshots.isEmpty)
    }
}

private struct OffMainPromotionReader: CodexAuthMaterialReading {
    func readAuthData(homeURL: URL) throws -> Data? {
        #expect(!Thread.isMainThread)
        return try DefaultCodexAuthMaterialReader().readAuthData(homeURL: homeURL)
    }
}

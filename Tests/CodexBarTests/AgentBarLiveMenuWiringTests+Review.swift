import AgentBarBridge
import AgentBarKit
import AppKit
import CodexBarCore
import Foundation
import SQLite3
import Testing
@testable import CodexBar

extension AgentBarLiveMenuWiringTests {
    @Test
    func `busy Go detection offers retry without a repair warning`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "go-detection-busy")
        defer { fixture.tearDown() }
        let context = self.reviewContext(fixture, log: InMemorySwitchAuditLog())
        let directory = context.homes.openCodeDataHome()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        #expect(sqlite3_open(directory.appendingPathComponent("opencode.db").path, &connection) == SQLITE_OK)
        let database = try #require(connection)
        defer { sqlite3_close(database) }
        #expect(sqlite3_exec(database, "CREATE TABLE fixture (value TEXT)", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(database, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
        defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
        let detection = AppLiveAccountDetection(context: context)
        await detection.refresh(goAccounts: [])
        #expect(detection.goError?.contains("busy") == true)
        #expect(detection.goError?.contains("Repair") == false)
    }

    @Test
    func `partial Go mappings keep unmapped saved accounts selectable`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "partial-go-mappings")
        defer { fixture.tearDown() }
        let mapped = self.reviewAccount("Mapped")
        let unmapped = self.reviewAccount("Unmapped")
        try self.configureReviewAccounts([mapped, unmapped], mapped: [mapped], fixture: fixture)
        let controller = self.reviewController(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        let context = self.reviewContext(fixture, log: InMemorySwitchAuditLog())
        controller.liveAccountDetection = .init(context: context)
        try self.writeReviewGo(mapped, context: context)
        await controller.liveAccountDetection.refresh(goAccounts: [mapped, unmapped])
        let model = try controller.liveAccountMenuModel(for: .opencodego)
        #expect(model.options.map(\.id).contains(unmapped.id.uuidString.lowercased()))
        try await model.select(id: unmapped.id.uuidString.lowercased())
        #expect(try context.go.isLive(account: unmapped))
        #expect(fixture.settings.effectiveSelectedTokenAccount(for: .opencodego)?.id == unmapped.id)
    }

    @Test
    func `Go audit resolves external login after cached menu detection`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "go-audit-current-owner")
        defer { fixture.tearDown() }
        let cached = self.reviewAccount("Cached")
        let target = self.reviewAccount("Target")
        let external = self.reviewAccount("External")
        let accounts = [cached, target, external]
        try self.configureReviewAccounts(accounts, mapped: accounts, fixture: fixture)
        let log = InMemorySwitchAuditLog()
        let context = self.reviewContext(fixture, log: log)
        try self.writeReviewGo(cached, context: context)
        let controller = self.reviewController(fixture)
        defer { controller.releaseStatusItemsForTesting() }
        controller.liveAccountDetection = .init(context: context)
        await controller.liveAccountDetection.refresh(goAccounts: accounts)
        let model = try controller.liveAccountMenuModel(for: .opencodego)
        try self.writeReviewGo(external, context: context)
        try await model.select(id: target.id.uuidString.lowercased())
        let record = try #require(await log.records.last)
        #expect(record.from?.rawValue == external.id.uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        #expect(try context.go.isLive(account: target))
    }

    @Test
    func `overlapping detection refresh waits for the latest requested accounts`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "go-detection-overlap")
        defer { fixture.tearDown() }
        let account = self.reviewAccount("Latest")
        let context = self.reviewContext(fixture, log: InMemorySwitchAuditLog())
        try self.writeReviewGo(account, context: context)
        let detection = AppLiveAccountDetection(context: context)
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let requested = AsyncStream<Void>.makeStream()
        let pause: @Sendable () async -> Void = {
            entered.continuation.yield(())
            for await _ in release.stream {
                break
            }
        }
        await AppLiveAccountDetection.$beforeSnapshotForTesting.withValue(pause) {
            let initial = Task { await detection.refresh(goAccounts: []) }
            var entering = entered.stream.makeAsyncIterator()
            _ = await entering.next()
            let latest = Task { @MainActor in
                requested.continuation.yield(())
                await detection.refresh(goAccounts: [account])
            }
            var requesting = requested.stream.makeAsyncIterator()
            _ = await requesting.next()
            release.continuation.yield(())
            release.continuation.finish()
            await initial.value
            await latest.value
        }
        #expect(detection.liveGoIDs == [account.id.uuidString.lowercased()])
        #expect(!detection.isRefreshing)
    }

    @Test
    func `audit reloads account annotations for each explicit switch`() async throws {
        let fixture = try CodexAccountPromotionTestContainer(suiteName: "audit-mapping-reload")
        defer { fixture.tearDown() }
        let account = self.reviewAccount("Account")
        let configuration = fixture.rootURL.appendingPathComponent("audit-config.json")
        let log = InMemorySwitchAuditLog()
        let audit = AppAccountSwitchAudit(log: log, configurationURL: configuration)
        for key in ["before", "after"] {
            let data = try JSONSerialization.data(withJSONObject: ["accounts": [[
                "accountKey": key,
                "provider": "opencodego",
                "label": "Account",
                "source": ["kind": "token-account", "id": account.id.uuidString],
            ]]])
            try data.write(to: configuration)
            #expect(await audit.record(provider: .opencodego, targetID: account.id.uuidString, succeeded: true))
            #expect(await log.records.last?.to?.rawValue == key)
        }
    }

    private func reviewAccount(_ label: String) -> ProviderTokenAccount {
        .init(id: UUID(), label: label, token: "go_" + label.lowercased(), addedAt: 0, lastUsed: nil)
    }

    private func configureReviewAccounts(
        _ accounts: [ProviderTokenAccount],
        mapped: [ProviderTokenAccount],
        fixture: CodexAccountPromotionTestContainer) throws
    {
        fixture.settings.updateProviderConfig(provider: .opencodego) {
            $0.tokenAccounts = .init(version: 1, accounts: accounts, activeIndex: 0)
        }
        let mappings: [[String: Any]] = mapped.map {
            [
                "accountKey": $0.label.lowercased(),
                "provider": "opencodego",
                "label": $0.label,
                "source": ["kind": "token-account", "id": $0.id.uuidString],
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: mappings)
        fixture.settings.updateConfig(reason: "fixture", affectsBackgroundWork: false) {
            $0.setOpaqueSection("accounts", data: data)
        }
        fixture.settings.agentBarAccountLabels = .load(config: fixture.settings.configSnapshot)
    }

    private func reviewContext(
        _ fixture: CodexAccountPromotionTestContainer,
        log: InMemorySwitchAuditLog) -> AppLiveAccountContext
    {
        .init(
            paths: .init(root: fixture.rootURL),
            homes: .init(baseEnvironment: [:], userHome: fixture.rootURL),
            audit: .init(log: log))
    }

    private func writeReviewGo(_ account: ProviderTokenAccount, context: AppLiveAccountContext) throws {
        let auth = context.homes.openCodeDataHome().appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: auth.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["opencode-go": ["type": "api", "key": account.token]])
        try data.write(to: auth)
    }

    private func reviewController(_ fixture: CodexAccountPromotionTestContainer) -> StatusItemController {
        fixture.settings.refreshFrequency = .manual
        fixture.settings.statusChecksEnabled = false
        fixture.settings.mergeIcons = false
        enableTestProviders([.codex, .opencodego], settings: fixture.settings)
        _ = fixture.settings.codexVisibleAccountProjection
        return StatusItemController(
            store: fixture.usageStore,
            settings: fixture.settings,
            account: .init(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            codexAccountPromotionCoordinator: .init(
                service: fixture.makeService(),
                audit: .init(log: InMemorySwitchAuditLog())),
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI

struct FloorBreachNotificationTests {
    @Test @MainActor func `app snapshot readings match CLI accounts`() async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        let window = RateWindow(usedPercent: 86, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)
        let snapshot = UsageSnapshot(primary: nil, secondary: window, updatedAt: world.now, dataConfidence: .exact)
        let codex = CodexVisibleAccount(
            id: "live",
            email: "fixture@example.test",
            storedAccountID: nil,
            selectionSource: .liveSystem,
            isActive: true,
            isLive: true,
            canReauthenticate: false,
            canRemove: false)
        let rows = [UsageProvider.codex, .claude].map { provider in
            ProviderAccountUsageSnapshot(
                id: .init(
                    source: provider == .codex ? "codex" : "claude-swap",
                    opaqueID: provider == .codex ? "live" : "2"),
                provider: provider,
                displayLabel: "",
                isActive: true,
                snapshot: snapshot,
                error: nil,
                sourceLabel: nil)
        }
        let app = UsageStore.floorBreachObservations(codex: [.init(
            account: codex, snapshot: snapshot, error: nil, sourceLabel: nil)], claude: [rows[1]])
        let source = CLIAgentBarUsageSource(
            config: .init(providers: [
                .init(id: .codex, enabled: true), .init(id: .claude, enabled: true),
            ]),
            paths: .init(root: world.root),
            homes: .init(baseEnvironment: ["HOME": world.root.path], userHome: world.root),
            configURL: world.root.appendingPathComponent("config.json"),
            cached: false,
            collectLive: { provider in rows.filter { $0.provider == provider } })
        let cli = try await source.observations()
        let mappings = rows.enumerated().map { index, row in
            AccountMapping(
                accountKey: AccountKey(rawValue: index == 0 ? "codex-1" : "claude-2")!,
                provider: index == 0 ? .codex : .claude,
                label: "Fixture",
                source: .init(
                    kind: index == 0 ? .codexSystem : .claudeSwap,
                    id: row.id.opaqueID))
        }
        let views = AccountInventoryBuilder.build(mappings: mappings, observations: app)
        let expected = AccountInventoryBuilder.build(mappings: mappings, observations: cli)
        #expect(views.map { $0.accountKey?.rawValue } == ["codex-1", "claude-2"])
        #expect(views.map { $0.window(.weekly)?.remainingPercent } == [14, 14])
        #expect(views.map(\.accountKey) == expected.map(\.accountKey))
        #expect(views.map(\.measuredAt) == expected.map(\.measuredAt))
        #expect(views.map { $0.window(.weekly) } == expected.map { $0.window(.weekly) })
    }

    @Test func `the replay posts exactly one notification for one breach`() async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        for (index, used) in [84.0, 86, 90, 95, 98].enumerated() {
            try await world.pass(used, at: Double(index * 60))
        }
        try await world.pass(98, at: 240)
        let posted = await world.posts.values
        #expect(posted.count == 1)
        #expect(posted.first?.contains("claude-2") == true)
        #expect(posted.first?.contains("weekly") == true)
        #expect(posted.first?.contains("15%") == true)
        #expect(posted.first?.contains("15.0%") == false)
    }

    @Test func `a floor-check run between passes does not claim the breach`() async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        for (index, used) in [84.0, 86, 90].enumerated() {
            let views = world.views(used, at: Double(index * 60))
            _ = try await world.store.mutate {
                FloorBreachDetector.update(state: $0, accounts: views, policy: world.policy, now: world.now)
            }
        }
        #expect(try await world.store.load().breaches.first?.notifiedAt == nil)
        try await world.pass(90, at: 120)
        #expect(await world.posts.values.count == 1)
    }

    @Test func `a window reset then a new breach posts once more`() async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        try await world.pass(86, at: 0)
        try await world.pass(90, at: 60)
        try await world.pass(86, at: 120, resetOffset: 604_800)
        try await world.pass(90, at: 180, resetOffset: 604_800)
        #expect(await world.posts.values.count == 2)
    }

    @Test(arguments: ["corrupt", #"{"schemaVersion":2,"baselines":{},"breaches":[]}"#])
    func `a corrupt breach file posts nothing and stays byte-identical`(contents: String) async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        let bytes = Data(contents.utf8)
        try bytes.write(to: world.file)
        do { try await world.pass(95, at: 0); Issue.record("Expected invalid state to throw") } catch {}
        #expect(try Data(contentsOf: world.file) == bytes)
        #expect(await world.posts.values.isEmpty)
    }

    @Test(arguments: ["stale", "unknown", "estimated", "grok"])
    func `stale unknown estimated and Grok views never post`(variant: String) async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        try await world.pass(86, at: 0, variant: variant)
        try await world.pass(95, at: 60, variant: variant)
        #expect(await world.posts.values.isEmpty)
    }
}

private actor FloorPosts {
    var values: [String] = []
    func append(_ breach: FloorBreach) {
        self.values.append(FloorBreachNotifier.body(for: breach))
    }
}

private struct AgentBarTempWorld: Sendable {
    let root: URL
    let posts = FloorPosts()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = AccountPolicy(switchFloorPercent: 15)
    var file: URL {
        self.root.appendingPathComponent("breaches.json")
    }

    var store: FileFloorBreachStore {
        .init(fileURL: self.file)
    }

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
    func views(_ used: Double, at: Double, resetOffset: Double = 0, variant: String = "") -> [AccountUsageView] {
        let provider: AccountProvider = variant == "grok" ? .grok : .claude
        let mapping = AccountMapping(
            accountKey: AccountKey(rawValue: "claude-2")!,
            provider: provider,
            label: "Claude 2",
            source: AccountSourceRef(kind: .claudeSwap, id: "2"))
        return AccountInventoryBuilder.build(mappings: [mapping], observations: [AccountUsageObservation(
            ref: mapping.ref,
            windows: [WindowSample(
                kind: .weekly,
                usedPercent: variant == "unknown" ? nil : used,
                resetsAt: self.now.addingTimeInterval(86400 + resetOffset),
                windowMinutes: 10080)],
            dataConfidence: variant == "estimated" ? .estimated : .exact,
            measuredAt: self.now.addingTimeInterval(at - (variant == "stale" ? 1000 : 300)))])
    }

    func pass(_ used: Double, at: Double, resetOffset: Double = 0, variant: String = "") async throws {
        try await FloorBreachNotifier.check(
            accounts: self.views(used, at: at, resetOffset: resetOffset, variant: variant),
            policy: self.policy,
            now: self.now,
            store: self.store,
            post: { await self.posts.append($0) })
    }
}

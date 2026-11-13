import AgentBarBridge
import AgentBarKit
import Foundation
import Testing

struct FloorBreachNotificationTests {
    @Test func `the replay posts exactly one notification for one breach`() async throws {
        let world = try AgentBarTempWorld(); defer { world.remove() }
        for (index, used) in [84.0, 86, 90, 95, 98].enumerated() {
            try await world.pass(used, at: Double(index * 60))
        }
        try await world.pass(98, at: 240)
        let posted = await world.posts.values
        #expect(posted.count == 1)
        #expect(posted.first?.contains("claude-2 weekly") == true)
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
        self.values.append("\(breach.accountKey.rawValue) \(breach.window.kind.rawValue)")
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

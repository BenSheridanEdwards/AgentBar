import AgentBarBridge
import AgentBarKit
import Foundation
import Testing

struct CreditsPersistenceTests {
    @Test
    func `independent writers preserve each accounts balance and cooldown`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("latches.json")
        let first = try Self.service(key: "codex-1", balance: 100, at: Self.now, url: url)
        let second = try Self.service(key: "codex-2", balance: 200, at: Self.now, url: url)
        // Both processes initialize before either records the next balance.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { _ = try await first.usage() }
            group.addTask { _ = try await second.usage() }
            try await group.waitForAll()
        }
        let next = Self.now.addingTimeInterval(1)
        let firstDrop = try Self.service(key: "codex-1", balance: 90, at: next, url: url)
        let secondDrop = try Self.service(key: "codex-2", balance: 190, at: next, url: url)
        let a = try #require(try await firstDrop.usage().accounts.first)
        let b = try #require(try await secondDrop.usage().accounts.first)
        #expect(a.reason?.rawValue == "credits")
        #expect(b.reason?.rawValue == "credits")
        let restored = await FileFloorLatchStore(fileURL: url).load()
        #expect(Set(restored.keys.map(\.rawValue)) == ["codex-1", "codex-2"])
        let later = Self.now.addingTimeInterval(2)
        let third = try Self.service(key: "codex-1", balance: 90, at: later, url: url)
        #expect(try await third.usage().accounts.first?.reason?.rawValue == "credits")
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func service(key: String, balance: Double, at now: Date, url: URL) throws -> AgentBarService {
        let mapping = AccountMapping(
            accountKey: AccountKey(rawValue: key)!,
            provider: .codex,
            label: key,
            source: AccountSourceRef(kind: .codexManaged, id: key))
        let config = AgentBarConfig(accounts: [mapping])
        let base = AccountUsageObservation(
            ref: mapping.ref,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [WindowSample(
                kind: .session,
                usedPercent: 20,
                resetsAt: Self.now.addingTimeInterval(3600),
                windowMinutes: 300)],
            dataConfidence: .exact,
            measuredAt: now)
        var json = try #require(JSONSerialization.jsonObject(with: AgentBarJSON.encoder().encode(base))
            as? [String: Any])
        json["credits"] = ["balance": balance]
        let observation = try AgentBarJSON.decoder().decode(
            AccountUsageObservation.self, from: JSONSerialization.data(withJSONObject: json))
        let clock = CreditClock(date: now)
        return AgentBarService(config: config, dependencies: AgentBarServiceDependencies(
            usage: CreditUsage(rows: [observation]),
            registry: InMemoryAgentRegistryStore(machine: config.machine.id, policy: AgentsPolicy(), clock: clock),
            clock: clock,
            latchStore: FileFloorLatchStore(fileURL: url)))
    }
}

private struct CreditClock: AgentBarClock {
    let date: Date
    func now() -> Date { self.date }
}

private struct CreditUsage: UsageSource {
    let rows: [AccountUsageObservation]
    func observations() async throws -> [AccountUsageObservation] { self.rows }
}

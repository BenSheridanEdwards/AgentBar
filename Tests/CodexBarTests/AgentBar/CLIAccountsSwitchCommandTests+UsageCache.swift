import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

extension CLIAccountsSwitchCommandTests {
    struct UsageCacheTests {
        @Test
        func `runtimes share observations for unchanged configuration`() async throws {
            let fixture = try RuntimeUsageCacheFixture()
            defer { fixture.remove() }
            let cache = UsageObservationCache(ttl: 60, clock: fixture.clock)
            let first = try fixture.runtime(cache: cache)
            let firstAccounts = try await first.service.accounts()
            await fixture.usage.setActive(true)
            let second = try fixture.runtime(cache: cache)
            let secondAccounts = try await second.service.accounts()

            #expect(secondAccounts == firstAccounts)
            #expect(firstAccounts.accounts.first?.isActive == false)
            #expect(await fixture.usage.calls == 1)
        }

        @Test
        func `a configuration edit fetches new observations within the cache lifetime`() async throws {
            let fixture = try RuntimeUsageCacheFixture()
            defer { fixture.remove() }
            let cache = UsageObservationCache(ttl: 60, clock: fixture.clock)
            let first = try fixture.runtime(cache: cache)
            #expect(try await first.service.accounts().accounts.first?.isActive == false)
            await fixture.usage.setActive(true)
            var config = try CodexBarConfig.decode(from: Data(contentsOf: fixture.configURL))
            config.shareUsageWithCLI = true
            try config.encodedData(pretty: false).write(to: fixture.configURL)
            let second = try fixture.runtime(cache: cache)

            #expect(try await second.service.accounts().accounts.first?.isActive == true)
            #expect(await fixture.usage.calls == 2)
        }

        @Test
        func `runtimes without a cache fetch observations for every request`() async throws {
            let fixture = try RuntimeUsageCacheFixture()
            defer { fixture.remove() }
            let first = try fixture.runtime()
            #expect(try await first.service.accounts().accounts.first?.isActive == false)
            await fixture.usage.setActive(true)
            let second = try fixture.runtime()

            #expect(try await second.service.accounts().accounts.first?.isActive == true)
            #expect(try await second.service.accounts().accounts.first?.isActive == true)
            #expect(await fixture.usage.calls == 3)
        }
    }
}

private struct RuntimeUsageCacheFixture {
    let root: URL
    let configURL: URL
    let clock = RuntimeUsageCacheClock()
    let usage = RuntimeCachedUsage()

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.configURL = self.root.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        try Data(#"{"version":1,"providers":[],"machine":{"id":"fixture-mac"}}"#.utf8)
            .write(to: self.configURL)
    }

    func runtime(cache: UsageObservationCache? = nil) throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: AgentBarStatePaths(root: self.root.appendingPathComponent("state", isDirectory: true)),
            homes: AgentBarHomes(baseEnvironment: [
                "HOME": self.root.path,
                "CODEX_HOME": self.root.appendingPathComponent("codex-home").path,
                "GROK_HOME": self.root.appendingPathComponent("grok-home").path,
                "CLAUDE_CONFIG_DIR": self.root.appendingPathComponent("claude-home").path,
                "PATH": self.root.appendingPathComponent("bin").path,
            ], userHome: self.root),
            configURL: self.configURL,
            usage: self.usage,
            usageCache: cache,
            clock: self.clock,
            registry: InMemoryAgentRegistryStore(
                machine: MachineID(rawValue: "fixture-mac")!, policy: AgentsPolicy(), clock: self.clock),
            inUse: NoInUseProcesses())
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

private struct RuntimeUsageCacheClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_792_842_000) }
}

private actor RuntimeCachedUsage: UsageSource {
    private var active = false
    private(set) var calls = 0

    func setActive(_ value: Bool) { self.active = value }

    func observations() async throws -> [AccountUsageObservation] {
        self.calls += 1
        return [AccountUsageObservation(
            ref: AccountRef(provider: .codex, source: .codexSystem, opaqueID: "live"),
            isActive: self.active,
            credentialState: .ok)]
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// The CLI composition root. Tests supply all paths and a fixture usage source.
struct AgentBarCLIRuntime: Sendable {
    let service: AgentBarService
    let configFile: AgentBarConfigFile

    static func make(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        configURL: URL,
        cached: Bool = false,
        usage: (any UsageSource)? = nil,
        clock: any AgentBarClock = SystemClock(),
        registry: (any AgentRegistryStoring)? = nil) throws -> Self
    {
        let file = AgentBarConfigFile(url: configURL)
        let loaded = try file.load()
        let source: any UsageSource
        if let usage {
            source = usage
        } else {
            let config = try CodexBarConfigStore(fileURL: configURL).load() ?? .init(providers: [])
            source = CLIAgentBarUsageSource(
                config: config, paths: paths, homes: homes, configURL: configURL, cached: cached)
        }
        let dependencies = AgentBarServiceDependencies(
            usage: source,
            registry: registry ?? InMemoryAgentRegistryStore(
                machine: loaded.config.machine.id, policy: loaded.config.accountPolicy.agents, clock: clock),
            clock: clock,
            leases: FileLeaseStore(fileURL: paths.leases, clock: clock),
            latchStore: FileFloorLatchStore(fileURL: paths.latches))
        return Self(
            service: AgentBarService(config: loaded.config, issues: loaded.issues, dependencies: dependencies),
            configFile: file)
    }

    static func production(cached: Bool) throws -> Self {
        // This guard runs before even resolving the user's home or config in a test process.
        let paths = try AgentBarStatePaths.production()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        return try self.make(
            paths: paths,
            homes: AgentBarHomes(baseEnvironment: environment, userHome: home),
            configURL: CodexBarConfigStore.defaultURL(home: home, environment: environment),
            cached: cached)
    }
}

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation

/// The CLI composition root. Tests supply all paths and a fixture usage source.
struct AgentBarCLIRuntime: Sendable {
    let service: AgentBarService
    let configFile: AgentBarConfigFile
    let config: AgentBarConfig
    let leases: any LeaseStoring
    let clock: any AgentBarClock
    let audit: any SwitchAuditing
    let locks: any SwitchLocking

    static func make(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        configURL: URL,
        cached: Bool = false,
        usage: (any UsageSource)? = nil,
        clock: any AgentBarClock = SystemClock(),
        registry: (any AgentRegistryStoring)? = nil,
        inUse: (any InUseSource)? = nil,
        callerPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> Self
    {
        let file = AgentBarConfigFile(url: configURL)
        let loaded = try file.load()
        let config = try CodexBarConfigStore(fileURL: configURL).load() ?? .init(providers: [])
        let source: any UsageSource = if let usage {
            usage
        } else {
            CLIAgentBarUsageSource(
                config: config, paths: paths, homes: homes, configURL: configURL, cached: cached)
        }
        let registry = registry ?? InMemoryAgentRegistryStore(
            machine: loaded.config.machine.id, policy: loaded.config.accountPolicy.agents, clock: clock)
        let adapters = AgentBarCLISwitchAdapters(paths: paths, homes: homes, config: config)
        let leases = FileLeaseStore(fileURL: paths.leases, clock: clock)
        let audit = JSONLSwitchAuditLog(
            fileURL: paths.audit,
            maxBytes: loaded.config.accountPolicy.audit.maxBytes,
            keepFiles: loaded.config.accountPolicy.audit.keepFiles)
        let locks = FileSwitchLock(fileURL: paths.switchLock)
        let machine = loaded.config.machine.id
        let processes = inUse ?? ProcessInUseSource(
            environment: homes.baseEnvironment,
            callerPID: callerPID,
            registeredPIDs: {
                let records = await (try? registry.list(includeStale: false)) ?? []
                return Set(records.filter { $0.machine == machine }.compactMap(\.pid))
            })
        let dependencies = AgentBarServiceDependencies(
            usage: source,
            registry: registry,
            switcher: adapters,
            clock: clock,
            capabilities: adapters.capabilities,
            locks: locks,
            leases: leases,
            audit: audit,
            latchStore: FileFloorLatchStore(fileURL: paths.latches),
            postChecks: FilePostCheckStore(fileURL: paths.postChecks),
            liveAccounts: adapters,
            inUse: processes)
        return Self(
            service: AgentBarService(config: loaded.config, issues: loaded.issues, dependencies: dependencies),
            configFile: file,
            config: loaded.config,
            leases: leases,
            clock: clock,
            audit: audit,
            locks: locks)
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

import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
#if canImport(os)
import os
#endif

/// The CLI composition root. Tests supply all paths and a fixture usage source.
struct AgentBarCLIRuntime: Sendable {
    let service: AgentBarService
    let switchAdapters: AgentBarCLISwitchAdapters
    let configFile: AgentBarConfigFile
    let config: AgentBarConfig
    let registry: any AgentRegistryStoring
    let leases: any LeaseStoring
    let clock: any AgentBarClock
    let audit: any SwitchAuditing
    let locks: any SwitchLocking

    /// A shared usage cache belongs to one set of paths/homes and one cached/live source mode.
    static func make(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        configURL: URL,
        cached: Bool = false,
        probeClaudeTokens: Bool = false,
        usage: (any UsageSource)? = nil,
        usageCache: UsageObservationCache? = nil,
        clock: any AgentBarClock = SystemClock(),
        registry: (any AgentRegistryStoring)? = nil,
        inUse: (any InUseSource)? = nil,
        callerPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> Self
    {
        let file = AgentBarConfigFile(url: configURL)
        let loaded = try file.load()
        let config = try CodexBarConfigStore(fileURL: configURL).load() ?? .init(providers: [])
        let base: any UsageSource = if let usage {
            usage
        } else {
            CLIAgentBarUsageSource(
                config: config,
                paths: paths,
                homes: homes,
                configURL: configURL,
                cached: cached,
                probeClaudeTokens: probeClaudeTokens,
                now: { clock.now() })
        }
        let source: any UsageSource = if let usageCache {
            try CachedUsageSource(cache: usageCache, key: config.encodedData(pretty: false), base: base)
        } else {
            base
        }
        let registry = registry ?? FileAgentRegistryStore(
            fileURL: paths.agentRegistry,
            machine: loaded.config.machine.id,
            policy: loaded.config.accountPolicy.agents,
            clock: clock,
            onRecovery: self.reportRegistryRecovery)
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
                await self.registeredPIDs(in: registry, machine: machine)
            })
        var dependencies = AgentBarServiceDependencies(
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
        dependencies.floorBreachRecorder = { accounts, policy, now in
            do {
                _ = try await FileFloorBreachStore(fileURL: paths.floorBreaches).mutate {
                    FloorBreachDetector.update(state: $0, accounts: accounts, policy: policy, now: now)
                }
            } catch {
                // Detection is best effort; floor-check reports unavailable state explicitly.
            }
        }
        return Self(
            service: AgentBarService(config: loaded.config, issues: loaded.issues, dependencies: dependencies),
            switchAdapters: adapters,
            configFile: file,
            config: loaded.config,
            registry: registry,
            leases: leases,
            clock: clock,
            audit: audit,
            locks: locks)
    }

    static func registeredPIDs(in registry: any AgentRegistryStoring, machine: MachineID) async -> Set<Int32> {
        let records = await (try? registry.list(includeStale: false)) ?? []
        return Set(records.filter { $0.machine == machine }.compactMap(\.pid))
    }

    private static func reportRegistryRecovery(_ recovery: RegistryRecovery) async {
        #if canImport(os)
        // The CLI logger also targets stderr; use the system log to keep the user warning to one line.
        os.Logger(subsystem: ProductIdentity.logSubsystem, category: "agentbar-agents")
            .warning("agent-registry-recovered")
        #endif
        CodexBarCLI.writeStderr(
            "Agent Bar warning: registry-recovered (\(recovery.droppedRecords) unreadable agent record(s) "
                + "quarantined; affected agents must re-register)\n")
    }

    static func production(cached: Bool) throws -> Self {
        try self.production(cached: cached, probeClaudeTokens: false)
    }

    static func production(cached: Bool, probeClaudeTokens: Bool) throws -> Self {
        // This guard runs before even resolving the user's home or config in a test process.
        let paths = try AgentBarStatePaths.production()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        return try self.make(
            paths: paths,
            homes: AgentBarHomes(baseEnvironment: environment, userHome: home),
            configURL: CodexBarConfigStore.defaultURL(home: home, environment: environment),
            cached: cached,
            probeClaudeTokens: probeClaudeTokens)
    }
}

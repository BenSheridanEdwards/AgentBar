import AgentBarBridge
import AgentBarKit
import Foundation

/// Builds the same core runtime as CLI commands, with fresh configuration on each request.
struct CLIServeAPIBackend: AgentBarAPIBackend {
    let appVersion: String?
    private let paths: AgentBarStatePaths
    private let homes: AgentBarHomes
    private let configURL: URL
    private let usage: (any UsageSource)?
    private let usageCache: UsageObservationCache
    private let clock: any AgentBarClock
    private let inUse: (any InUseSource)?

    init(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes,
        configURL: URL,
        appVersion: String?,
        refreshInterval: TimeInterval,
        usage: (any UsageSource)? = nil,
        clock: any AgentBarClock = SystemClock(),
        inUse: (any InUseSource)? = nil)
    {
        self.appVersion = appVersion
        self.paths = paths
        self.homes = homes
        self.configURL = configURL
        self.usage = usage
        self.usageCache = UsageObservationCache(
            ttl: refreshInterval,
            clock: clock)
        self.clock = clock
        self.inUse = inUse
    }

    func service(for purpose: APIServicePurpose) async throws -> AgentBarService {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: self.homes,
            configURL: self.configURL,
            usage: self.usage,
            usageCache: purpose == .applySwitch ? nil : self.usageCache,
            clock: self.clock,
            inUse: self.inUse,
            alarmSurface: .http).service
    }
}

/// Health needs only the startup version; other routes require an explicitly composed backend.
struct CLIServeUnavailableAPIBackend: AgentBarAPIBackend {
    let appVersion: String?

    func service(for _: APIServicePurpose) async throws -> AgentBarService {
        throw Unavailable.configuration
    }

    private enum Unavailable: Error {
        case configuration
    }
}

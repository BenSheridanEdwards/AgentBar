import AgentBarKit
import CodexBarCore

/// Counts live provider processes without reading session files or resolving credentials.
public struct ProcessInUseSource: InUseSource {
    public typealias Scan = @Sendable ([String: String]) async -> [AgentProcessRecord]
    public typealias RegisteredPIDs = @Sendable () async -> Set<Int32>

    @ProcessEnvironment private var environment: [String: String]
    private let callerPID: Int32
    private let registeredPIDs: RegisteredPIDs
    private let scan: Scan?

    /// The registry callback must return only live records on this machine, refreshed for every check.
    public init(
        environment: [String: String],
        callerPID: Int32,
        registeredPIDs: @escaping RegisteredPIDs = { [] },
        scan: Scan? = nil)
    {
        self.environment = environment
        self.callerPID = callerPID
        self.registeredPIDs = registeredPIDs
        self.scan = scan
    }

    public func unclaimedProcesses() async -> [AccountProvider: Int] {
        let records: [AgentProcessRecord]
        if let scan = self.scan {
            records = await scan(self.environment)
        } else {
            #if os(macOS)
            records = await LocalAgentSessionScanner().processRecords(environment: self.environment)
            #else
            records = []
            #endif
        }
        let registered = await self.registeredPIDs()
        return Self.unclaimedProcesses(in: records, callerPID: self.callerPID, registeredPIDs: registered)
    }

    /// Uses the complete process snapshot for ancestry, including shell and CLI intermediary processes.
    public static func unclaimedProcesses(
        in records: [AgentProcessRecord],
        callerPID: Int32,
        registeredPIDs: Set<Int32>) -> [AccountProvider: Int]
    {
        let recordsByPID = Dictionary(
            records.filter { $0.pid > 0 }.map { ($0.pid, $0) },
            uniquingKeysWith: { first, _ in first })
        var excluded = registeredPIDs
        var ancestry = Set<Int32>()
        var current = callerPID
        while current > 0, ancestry.insert(current).inserted {
            excluded.insert(current)
            guard let parent = recordsByPID[current]?.ppid else { break }
            current = parent
        }

        var counts: [AccountProvider: Int] = [:]
        // Reuse the scanner's executable checks, including exclusion of the Codex app-server and CLI helpers.
        for process in AgentPSOutputParser.agentProcesses(from: Array(recordsByPID.values)) {
            guard !excluded.contains(process.pid),
                  let rawProvider = AgentPSOutputParser.provider(for: process)?.rawValue,
                  let provider = AccountProvider(rawValue: rawProvider)
            else { continue }
            counts[provider, default: 0] += 1
        }
        return counts
    }
}

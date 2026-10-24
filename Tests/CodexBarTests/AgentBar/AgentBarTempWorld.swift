import AgentBarBridge
import AgentBarKit
import CodexBarCore
import Foundation
@testable import CodexBarCLI

struct ServeAPIWorld: Sendable {
    let root: URL
    let configURL: URL
    let paths: AgentBarStatePaths
    let clock = ServeAPITestClock()
    static let token = String(
        repeating: "r",
        count: 32)
    static let ref = AccountRef(
        provider: .codex,
        source: .codexManaged,
        opaqueID: "00000000-0000-4000-8000-000000000001")

    init() throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.configURL = self.root.appendingPathComponent("config.json")
        self.paths = AgentBarStatePaths(root: self.root.appendingPathComponent("state"))
        try FileManager.default.createDirectory(
            at: self.root,
            withIntermediateDirectories: true)
        try self.writeConfig(label: "fixture.person@example.test at /Users/fixture-user/project")
    }

    func writeConfig(label: String) throws {
        let config = AgentBarConfig(
            machine: MachineConfig(id: MachineID(rawValue: "fixture-mac")!),
            accounts: [AccountMapping(
                accountKey: AccountKey(rawValue: "codex-1")!,
                provider: .codex,
                label: label,
                source: AccountSourceRef(
                    kind: Self.ref.source,
                    id: Self.ref.opaqueID))])
        try AgentBarJSON.encoder().encode(config).write(to: self.configURL)
        try AgentBarConfigFile(url: self.configURL).update {
            $0["version"] = Data("1".utf8)
            $0["providers"] = try JSONEncoder().encode(UsageProvider.allCases.map {
                ProviderConfig(
                    id: $0.instanceID,
                    enabled: false)
            })
        }
    }

    var homes: AgentBarHomes {
        AgentBarHomes(
            baseEnvironment: ["HOME": self.root.path],
            userHome: self.root)
    }

    var usage: ServeAPITestUsage {
        ServeAPITestUsage(rows: [AccountUsageObservation(
            ref: Self.ref,
            isActive: true,
            canSwitchTo: true,
            credentialState: .ok,
            windows: [],
            measuredAt: self.clock.now())])
    }

    func cliRuntime() throws -> AgentBarCLIRuntime {
        try AgentBarCLIRuntime.make(
            paths: self.paths,
            homes: self.homes,
            configURL: self.configURL,
            usage: self.usage,
            clock: self.clock,
            inUse: NoInUseProcesses())
    }

    func runtime(
        scopes: Set<APIScope> = [.read],
        preferences: @escaping @Sendable () -> CLIServePreferences = { .init() },
        loadManagedAccounts: @escaping @Sendable () throws -> [ManagedCodexAccount] = { [] }) -> ServeRuntime
    {
        let backend = CLIServeAPIBackend(
            paths: self.paths,
            homes: self.homes,
            configURL: self.configURL,
            appVersion: "fixture",
            refreshInterval: 60,
            usage: self.usage,
            clock: self.clock,
            inUse: NoInUseProcesses())
        return ServeRuntime(
            configStore: CodexBarConfigStore(fileURL: self.configURL),
            cache: CLIServeResponseCache(),
            providerOperations: CLIServeOperationCoordinator(),
            costOperations: CLIServeOperationCoordinator(),
            refreshInterval: 60,
            requestTimeout: 5,
            healthVersion: "fixture",
            authorizer: APIAuthorizer(
                records: [APITokenRecord(
                    name: "fixture",
                    digest: SwiftCryptoTokenHasher().digest(of: Self.token),
                    scopes: scopes,
                    createdAt: self.clock.now())],
                hasher: SwiftCryptoTokenHasher(),
                clock: self.clock),
            apiBackend: backend,
            preferences: preferences,
            loadManagedAccounts: loadManagedAccounts,
            dashboardIdentityMode: .redacted,
            clock: self.clock)
    }

    func request(
        _ path: String,
        token: String? = Self.token,
        queryPairs: [(String, String?)] = [],
        ifNoneMatch: String? = nil,
        runtime: ServeRuntime) async -> CLILocalHTTPResponse
    {
        await CodexBarCLI.handleServeRequest(
            CLILocalHTTPRequest(
                method: "GET",
                target: path,
                host: "127.0.0.1",
                path: path,
                queryItems: [:],
                authorization: token.map { "Bearer \($0)" },
                remoteAddress: "127.0.0.1",
                queryPairs: queryPairs,
                ifNoneMatch: ifNoneMatch),
            runtime: runtime)
    }

    func remove() { try? FileManager.default.removeItem(at: self.root) }
}

struct ServeAPITestClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_792_842_000) }
}

struct ServeAPITestUsage: UsageSource {
    let rows: [AccountUsageObservation]
    func observations() async throws -> [AccountUsageObservation] { self.rows }
}

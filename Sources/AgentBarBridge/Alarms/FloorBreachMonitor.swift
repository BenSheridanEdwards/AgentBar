import AgentBarKit
import CodexBarCore
import Foundation

/// One state file and cross-process lock for app, serve and cron passes. All effects are injectable.
public struct FloorBreachMonitor: FloorBreachChecking {
    public typealias Scan = @Sendable () async -> [FloorProcess]
    public typealias Notify = @Sendable (FloorBreach) async -> Void
    public typealias Terminate = @Sendable (Int32) async -> Void

    private let paths: AgentBarStatePaths
    private let homes: AgentBarHomes?
    private let audit: any SwitchAuditing
    private let actor: SwitchAuditActor
    private let surface: SwitchSurface
    private let scan: Scan
    private let notify: Notify?
    private let terminate: Terminate

    public init(
        paths: AgentBarStatePaths,
        homes: AgentBarHomes? = nil,
        audit: any SwitchAuditing = InMemorySwitchAuditLog(),
        actor: SwitchAuditActor = .init(kind: .cli),
        surface: SwitchSurface = .cli,
        scan: @escaping Scan = { FloorProcessScanner.scan() },
        notify: Notify? = nil,
        terminate: @escaping Terminate = { FloorProcessScanner.terminate($0) })
    {
        self.paths = paths
        self.homes = homes
        self.audit = audit
        self.actor = actor
        self.surface = surface
        self.scan = scan
        self.notify = notify
        self.terminate = terminate
    }

    /// Re-read and merge cooldowns while holding the same lock used by service and run writers.
    public static func refreshLatches(
        observations: [AccountUsageObservation],
        config: AgentBarConfig,
        store: any FloorLatchStoring,
        now: Date) async -> FloorLatchMutation
    {
        let accounts = AccountInventoryBuilder.build(mappings: config.accounts, observations: observations)
        let engine = AccountPolicyEngine(policy: config.accountPolicy)
        return await store.mutate { stored in
            engine.updatedLatches(previous: stored, accounts: accounts, now: now)
        }
    }

    /// Cron/launcher reads the last published figures with an independent comparison cursor.
    /// Notification reservations remain shared with app/serve refreshes.
    public func checkSaved(
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date) async throws -> [FloorBreach]
    {
        try await self.pass(snapshots: nil, config: config, latches: latches, now: now)
    }

    public func check(
        snapshots: [FloorUsageSnapshot],
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date) async throws -> [FloorBreach]
    {
        try await self.pass(snapshots: snapshots, config: config, latches: latches, now: now)
    }

    private func pass(
        snapshots: [FloorUsageSnapshot]?,
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date) async throws -> [FloorBreach]
    {
        let stateURL = self.paths.root.appendingPathComponent("floor-breach-state.json")
        let lock = FileSwitchLock(fileURL: stateURL.appendingPathExtension("lock"))
        return try await lock.withSwitchLock(timeout: .seconds(2)) { () async throws(SwitchRefusal) -> [FloorBreach] in
            do { return try await self.checkLocked(
                snapshots: snapshots,
                config: config,
                latches: latches,
                now: now,
                stateURL: stateURL) } catch
            {
                throw SwitchRefusal(code: .adapterFailed, detail: "Floor alarm state is unavailable")
            }
        }
    }

    private func checkLocked(
        snapshots: [FloorUsageSnapshot]?,
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date,
        stateURL: URL) async throws -> [FloorBreach]
    {
        let data = try PrivateFile.read(at: stateURL, maxBytes: 4_194_304)
        var state = try data.map { try JSONDecoder().decode(State.self, from: $0) } ?? State()
        let savedPass = snapshots == nil
        let baseline = savedPass ? state.checkedSnapshots ?? [] : state.snapshots
        let previous = Dictionary(baseline.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        // Re-reading a saved measurement is not new activity, including a persistent spending flag.
        let fresh = (snapshots ?? state.snapshots).filter { snapshot in
            snapshot.measuredAt <= now && snapshot.measuredAt > (previous[snapshot.ref]?.measuredAt ?? .distantPast)
        }
        var breaches = FloorBreachDetector.detect(
            previous: baseline,
            current: fresh,
            policy: config.accountPolicy,
            latches: latches,
            now: now)
        let processes = breaches.isEmpty ? [] : await self.scan()
        let managed = self.managedHomes()
        var notified: [FloorBreach] = []
        for index in breaches.indices {
            guard let snapshot = fresh.first(where: { $0.ref == breaches[index].ref }) else { continue }
            let known = self.knownHomes(snapshot: snapshot, config: config, managed: managed)
            breaches[index].suspects = FloorBreachAttribution.suspects(
                snapshot: snapshot,
                homes: known,
                processes: processes,
                since: previous[snapshot.ref]?.measuredAt ?? snapshot.measuredAt)
            let key = "\(snapshot.ref.provider.rawValue)/\(snapshot.ref.accountId)/\(breaches[index].window.rawValue)"
            if self.notify != nil, now.timeIntervalSince(state.notifications[key] ?? .distantPast) >= 3600 {
                state.notifications[key] = now
                notified.append(breaches[index])
            }
        }
        var saved = previous
        for snapshot in fresh {
            // Missing windows and failed measurements must not erase the last comparable baseline.
            let usable = snapshot.windows.contains { !$0.isSyntheticPlaceholder && $0.usedPercent?.isFinite == true }
                || snapshot.creditBalance?.isFinite == true || snapshot.creditUsed?.isFinite == true
                || snapshot.spendingCredits != nil
            if usable { saved[snapshot.ref] = snapshot.mergingKnown(with: previous[snapshot.ref]) }
        }
        let updated = saved.values.sorted { $0.ref.accountId < $1.ref.accountId }
        if savedPass { state.checkedSnapshots = updated } else { state.snapshots = updated }
        state.notifications = state.notifications.filter { now.timeIntervalSince($0.value) < 3600 }
        // Persist before effects so concurrent refreshes cannot duplicate a notification reservation.
        try PrivateFile.write(JSONEncoder().encode(state), to: stateURL)
        for breach in breaches {
            await self.audit.append(SwitchAuditRecord(
                ts: now,
                machine: config.machine.id,
                actor: self.actor,
                surface: self.surface,
                action: .floorBreach,
                scope: .agent,
                scopeSource: .request,
                applied: false,
                provider: breach.ref.provider,
                from: breach.accountKey,
                policy: .init(
                    fromBinding: breach.window == .credits ? nil : breach.before.map { 100 - $0 },
                    toBinding: breach.window == .credits ? nil : breach.after.map { 100 - $0 },
                    floor: config.accountPolicy.floorPercent(for: breach.ref.provider)),
                result: .ok,
                breach: breach))
        }
        for breach in notified {
            await self.notify?(breach)
        }
        if config.accountPolicy.enforceOnBreach, !breaches.isEmpty {
            let runs = try FileStepRunStore(paths: self.paths).active()
            let current = await self.scan()
            for run in runs where breaches.contains(where: {
                $0.accountKey == run.accountKey && $0.ref.provider == run.provider
            }) {
                // Never signal a rollout suspect, a registered agent, a process group, or a reused PID.
                if current.contains(where: { $0.pid == run.pid && $0.runID == run.id }) {
                    await self.terminate(run.pid)
                }
            }
        }
        return breaches
    }

    private func managedHomes() -> [UUID: String] {
        guard self.homes != nil else { return [:] }
        let store = FileManagedCodexAccountStore(fileURL: self.paths.root
            .appendingPathComponent("managed-codex-accounts.json"))
        let accounts = (try? store.loadAccountMetadata())?.accounts ?? []
        return Dictionary(accounts.map { ($0.id, $0.managedHomePath) }, uniquingKeysWith: { first, _ in first })
    }

    private func knownHomes(
        snapshot: FloorUsageSnapshot,
        config: AgentBarConfig,
        managed: [UUID: String]) -> [URL]
    {
        guard snapshot.ref.provider == .codex else { return [] }
        var paths = config.accountPolicy.observedHomes.filter { $0.accountKey == snapshot.accountKey }.map(\.path)
        if let homes = self.homes {
            if snapshot.ref.source == .codexSystem {
                paths.append(homes.userHome.appendingPathComponent(".codex").path)
            } else if snapshot.ref.source == .codexManaged, let id = UUID(uuidString: snapshot.ref.opaqueID),
                      let path = managed[id] { paths.append(path) }
        }
        return paths.compactMap { path in
            let expanded: String = if path.hasPrefix("~/"), let home = self.homes?.userHome {
                home.appendingPathComponent(String(path.dropFirst(2))).path
            } else {
                path
            }
            guard expanded.hasPrefix("/"), !expanded.contains("\0") else { return nil }
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
    }

    private struct State: Codable {
        var checkedSnapshots: [FloorUsageSnapshot]?
        var snapshots: [FloorUsageSnapshot] = []
        var notifications: [String: Date] = [:]
    }
}

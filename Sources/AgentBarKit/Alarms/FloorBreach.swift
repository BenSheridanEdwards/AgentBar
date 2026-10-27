import Foundation

/// Raw percentages retain usage above 100%. Only opaque account references and quota figures are stored.
public struct FloorUsageSnapshot: Codable, Sendable {
    public let ref: AccountRef
    public let accountKey: AccountKey?
    public let windows: [WindowSample]
    public let creditBalance: Double?
    public let creditUsed: Double?
    public let creditResetsAt: Date?
    public let spendingCredits: Bool?
    public let measuredAt: Date

    public init(
        ref: AccountRef,
        accountKey: AccountKey?,
        windows: [WindowSample],
        creditBalance: Double? = nil,
        creditUsed: Double? = nil,
        creditResetsAt: Date? = nil,
        spendingCredits: Bool? = nil,
        measuredAt: Date)
    {
        self.ref = ref
        self.accountKey = accountKey
        self.windows = windows.map { sample in
            WindowSample(
                kind: sample.kind,
                usedPercent: sample.usedPercent.flatMap { $0.isFinite ? $0 : nil },
                resetsAt: sample.resetsAt,
                windowMinutes: sample.windowMinutes,
                isSyntheticPlaceholder: sample.isSyntheticPlaceholder)
        }
        self.creditBalance = creditBalance.flatMap { $0.isFinite ? $0 : nil }
        self.creditUsed = creditUsed.flatMap { $0.isFinite ? $0 : nil }
        self.creditResetsAt = creditResetsAt
        self.spendingCredits = spendingCredits
        self.measuredAt = measuredAt
    }

    /// Unknown lanes do not erase the last usable comparator; a changed reset still breaks comparison.
    package func mergingKnown(with prior: Self?) -> Self {
        guard let prior else { return self }
        var windows = self.windows.map { window in
            if window.usedPercent != nil, !window.isSyntheticPlaceholder { return window }
            return prior.windows.first { $0.kind == window.kind && $0.resetsAt == window.resetsAt } ?? window
        }
        let kinds = Set(windows.map(\.kind))
        windows += prior.windows.filter { !kinds.contains($0.kind) }
        let sameCreditWindow = self.creditResetsAt == nil || self.creditResetsAt == prior.creditResetsAt
        return Self(
            ref: self.ref,
            accountKey: self.accountKey,
            windows: windows,
            creditBalance: self.creditBalance ?? prior.creditBalance,
            creditUsed: self.creditUsed ?? (sameCreditWindow ? prior.creditUsed : nil),
            creditResetsAt: self.creditResetsAt ?? prior.creditResetsAt,
            spendingCredits: self.spendingCredits ?? (sameCreditWindow ? prior.spendingCredits : nil),
            measuredAt: self.measuredAt)
    }

    public static func from(
        observations: [AccountUsageObservation],
        mappings: [AccountMapping]) -> [Self]
    {
        observations.compactMap { observation in
            guard [.codex, .claude].contains(observation.ref.provider), observation.error == nil,
                  let measuredAt = observation.measuredAt else { return nil }
            return Self(
                ref: observation.ref,
                accountKey: mappings.first { $0.ref == observation.ref }?.accountKey,
                windows: observation.windows,
                creditBalance: observation.creditBalance,
                creditUsed: observation.creditUsed,
                creditResetsAt: observation.creditResetsAt,
                spendingCredits: observation.spendingCredits,
                measuredAt: max(measuredAt, observation.creditMeasuredAt ?? measuredAt))
        }
    }
}

public struct FloorBreachSuspect: Codable, Hashable, Sendable {
    public let pid: Int32?
    public let rolloutPath: String?

    public init(pid: Int32? = nil, rolloutPath: String? = nil) {
        self.pid = pid
        self.rolloutPath = rolloutPath
    }
}

public struct FloorBreach: Codable, Hashable, Sendable {
    public let ref: AccountRef
    public let accountKey: AccountKey?
    public let window: QuotaWindowKind
    /// Used percentages; for the credits window these are reported credit spend totals, if available.
    public let before: Double?
    public let after: Double?
    public let creditsBefore: Double?
    public let creditsAfter: Double?
    public let time: Date
    public var suspects: [FloorBreachSuspect] = []
}

public enum FloorBreachDetector {
    public static func detect(
        previous: [FloorUsageSnapshot],
        current: [FloorUsageSnapshot],
        policy: AccountPolicy,
        latches: [AccountKey: FloorLatch],
        now: Date) -> [FloorBreach]
    {
        let previous = Dictionary(previous.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        return current.flatMap { snapshot -> [FloorBreach] in
            guard [.codex, .claude].contains(snapshot.ref.provider) else { return [] }
            let prior = previous[snapshot.ref]
            var breaches: [FloorBreach] = []
            let latch = snapshot.accountKey.flatMap { latches[$0] }
            // A latch created by this measurement is a normal floor crossing, not continued use.
            let cooling = latch.map {
                $0.latchedAt < snapshot.measuredAt && ($0.releaseAt == nil || $0.releaseAt! > now)
            } ?? false
            let floor = policy.floorPercent(for: snapshot.ref.provider)
            let atFloor = floor.map { floor in
                prior?.windows.contains { window in
                    policy.bindingWindows(for: snapshot.ref.provider).contains(window.kind)
                        && snapshot.windows.contains { $0.kind == window.kind && $0.resetsAt == window.resetsAt }
                        && !window.isSyntheticPlaceholder
                        && window.usedPercent.map { $0.isFinite && $0 >= 100 - floor } == true
                } == true
            } ?? false
            for window in snapshot.windows {
                guard !window.isSyntheticPlaceholder, let after = window.usedPercent, after.isFinite,
                      let old = prior?.windows.first(where: { $0.kind == window.kind }),
                      !old.isSyntheticPlaceholder, old.resetsAt == window.resetsAt,
                      let before = old.usedPercent, before.isFinite, after > before,
                      cooling || atFloor
                else { continue }
                breaches.append(FloorBreach(
                    ref: snapshot.ref,
                    accountKey: snapshot.accountKey,
                    window: window.kind,
                    before: before,
                    after: after,
                    creditsBefore: prior?.creditBalance,
                    creditsAfter: snapshot.creditBalance,
                    time: now))
            }
            let balanceFell: Bool = if let before = prior?.creditBalance, let after = snapshot.creditBalance {
                before.isFinite && after.isFinite && after < before
            } else {
                false
            }
            let spendRose: Bool = if let before = prior?.creditUsed, let after = snapshot.creditUsed {
                before.isFinite && after.isFinite && after > before && prior?.creditResetsAt == snapshot.creditResetsAt
            } else {
                false
            }
            let startedSpending = snapshot.spendingCredits == true
                && (prior?.spendingCredits != true || prior?.creditResetsAt != snapshot.creditResetsAt)
            if snapshot.ref.provider == .codex, balanceFell || spendRose || startedSpending {
                breaches.append(FloorBreach(
                    ref: snapshot.ref,
                    accountKey: snapshot.accountKey,
                    window: .credits,
                    before: prior?.creditUsed,
                    after: snapshot.creditUsed,
                    creditsBefore: prior?.creditBalance,
                    creditsAfter: snapshot.creditBalance,
                    time: now))
            }
            return breaches
        }
    }
}

public protocol FloorBreachChecking: Sendable {
    func check(
        snapshots: [FloorUsageSnapshot],
        config: AgentBarConfig,
        latches: [AccountKey: FloorLatch],
        now: Date) async throws -> [FloorBreach]
}

public struct NoFloorBreachCheck: FloorBreachChecking {
    public init() {}
    public func check(
        snapshots _: [FloorUsageSnapshot],
        config _: AgentBarConfig,
        latches _: [AccountKey: FloorLatch],
        now _: Date) -> [FloorBreach] { [] }
}

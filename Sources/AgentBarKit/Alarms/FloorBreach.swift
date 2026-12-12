import Foundation

public struct FloorReading: Codable, Sendable {
    public let usedPercent: Double
    public let measuredAt: Date
}

public struct FloorBaseline: Codable, Sendable {
    public let reading: FloorReading
    public let resetsAt: Date?
    public let crossed: Bool
}

public struct FloorBreach: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public let kind: QuotaWindowKind
        public let minutes: Int?
        public let resetsAt: Date?
    }

    public let id: String
    public let accountKey: AccountKey
    public let provider: AccountProvider
    public let window: Window
    public let floorPercent: Double
    public let baseline: FloorReading
    public var latest: FloorReading
    public let detectedAt: Date
    public var notifiedAt: Date?
}

public struct FloorBreachState: Codable, Sendable {
    public var schemaVersion = 1
    public var baselines: [String: FloorBaseline] = [:]
    public var breaches: [FloorBreach] = []
    public init() {}
}

public enum FloorBreachDetector {
    public static func update(
        state: FloorBreachState,
        accounts: [AccountUsageView],
        policy: AccountPolicy,
        now: Date) -> FloorBreachState
    {
        var state = state
        for account in accounts {
            // A native refresh backoff describes the fetch, not the retained measurement's age.
            // Provider-specific by design: Codex/Claude use quota floors; Claude backoff can retain fresh native usage.
            let nativeBackoff = account.provider == .claude && account.localLoginState == .signedIn &&
                account.credentialState == .ok && account.error == "usage-unavailable"
            guard [.codex, .claude].contains(account.provider), let key = account.accountKey,
                  let floor = policy.floorPercent(for: account.provider), account.error == nil || nativeBackoff,
                  account.dataConfidence != .estimated, let at = account.measuredAt,
                  at <= now, now.timeIntervalSince(at) <= Double(policy.maxUsageAgeSeconds) else { continue }
            for kind in policy.bindingWindows(for: account.provider) where [.session, .weekly].contains(kind) {
                guard let window = account.window(kind), let remaining = AccountPolicyEngine.remaining(window)
                else { continue }
                if let reset = window.resetsAt, at < reset, reset <= now { continue }
                let lane = "\(key.rawValue)/\(kind.rawValue)"
                let prior = state.baselines[lane]; if let prior, at <= prior.reading.measuredAt { continue }
                let reading = FloorReading(usedPercent: 100 - remaining, measuredAt: at)
                let sameWindow = prior.map { previous in
                    switch (previous.resetsAt, window.resetsAt) {
                    case let (a?, b?): abs(a.timeIntervalSince(b)) <= 600
                    case (nil, nil): true
                    default: false
                    }
                } ?? false
                if !sameWindow {
                    state.breaches.removeAll { $0.accountKey == key && $0.window.kind == kind }
                } else if let prior, prior.crossed, reading.usedPercent > prior.reading.usedPercent {
                    if let index = state.breaches
                        .firstIndex(where: { $0.accountKey == key && $0.window.kind == kind })
                    {
                        state.breaches[index].latest = reading
                    } else {
                        let reset = window.resetsAt.map { ISO8601DateFormatter().string(from: $0) } ?? "none"
                        state.breaches.append(FloorBreach(
                            id: "\(lane)/\(reset)",
                            accountKey: key,
                            provider: account.provider,
                            window: .init(
                                kind: kind,
                                minutes: window.windowMinutes,
                                resetsAt: window.resetsAt),
                            floorPercent: floor,
                            baseline: prior.reading,
                            latest: reading,
                            detectedAt: now))
                    }
                }
                state.baselines[lane] = FloorBaseline(
                    reading: reading,
                    resetsAt: window.resetsAt,
                    crossed: remaining <= floor)
            }
        }
        state.breaches.removeAll { $0.window.resetsAt.map { $0 <= now } ?? false }
        return state
    }
}

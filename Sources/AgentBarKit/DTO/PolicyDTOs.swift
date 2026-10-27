import Foundation

public struct PolicyDTO: Codable, Hashable, Sendable {
    public let selection: AccountSelection
    public let balance: BalancePolicy
    public let switchFloorPercent: Double
    public let hysteresisPercent: Double
    public let maxUsageAgeSeconds: Int
    public let maxClaimsPerAccount: Int
    public let roles: [AgentRole: RolePolicyDTO]
    public let switching: PolicySwitchingDTO

    public init(policy: AccountPolicy) {
        self.selection = policy.selection
        self.balance = policy.balance
        self.switchFloorPercent = policy.switchFloorPercent
        self.hysteresisPercent = policy.hysteresisPercent
        self.maxUsageAgeSeconds = policy.maxUsageAgeSeconds
        self.maxClaimsPerAccount = policy.leases.maxClaimsPerAccount
        self.roles = Dictionary(uniqueKeysWithValues: AgentRole.allCases.map { role in
            (role, RolePolicyDTO(resolved: policy.resolvedRole(role)))
        })
        self.switching = PolicySwitchingDTO(defaultScope: policy.switching.defaultScope)
    }

    private enum CodingKeys: String, CodingKey {
        case selection, balance, switchFloorPercent, hysteresisPercent, maxUsageAgeSeconds
        case maxClaimsPerAccount, roles, switching
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.selection = try container.decodeIfPresent(AccountSelection.self, forKey: .selection) ?? .priority
        self.balance = try container.decodeIfPresent(BalancePolicy.self, forKey: .balance) ?? BalancePolicy()
        self.switchFloorPercent = try container.decode(Double.self, forKey: .switchFloorPercent)
        self.hysteresisPercent = try container.decode(Double.self, forKey: .hysteresisPercent)
        self.maxUsageAgeSeconds = try container.decode(Int.self, forKey: .maxUsageAgeSeconds)
        self.maxClaimsPerAccount = try container.decode(Int.self, forKey: .maxClaimsPerAccount)
        self.roles = try container.decode([AgentRole: RolePolicyDTO].self, forKey: .roles)
        self.switching = try container.decode(PolicySwitchingDTO.self, forKey: .switching)
    }
}

/// The public policy surface exposes scope defaults; application behavior remains in AccountPolicy.
public struct PolicySwitchingDTO: Codable, Hashable, Sendable {
    public let defaultScope: [AccountProvider: SwitchScope]

    public init(defaultScope: [AccountProvider: SwitchScope]) {
        self.defaultScope = defaultScope
    }
}

public struct RolePolicyDTO: Codable, Hashable, Sendable {
    public let onExhausted: OnExhausted
    public let fallbackChain: ChainSpec?
    public let maxWaitMinutes: Int?

    public init(onExhausted: OnExhausted, fallbackChain: ChainSpec? = nil, maxWaitMinutes: Int? = nil) {
        self.onExhausted = onExhausted
        self.fallbackChain = fallbackChain
        self.maxWaitMinutes = maxWaitMinutes
    }

    public init(resolved: ResolvedRolePolicy) {
        let fallbackChain: ChainSpec? = if let source = resolved.fallbackSource {
            .role(source)
        } else if !resolved.fallbackLinks.isEmpty {
            .links(resolved.fallbackLinks)
        } else {
            nil
        }
        self.init(
            onExhausted: resolved.onExhausted,
            fallbackChain: fallbackChain,
            maxWaitMinutes: resolved.maxWaitMinutes)
    }

    private enum CodingKeys: String, CodingKey {
        case onExhausted, fallbackChain, maxWaitMinutes
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.onExhausted, forKey: .onExhausted)
        try container.encodeNullable(self.fallbackChain, forKey: .fallbackChain)
        try container.encodeNullable(self.maxWaitMinutes, forKey: .maxWaitMinutes)
    }
}

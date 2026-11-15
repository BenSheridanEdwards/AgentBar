import Foundation

public enum FloorSetting: Hashable, Sendable {
    case inherit
    case none
    case percent(Double)
}

public struct ProviderPolicy: Codable, Hashable, Sendable {
    public var floor: FloorSetting
    public var unrestricted: Bool
    public var requiresApproval: Bool
    public var warnPercent: Double?
    public var bindingWindows: [QuotaWindowKind]?

    public init(
        floor: FloorSetting = .inherit,
        unrestricted: Bool = false,
        requiresApproval: Bool = false,
        warnPercent: Double? = nil,
        bindingWindows: [QuotaWindowKind]? = nil)
    {
        self.floor = floor
        self.unrestricted = unrestricted
        self.requiresApproval = requiresApproval
        self.warnPercent = warnPercent
        self.bindingWindows = bindingWindows
    }
}

public enum ChainLink: Hashable, Codable, Sendable {
    case account(AccountKey)
    case allAccounts(of: AccountProvider)

    private enum CodingKeys: String, CodingKey {
        case accountKey, provider, accounts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.accountKey) {
            guard !container.contains(.provider), !container.contains(.accounts) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "A chain link must select an account or a provider, not both"))
            }
            self = try .account(container.decode(AccountKey.self, forKey: .accountKey))
        } else {
            let provider = try container.decode(AccountProvider.self, forKey: .provider)
            guard try container.decode(String.self, forKey: .accounts) == "all" else {
                throw DecodingError.dataCorruptedError(
                    forKey: .accounts,
                    in: container,
                    debugDescription: "Provider selectors require accounts: all")
            }
            self = .allAccounts(of: provider)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .account(key):
            try container.encode(key, forKey: .accountKey)
        case let .allAccounts(provider):
            try container.encode(provider, forKey: .provider)
            try container.encode("all", forKey: .accounts)
        }
    }
}

public enum ChainSpec: Hashable, Codable, Sendable {
    case links([ChainLink])
    case role(AgentRole)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let role = try? container.decode(String.self) {
            guard let role = AgentRole(rawValue: role) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown role alias")
            }
            self = .role(role)
        } else {
            self = try .links(container.decode([ChainLink].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .links(links): try container.encode(links)
        case let .role(role): try container.encode(role)
        }
    }
}

public enum OnExhausted: String, Codable, CaseIterable, Sendable {
    case wait, fallback
}

public struct RolePolicy: Codable, Hashable, Sendable {
    public var chain: ChainSpec
    public var onExhausted: OnExhausted?
    /// Outer nil inherits an alias; inner nil explicitly removes its fallback.
    public var fallbackChain: ChainSpec??
    /// Outer nil inherits an alias; inner nil explicitly removes its wait limit.
    public var maxWaitMinutes: Int??

    public init(
        chain: ChainSpec,
        onExhausted: OnExhausted? = nil,
        fallbackChain: ChainSpec?? = nil,
        maxWaitMinutes: Int?? = nil)
    {
        self.chain = chain
        self.onExhausted = onExhausted
        self.fallbackChain = fallbackChain
        self.maxWaitMinutes = maxWaitMinutes
    }
}

/// Configuration vocabulary; scope resolution and switching are supplied by a later layer.
public enum SwitchScope: String, Codable, CaseIterable, Sendable {
    case agent, machine
}

public struct SwitchingPolicy: Codable, Hashable, Sendable {
    public var defaultScope: [AccountProvider: SwitchScope]
    public var dryRunByDefault: Bool
    public var lockTimeoutMilliseconds: Int
    public var postCheckSeconds: Int

    /// Provider-specific by design: Ben's decided default switch scopes (P10, decision (c)).
    public init(
        defaultScope: [AccountProvider: SwitchScope] = [.codex: .agent, .claude: .machine, .grok: .agent],
        dryRunByDefault: Bool = true,
        lockTimeoutMilliseconds: Int = 500,
        postCheckSeconds: Int = 600)
    {
        self.defaultScope = defaultScope
        self.dryRunByDefault = dryRunByDefault
        self.lockTimeoutMilliseconds = lockTimeoutMilliseconds
        self.postCheckSeconds = postCheckSeconds
    }
}

public struct AuditPolicy: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var logDryRuns: Bool
    public var maxBytes: Int
    public var keepFiles: Int

    public init(enabled: Bool = true, logDryRuns: Bool = false, maxBytes: Int = 1_048_576, keepFiles: Int = 3) {
        self.enabled = enabled
        self.logDryRuns = logDryRuns
        self.maxBytes = maxBytes
        self.keepFiles = keepFiles
    }
}

public struct AgentsPolicy: Codable, Hashable, Sendable {
    public var ttlSeconds: Int
    public var maxAgents: Int

    public init(ttlSeconds: Int = 600, maxAgents: Int = 64) {
        self.ttlSeconds = ttlSeconds
        self.maxAgents = maxAgents
    }
}

public struct LeasesPolicy: Codable, Hashable, Sendable {
    public var ttlSeconds: Int

    public init(ttlSeconds: Int = 600) {
        self.ttlSeconds = ttlSeconds
    }
}

public enum AccountSelection: String, Codable, CaseIterable, Sendable {
    case balanced, priority
}

public struct BalancePolicy: Codable, Hashable, Sendable {
    public var stayMarginPercent: Double
    public var leasePenaltyPercent: Double

    public init(stayMarginPercent: Double = 8, leasePenaltyPercent: Double = 2) {
        self.stayMarginPercent = stayMarginPercent
        self.leasePenaltyPercent = leasePenaltyPercent
    }
}

public struct AccountPolicy: Codable, Hashable, Sendable {
    /// Provider-specific by design: Grok is reserved for Grok Bot, including legacy configs.
    public var excludedProviders: [AccountProvider]
    public var selection: AccountSelection
    public var balance: BalancePolicy
    public var switchFloorPercent: Double
    public var hysteresisPercent: Double
    public var maxUsageAgeSeconds: Int
    public var bindingWindows: [QuotaWindowKind]
    public var providers: [AccountProvider: ProviderPolicy]
    public var roles: [AgentRole: RolePolicy]
    public var defaultRole: AgentRole
    public var switching: SwitchingPolicy
    public var agents: AgentsPolicy
    public var leases: LeasesPolicy
    public var audit: AuditPolicy

    public static let `default` = AccountPolicy()

    public init(
        selection: AccountSelection = .priority,
        balance: BalancePolicy = BalancePolicy(),
        // Provider-specific by design: Ben's 1 Nov 2026 instruction reserves Grok for Grok Bot.
        excludedProviders: [AccountProvider] = [.grok],
        switchFloorPercent: Double = 15,
        hysteresisPercent: Double = 5,
        maxUsageAgeSeconds: Int = 600,
        bindingWindows: [QuotaWindowKind] = [.session, .weekly],
        providers: [AccountProvider: ProviderPolicy]? = nil,
        roles: [AgentRole: RolePolicy]? = nil,
        defaultRole: AgentRole = .executor,
        switching: SwitchingPolicy = SwitchingPolicy(),
        agents: AgentsPolicy = AgentsPolicy(),
        leases: LeasesPolicy = LeasesPolicy(),
        audit: AuditPolicy = AuditPolicy())
    {
        self.excludedProviders = excludedProviders
        self.selection = selection
        self.balance = balance
        self.switchFloorPercent = switchFloorPercent
        self.hysteresisPercent = hysteresisPercent
        self.maxUsageAgeSeconds = maxUsageAgeSeconds
        self.bindingWindows = bindingWindows
        self.providers = providers ?? Self.defaultProviders
        self.roles = roles ?? Self.defaultRoles
        self.defaultRole = defaultRole
        self.switching = switching
        self.agents = agents
        self.leases = leases
        self.audit = audit
    }

    public func providerPolicy(_ p: AccountProvider) -> ProviderPolicy {
        self.providers[p] ?? ProviderPolicy()
    }

    public func floorPercent(for p: AccountProvider) -> Double? {
        let provider = self.providerPolicy(p)
        switch provider.floor {
        case .inherit: return self.switchFloorPercent
        case .none: return provider.unrestricted ? nil : self.switchFloorPercent
        case let .percent(value): return value
        }
    }

    public func bindingWindows(for p: AccountProvider) -> [QuotaWindowKind] {
        self.providerPolicy(p).bindingWindows ?? self.bindingWindows
    }

    public func defaultScope(for p: AccountProvider) -> SwitchScope? {
        self.switching.defaultScope[p]
    }

    /// Provider-specific by design: Ben's shipped provider policy and chains (P1–P6).
    static let defaultProviders: [AccountProvider: ProviderPolicy] = [
        .codex: ProviderPolicy(),
        .claude: ProviderPolicy(),
        .grok: ProviderPolicy(bindingWindows: [.credits]),
        .opencodego: ProviderPolicy(
            floor: .none,
            unrestricted: true,
            warnPercent: 10,
            bindingWindows: [.session, .weekly, .monthly]),
    ]

    static let defaultRoles: [AgentRole: RolePolicy] = {
        let subagent: [ChainLink] = [
            .account(AccountKey(rawValue: "codex-1")!),
            .account(AccountKey(rawValue: "codex-2")!),
            .account(AccountKey(rawValue: "opencodego")!),
        ]
        let build: [ChainLink] = Array(subagent.prefix(2)) + [
            .account(AccountKey(rawValue: "claude-1")!),
            .account(AccountKey(rawValue: "claude-2")!),
        ] + [.account(AccountKey(rawValue: "opencodego")!), .account(AccountKey(rawValue: "opencodego-2")!)]
        let openCode: [ChainLink] = [
            .account(AccountKey(rawValue: "opencodego")!), .account(AccountKey(rawValue: "opencodego-2")!),
        ]
        let planner = RolePolicy(
            chain: .links([
                .account(AccountKey(rawValue: "claude-1")!),
                .account(AccountKey(rawValue: "claude-2")!),
            ]),
            onExhausted: .fallback,
            fallbackChain: .some(.links(openCode)),
            maxWaitMinutes: .some(nil))
        return [
            .executor: RolePolicy(
                chain: .links(build), onExhausted: .fallback),
            .subagent: RolePolicy(chain: .links(subagent), onExhausted: .fallback),
            .planner: planner,
            .reviewer: RolePolicy(chain: .role(.planner)),
            .verify: planner,
            .experiment: RolePolicy(chain: .links(openCode), onExhausted: .fallback),
        ]
    }()

    static func defaultRolePolicy(_ role: AgentRole) -> RolePolicy {
        self.defaultRoles[role]!
    }
}

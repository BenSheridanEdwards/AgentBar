import Foundation

public enum PolicyIssueSeverity: String, Codable, Sendable {
    case warning, error
}

public struct PolicyIssue: Codable, Hashable, Sendable {
    public let path: String
    public let code: PolicyIssueCode
    public let severity: PolicyIssueSeverity
    public let detail: String

    public init(path: String, code: PolicyIssueCode, severity: PolicyIssueSeverity, detail: String) {
        self.path = path
        self.code = code
        self.severity = severity
        self.detail = detail
    }
}

public enum PolicyIssueCode: String, Codable, Sendable {
    case invalidType = "invalid-type"
    case invalidValue = "invalid-value"
    case outOfRange = "out-of-range"
    case floorZero = "floor-zero"
    case nullFloorRequiresUnrestricted = "null-floor-requires-unrestricted"
    case emptyList = "empty-list"
    case duplicateEntry = "duplicate-entry"
    case unknownValue = "unknown-value"
    case invalidInstanceID = "invalid-instance-id"
    case invalidAccountKey = "invalid-account-key"
    case unmappedAccountKey = "unmapped-account-key"
    case roleAliasCycle = "role-alias-cycle"
    case roleAliasSelf = "role-alias-self"
    case fallbackWithoutChain = "fallback-without-chain"
    case maxWaitIgnored = "max-wait-ignored"
    case scopeUnsupported = "scope-unsupported"
    case scopeIgnored = "scope-ignored"
    case sourceProviderMismatch = "source-provider-mismatch"
    case duplicateAccountKey = "duplicate-account-key"
    case duplicateSource = "duplicate-source"
    case missingMachine = "missing-machine"
}

public enum AgentBarConfigLoader {
    public struct Loaded: Sendable {
        public let config: AgentBarConfig
        public let issues: [PolicyIssue]

        public init(config: AgentBarConfig, issues: [PolicyIssue]) {
            self.config = config
            self.issues = issues
        }
    }

    /// Only malformed JSON and non-object roots throw. Invalid fields are repaired independently.
    public static func decode(_ data: Data) throws -> Loaded {
        let tree = try JSONDecoder().decode(ConfigJSON.self, from: data)
        guard case let .object(object) = tree else {
            throw DecodingError.typeMismatch(
                AgentBarConfig.self,
                .init(codingPath: [], debugDescription: "Agent Bar configuration must be a JSON object."))
        }
        var parser = ConfigParser()
        let validated = self.validate(parser.config(object))
        return Loaded(config: validated.config, issues: parser.issues + validated.issues)
    }

    public static func validate(_ config: AgentBarConfig) -> Loaded {
        var validator = ConfigValidator()
        return validator.validate(config)
    }
}

private struct ConfigValidator {
    private var issues: [PolicyIssue] = []

    private mutating func issue(
        _ path: String, _ code: PolicyIssueCode, _ detail: String, severity: PolicyIssueSeverity = .warning)
    {
        self.issues.append(PolicyIssue(path: path, code: code, severity: severity, detail: detail))
    }

    mutating func validate(_ config: AgentBarConfig) -> AgentBarConfigLoader.Loaded {
        var result = config
        result.accounts = self.accounts(config.accounts)
        result.accountPolicy = self.policy(config.accountPolicy)
        if !(1...65535).contains(config.serve.port) {
            self.issue("serve.port", .invalidValue, "Port must be an integer from 1 to 65535; using the default.")
            result.serve.configuredPort = nil
        }
        self.validateReferences(result)
        return .init(config: result, issues: self.issues)
    }

    private mutating func accounts(_ accounts: [AccountMapping]) -> [AccountMapping] {
        var keys: Set<AccountKey> = []
        var sources: Set<AccountSourceRef> = []
        var result: [AccountMapping] = []
        for (index, account) in accounts.enumerated() {
            let path = "accounts[\(index)]"
            guard account.source.kind.supports(account.provider) else {
                self.issue(
                    path, .sourceProviderMismatch, "Source does not support the provider; dropping this mapping.")
                continue
            }
            guard !keys.contains(account.accountKey) else {
                self.issue(
                    "\(path).accountKey", .duplicateAccountKey, "Duplicate account key; keeping the first mapping.")
                continue
            }
            guard !sources.contains(account.source) else {
                self.issue("\(path).source", .duplicateSource, "Duplicate source; keeping the first mapping.")
                continue
            }
            keys.insert(account.accountKey)
            sources.insert(account.source)
            result.append(self.normalizedNote(account, path: path))
        }
        return result
    }

    /// Invalid notes are dropped. Typed status and expiry are already bounded, so they are not repaired here.
    private mutating func normalizedNote(_ account: AccountMapping, path: String) -> AccountMapping {
        guard let note = account.note else { return account }
        var account = account
        switch AccountNote.normalize(note) {
        case let .success(normalized):
            account.note = normalized
        case let .failure(error):
            let code = AccountAnnotationMessages.noteCode(error)
            self.issue("\(path).note", code, AccountAnnotationMessages.note(code), severity: .warning)
            account.note = nil
        }
        return account
    }

    private mutating func percent(
        _ value: Double, default fallback: Double, path: String, floor: Bool = false) -> Double
    {
        guard value.isFinite, (0...100).contains(value) else {
            self.issue(path, .outOfRange, "Percentage must be finite and between 0 and 100; using the default.")
            return fallback
        }
        if floor, value == 0 {
            self.issue(path, .floorZero, "A zero floor permits usage down to exhaustion.")
        }
        return value
    }

    private mutating func integer(
        _ value: Int, minimum: Int, maximum: Int = .max, default fallback: Int, path: String) -> Int
    {
        guard value >= minimum, value <= maximum else {
            self.issue(path, .outOfRange, "Integer is outside its supported range; using the default.")
            return fallback
        }
        return value
    }

    private mutating func unique<T: Hashable>(_ values: [T], path: String) -> [T] {
        var seen: Set<T> = []
        var result: [T] = []
        for (index, value) in values.enumerated() {
            if seen.insert(value).inserted {
                result.append(value)
            } else {
                self.issue("\(path)[\(index)]", .duplicateEntry, "Duplicate entry removed.")
            }
        }
        return result
    }

    private mutating func windows(
        _ values: [QuotaWindowKind], default fallback: [QuotaWindowKind]?, path: String) -> [QuotaWindowKind]?
    {
        guard !values.isEmpty else {
            self.issue(path, .emptyList, "Binding windows cannot be empty; using defaults.")
            return fallback
        }
        return self.unique(values, path: path)
    }

    private mutating func policy(_ policy: AccountPolicy) -> AccountPolicy {
        var result = policy
        let path = "accountPolicy"
        result.switchFloorPercent = self.percent(
            policy.switchFloorPercent,
            default: AccountPolicy.default.switchFloorPercent,
            path: "\(path).switchFloorPercent",
            floor: true)
        result.balance.stayMarginPercent = self.percent(
            policy.balance.stayMarginPercent, default: 8, path: "\(path).balance.stayMarginPercent")
        result.balance.leasePenaltyPercent = self.percent(
            policy.balance.leasePenaltyPercent, default: 2, path: "\(path).balance.leasePenaltyPercent")
        result.hysteresisPercent = self.percent(policy.hysteresisPercent, default: 5, path: "\(path).hysteresisPercent")
        result.maxUsageAgeSeconds = self.integer(
            policy.maxUsageAgeSeconds, minimum: 1, default: 600, path: "\(path).maxUsageAgeSeconds")
        result.bindingWindows = self.windows(
            policy.bindingWindows, default: [.session, .weekly], path: "\(path).bindingWindows")
            ?? [.session, .weekly]
        for provider in AccountProvider.allCases {
            guard let configured = policy.providers[provider] else { continue }
            result.providers[provider] = self.provider(configured, provider: provider)
        }
        if result.switchFloorPercent + result.hysteresisPercent > 100 {
            self.issue(
                "\(path).hysteresisPercent",
                .outOfRange,
                "Floor plus hysteresis exceeds 100; no-reset cooldown lasts one window.")
        }
        for provider in AccountProvider.allCases {
            if case let .percent(floor) = result.providerPolicy(provider).floor,
               floor + result.hysteresisPercent > 100
            {
                self.issue(
                    "\(path).providers.\(provider.rawValue).floorPercent",
                    .outOfRange,
                    "Provider floor plus hysteresis exceeds 100; no-reset cooldown lasts one window.")
            }
        }
        for role in AgentRole.allCases {
            if let configured = policy.roles[role] { result.roles[role] = self.role(configured, role: role) }
        }
        self.repairCycles(&result)
        self.roleWarnings(result)
        result.switching = self.switching(policy.switching)
        result.audit.maxBytes = self.integer(
            policy.audit.maxBytes, minimum: 4096, default: 1_048_576, path: "\(path).audit.maxBytes")
        result.audit.keepFiles = self.integer(
            policy.audit.keepFiles, minimum: 1, default: 3, path: "\(path).audit.keepFiles")
        result.agents.ttlSeconds = self.integer(
            policy.agents.ttlSeconds,
            minimum: 30,
            maximum: AgentRegistryLimits.maxTTLSeconds,
            default: 600,
            path: "\(path).agents.ttlSeconds")
        result.agents.maxAgents = self.integer(
            policy.agents.maxAgents,
            minimum: 1,
            maximum: AgentRegistryLimits.hardMaxAgents,
            default: 64,
            path: "\(path).agents.maxAgents")
        result.leases.ttlSeconds = self.integer(
            policy.leases.ttlSeconds, minimum: 30, default: 600, path: "\(path).leases.ttlSeconds")
        return result
    }

    private mutating func provider(_ policy: ProviderPolicy, provider: AccountProvider) -> ProviderPolicy {
        var result = policy
        let fallback = AccountPolicy.default.providerPolicy(provider)
        let path = "accountPolicy.providers.\(provider.rawValue)"
        switch policy.floor {
        case .inherit: break
        case .none: break
        case let .percent(value):
            if value.isFinite, (0...100).contains(value) {
                result.floor = .percent(self.percent(
                    value,
                    default: AccountPolicy.default.switchFloorPercent,
                    path: "\(path).floorPercent",
                    floor: true))
            } else {
                self.issue(
                    "\(path).floorPercent",
                    .outOfRange,
                    "Percentage must be finite and between 0 and 100; using the default.")
                result.floor = fallback.floor
            }
        }
        if result.floor == .none, !result.unrestricted {
            self.issue(
                "\(path).floorPercent",
                .nullFloorRequiresUnrestricted,
                "A null floor requires unrestricted usage; inheriting the global floor.",
                severity: .error)
            result.floor = .inherit
        }
        if let warning = policy.warnPercent {
            if warning.isFinite, (0...100).contains(warning) {
                result.warnPercent = warning
            } else {
                self.issue(
                    "\(path).warnPercent",
                    .outOfRange,
                    "Warning percentage must be between 0 and 100; using the default.")
                result.warnPercent = fallback.warnPercent
            }
        }
        if let windows = policy.bindingWindows {
            result.bindingWindows = self.windows(
                windows, default: fallback.bindingWindows, path: "\(path).bindingWindows")
        }
        return result
    }

    private mutating func role(_ policy: RolePolicy, role: AgentRole) -> RolePolicy {
        var result = policy
        let fallback = AccountPolicy.defaultRolePolicy(role)
        let path = "accountPolicy.roles.\(role.rawValue)"
        if case let .links(links) = policy.chain {
            guard !links.isEmpty else {
                self.issue("\(path).chain", .emptyList, "Primary chain cannot be empty; using the role default.")
                return fallback
            }
            result.chain = .links(self.unique(links, path: "\(path).chain"))
        }
        if case let .some(.some(.links(links))) = policy.fallbackChain {
            result.fallbackChain = .some(.links(self.unique(links, path: "\(path).fallbackChain")))
        }
        if case let .some(.some(minutes)) = policy.maxWaitMinutes, minutes < 1 {
            self.issue("\(path).maxWaitMinutes", .outOfRange, "Wait limit must be positive; using the role default.")
            result.maxWaitMinutes = fallback.maxWaitMinutes
        }
        return result
    }

    private mutating func repairCycles(_ policy: inout AccountPolicy) {
        for _ in AgentRole.allCases {
            let cycles = policy.roleAliasCycles()
            guard !cycles.isEmpty else { return }
            for cycle in cycles {
                // Emit once per cycle, then restore every member together.
                let member = cycle[0]
                self.issue(
                    "accountPolicy.roles.\(member.rawValue).chain",
                    cycle.count == 1 ? .roleAliasSelf : .roleAliasCycle,
                    "Role alias cycle; restoring the affected role defaults.",
                    severity: .error)
                for role in cycle {
                    policy.roles[role] = AccountPolicy.defaultRolePolicy(role)
                }
            }
        }
    }

    private mutating func roleWarnings(_ policy: AccountPolicy) {
        for role in AgentRole.allCases {
            let resolved = policy.resolvedRole(role)
            let path = "accountPolicy.roles.\(role.rawValue)"
            if resolved.onExhausted == .fallback, resolved.maxWaitMinutes != nil {
                self.issue(
                    "\(path).maxWaitMinutes", .maxWaitIgnored, "Wait limit is used only when onExhausted is 'wait'.")
            }
            // Executor/subagent defaults intentionally fall through to wait without a fallback chain.
            let defaults = AccountPolicy.default.resolvedRole(role)
            if resolved.onExhausted == .fallback, resolved.fallbackLinks.isEmpty,
               !defaults.fallbackLinks.isEmpty, resolved != defaults
            {
                self.issue("\(path).fallbackChain", .fallbackWithoutChain, "No fallback chain; exhaustion will wait.")
            }
        }
    }

    private mutating func switching(_ policy: SwitchingPolicy) -> SwitchingPolicy {
        var result = policy
        if !(25...10000).contains(policy.lockTimeoutMilliseconds) {
            result.lockTimeoutMilliseconds = min(10000, max(25, policy.lockTimeoutMilliseconds))
            self.issue(
                "accountPolicy.switching.lockTimeoutMilliseconds",
                .outOfRange,
                "Lock timeout must be between 25 and 10000 milliseconds; clamping to the supported range.")
        }
        result.postCheckSeconds = self.integer(
            policy.postCheckSeconds, minimum: 1, default: 600, path: "accountPolicy.switching.postCheckSeconds")
        let capabilities = SwitchCapabilities.current
        for provider in AccountProvider.allCases {
            guard let scope = policy.defaultScope[provider] else { continue }
            let path = "accountPolicy.switching.defaultScope.\(provider.rawValue)"
            if capabilities.isHandoffOnly(provider) {
                result.defaultScope.removeValue(forKey: provider)
                self.issue(path, .scopeIgnored, "\(provider.displayName) uses handoffs; ignoring its default scope.")
            } else if !capabilities.supports(scope, for: provider) {
                let supported = capabilities.preferredScope(for: provider)
                result.defaultScope[provider] = supported
                self.issue(
                    path,
                    .scopeUnsupported,
                    "\(provider.displayName) currently supports \(supported.rawValue) scope only; " +
                        "using \(supported.rawValue).")
            }
        }
        return result
    }

    private mutating func validateReferences(_ config: AgentBarConfig) {
        guard !config.accounts.isEmpty else { return }
        let mapped = Set(config.accounts.map(\.accountKey))
        for role in AgentRole.allCases {
            let policy = config.accountPolicy.roles[role] ?? AccountPolicy.defaultRolePolicy(role)
            let chains: [(String, ChainSpec?)] = [
                ("chain", policy.chain), ("fallbackChain", policy.fallbackChain.flatMap(\.self)),
            ]
            for (field, chain) in chains {
                guard case let .links(links) = chain else { continue }
                for (index, link) in links.enumerated() {
                    if case let .account(key) = link, !mapped.contains(key) {
                        self.issue(
                            "accountPolicy.roles.\(role.rawValue).\(field)[\(index)].accountKey",
                            .unmappedAccountKey,
                            "Account '\(key.rawValue)' is not mapped on this machine.")
                    }
                }
            }
        }
    }
}

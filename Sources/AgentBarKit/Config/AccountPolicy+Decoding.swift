import Foundation

/// A small JSON tree keeps malformed fields local instead of discarding their siblings.
indirect enum ConfigJSON: Codable, Sendable {
    case null
    case bool(Bool)
    case integer(Int)
    case number(Double)
    case invalidNumber
    case string(String)
    case array([ConfigJSON])
    case object([String: ConfigJSON])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode([String: ConfigJSON].self) {
            self = .object(value)
        } else if let value = try? container.decode([ConfigJSON].self) {
            self = .array(value)
        } else {
            // JSONDecoder has already checked JSON syntax. The only remaining scalar is an
            // unrepresentable number (for example 1e400), which must not discard sibling fields.
            self = .invalidNumber
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case .invalidNumber: try container.encodeNil()
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    func decoded<T: Decodable>(as type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// In particular, an absent field and an explicit null must never collapse together.
private enum Field<Value> {
    case absent, null, value(Value), invalid

    init(_ value: ConfigJSON?, as type: Value.Type) where Value: Decodable {
        guard let value else { self = .absent; return }
        if case .null = value {
            self = .null
        } else if let decoded = value.decoded(as: type) {
            self = .value(decoded)
        } else {
            self = .invalid
        }
    }
}

struct ConfigParser {
    var issues: [PolicyIssue] = []

    mutating func issue(
        _ path: String, _ code: PolicyIssueCode, _ detail: String, severity: PolicyIssueSeverity = .warning)
    {
        self.issues.append(PolicyIssue(path: path, code: code, severity: severity, detail: detail))
    }

    mutating func object(_ value: ConfigJSON?, path: String) -> [String: ConfigJSON]? {
        guard let value else { return nil }
        guard case let .object(object) = value else {
            self.issue(path, .invalidType, "Expected an object; using defaults.")
            return nil
        }
        return object
    }

    mutating func value<T: Decodable>(
        _ object: [String: ConfigJSON], _ key: String, path: String, default fallback: T) -> T
    {
        switch Field(object[key], as: T.self) {
        case .absent: return fallback
        case let .value(value): return value
        case .null, .invalid:
            self.issue("\(path).\(key)", .invalidType, "Invalid value; using the default.")
            return fallback
        }
    }

    mutating func enumValue<T: RawRepresentable>(
        _ value: ConfigJSON, as type: T.Type, path: String) -> T? where T.RawValue == String
    {
        guard case let .string(raw) = value else {
            self.issue(path, .invalidType, "Expected a string.")
            return nil
        }
        guard let result = T(rawValue: raw) else {
            self.issue(path, .unknownValue, "Unknown value '\(raw)'; using the default.")
            return nil
        }
        return result
    }

    mutating func windows(
        _ value: ConfigJSON, path: String, default fallback: [QuotaWindowKind]?) -> [QuotaWindowKind]?
    {
        guard case let .array(values) = value else {
            self.issue(path, .invalidType, "Expected a list of window kinds.")
            return fallback
        }
        if values.isEmpty {
            self.issue(path, .emptyList, "Binding windows cannot be empty; using defaults.")
            return fallback
        }
        let result = values.enumerated().compactMap { index, value in
            self.enumValue(value, as: QuotaWindowKind.self, path: "\(path)[\(index)]")
        }
        return result.isEmpty ? fallback : result
    }

    mutating func config(_ object: [String: ConfigJSON]) -> AgentBarConfig {
        var result = AgentBarConfig.default
        if let machine = self.object(object["machine"], path: "machine") {
            if case let .string(id) = machine["id"], let valid = MachineID(rawValue: id) {
                result.machine.id = valid
            } else {
                self.issue("machine.id", .missingMachine, "Missing or invalid machine id; using 'local'.")
            }
            switch Field(machine["displayName"], as: String.self) {
            case .absent, .null: break
            case let .value(name): result.machine.displayName = name
            case .invalid: self.issue("machine.displayName", .invalidType, "Expected a string or null.")
            }
        } else {
            self.issue("machine.id", .missingMachine, "Missing machine id; using 'local'.")
        }
        if let accounts = object["accounts"] {
            if case let .array(entries) = accounts {
                result.accounts = entries.enumerated().compactMap { self.mapping($0.element, index: $0.offset) }
            } else {
                self.issue("accounts", .invalidType, "Expected a list of accounts; using an empty list.")
            }
        }
        if let policy = self.object(object["accountPolicy"], path: "accountPolicy") {
            result.accountPolicy = self.policy(policy)
        } else if object["accountPolicy"] != nil {
            // Provider-specific by design: malformed policy keeps the fail-closed Grok exclusion.
            result.accountPolicy.excludedProviders = [.grok]
        }
        if let policy = self.object(object["policy"], path: "policy") {
            if let excluded = policy["excludedProviders"] {
                result.accountPolicy.excludedProviders = self.excludedProviders(
                    excluded,
                    path: "policy.excludedProviders")
            }
        } else if object["policy"] != nil {
            // Provider-specific by design: malformed canonical policy must still exclude Grok.
            result.accountPolicy.excludedProviders = [.grok]
        }
        if let serve = self.object(object["serve"], path: "serve") {
            result.serve = self.serve(serve)
        }
        if let mcp = self.object(object["mcp"], path: "mcp") {
            result.mcp = self.mcp(mcp)
        }
        return result
    }

    mutating func serve(_ object: [String: ConfigJSON]) -> ServeSettings {
        var result = ServeSettings()
        result.reservedFields = object
        result.reservedFields.removeValue(forKey: "port")
        if let value = object["port"] {
            if case let .integer(port) = value {
                result.configuredPort = port
            } else {
                self.issue("serve.port", .invalidValue, "Port must be an integer from 1 to 65535; using the default.")
            }
        }
        return result
    }

    mutating func mcp(_ object: [String: ConfigJSON]) -> MCPSettings {
        var result = MCPSettings()
        result.reservedFields = object
        result.reservedFields.removeValue(forKey: "allowSwitch")
        if let value = object["allowSwitch"] {
            if case let .bool(allowSwitch) = value {
                result.allowSwitch = allowSwitch
            } else {
                self.issue("mcp.allowSwitch", .invalidValue, "Expected a boolean; switch apply remains disabled.")
            }
        }
        return result
    }

    private mutating func mapping(_ value: ConfigJSON, index: Int) -> AccountMapping? {
        let path = "accounts[\(index)]"
        guard let object = self.object(value, path: path) else { return nil }
        guard case let .string(raw) = object["accountKey"], let key = AccountKey(rawValue: raw) else {
            self.issue("\(path).accountKey", .invalidAccountKey, "Invalid account key; dropping this mapping.")
            return nil
        }
        guard let providerValue = object["provider"],
              let provider = self.enumValue(providerValue, as: AccountProvider.self, path: "\(path).provider")
        else {
            if object["provider"] == nil { self.issue("\(path).provider", .invalidType, "Missing provider.") }
            return nil
        }
        guard let source = self.object(object["source"], path: "\(path).source") else {
            if object["source"] == nil { self.issue("\(path).source", .invalidType, "Missing source.") }
            return nil
        }
        guard let kindValue = source["kind"],
              let kind = self.enumValue(kindValue, as: AccountSourceKind.self, path: "\(path).source.kind")
        else {
            if source["kind"] == nil { self.issue("\(path).source.kind", .invalidType, "Missing source kind.") }
            return nil
        }
        guard case let .string(id) = source["id"] else {
            self.issue("\(path).source.id", .invalidType, "Missing or invalid source id; dropping this mapping.")
            return nil
        }
        let label = self.value(object, "label", path: path, default: provider.displayName)
        var credential: CredentialRef?
        switch Field(object["credentialRef"], as: CredentialRef.self) {
        case .absent, .null: break
        case let .value(value): credential = value
        case .invalid: self.issue("\(path).credentialRef", .invalidType, "Invalid credential metadata; ignoring it.")
        }
        let annotations = self.annotations(in: object, path: path)
        return AccountMapping(
            accountKey: key,
            provider: provider,
            label: label,
            source: AccountSourceRef(kind: kind, id: id),
            credentialRef: credential,
            email: object["email"].flatMap {
                if case let .string(email) = $0 {
                    email
                } else { nil }
            },
            tokenFile: object["tokenFile"].flatMap {
                if case let .string(path) = $0 {
                    path
                } else { nil }
            },
            tokenProbeModel: object["tokenProbeModel"].flatMap {
                if case let .string(model) = $0 {
                    model
                } else { nil }
            },
            status: annotations.status,
            expiresAt: annotations.expiresAt,
            note: annotations.note)
    }

    mutating func policy(_ object: [String: ConfigJSON]) -> AccountPolicy {
        var result = AccountPolicy.default
        let path = "accountPolicy"
        if let excluded = object["excludedProviders"] {
            result.excludedProviders = self.excludedProviders(excluded, path: "\(path).excludedProviders")
        }
        if let selection = object["selection"] {
            result.selection = self.enumValue(selection, as: AccountSelection.self, path: "\(path).selection")
                ?? AccountPolicy.default.selection
        }
        if let balance = self.object(object["balance"], path: "\(path).balance") {
            result.balance.stayMarginPercent = self.value(
                balance, "stayMarginPercent", path: "\(path).balance", default: 8)
            result.balance.leasePenaltyPercent = self.value(
                balance, "leasePenaltyPercent", path: "\(path).balance", default: 2)
        }
        result.switchFloorPercent = self.value(
            object,
            "switchFloorPercent",
            path: path,
            default: AccountPolicy.default.switchFloorPercent)
        result.hysteresisPercent = self.value(object, "hysteresisPercent", path: path, default: 5)
        result.maxUsageAgeSeconds = self.value(object, "maxUsageAgeSeconds", path: path, default: 600)
        if let windows = object["bindingWindows"] {
            result.bindingWindows = self.windows(
                windows, path: "\(path).bindingWindows", default: result.bindingWindows)
                ?? result.bindingWindows
        }
        if let providers = self.object(object["providers"], path: "\(path).providers") {
            for key in providers.keys.sorted() {
                guard let provider = AccountProvider(rawValue: key) else {
                    self.issue("\(path).providers.\(key)", .unknownValue, "Unknown provider; ignoring it.")
                    continue
                }
                if let fields = self.object(providers[key], path: "\(path).providers.\(key)") {
                    result.providers[provider] = self.provider(
                        fields, default: result.providerPolicy(provider), path: "\(path).providers.\(key)")
                }
            }
        }
        if let roles = self.object(object["roles"], path: "\(path).roles") {
            for key in roles.keys.sorted() {
                guard let role = AgentRole(rawValue: key) else {
                    self.issue("\(path).roles.\(key)", .unknownValue, "Unknown role; ignoring it.")
                    continue
                }
                if key != role.rawValue, roles[role.rawValue] != nil {
                    self.issue("\(path).roles.\(key)", .duplicateEntry, "Duplicate role alias; using \(role.rawValue).")
                    continue
                }
                if let fields = self.object(roles[key], path: "\(path).roles.\(key)") {
                    result.roles[role] = self.role(
                        fields, default: AccountPolicy.defaultRolePolicy(role), path: "\(path).roles.\(key)")
                }
            }
        }
        if let role = object["defaultRole"] {
            result.defaultRole = self.enumValue(role, as: AgentRole.self, path: "\(path).defaultRole") ?? .executor
        }
        if let switching = self.object(object["switching"], path: "\(path).switching") {
            result.switching = self.switching(switching)
        }
        if let audit = self.object(object["audit"], path: "\(path).audit") {
            result.audit.enabled = self.value(audit, "enabled", path: "\(path).audit", default: true)
            result.audit.logDryRuns = self.value(audit, "logDryRuns", path: "\(path).audit", default: false)
            result.audit.maxBytes = self.value(audit, "maxBytes", path: "\(path).audit", default: 1_048_576)
            result.audit.keepFiles = self.value(audit, "keepFiles", path: "\(path).audit", default: 3)
        }
        if let agents = self.object(object["agents"], path: "\(path).agents") {
            result.agents.ttlSeconds = self.value(agents, "ttlSeconds", path: "\(path).agents", default: 600)
            result.agents.maxAgents = self.value(agents, "maxAgents", path: "\(path).agents", default: 64)
        }
        if let leases = self.object(object["leases"], path: "\(path).leases") {
            result.leases.ttlSeconds = self.value(leases, "ttlSeconds", path: "\(path).leases", default: 600)
            // Legacy maxClaimsPerAccount is deliberately ignored, regardless of its value or type.
        }
        return result
    }

    mutating func provider(
        _ object: [String: ConfigJSON], default fallback: ProviderPolicy, path: String) -> ProviderPolicy
    {
        var result = fallback
        switch Field(object["floorPercent"], as: Double.self) {
        case .absent: break
        case .null: result.floor = .none
        case let .value(value): result.floor = .percent(value)
        case .invalid: self.issue("\(path).floorPercent", .invalidType, "Expected a percentage or null.")
        }
        result.unrestricted = self.value(object, "unrestricted", path: path, default: fallback.unrestricted)
        result.requiresApproval = self.value(object, "requiresApproval", path: path, default: fallback.requiresApproval)
        switch Field(object["warnPercent"], as: Double.self) {
        case .absent: break
        case .null: result.warnPercent = nil
        case let .value(value): result.warnPercent = value
        case .invalid: self.issue("\(path).warnPercent", .invalidType, "Expected a percentage or null.")
        }
        if let windows = object["bindingWindows"] {
            if case .null = windows {
                result.bindingWindows = nil
            } else {
                result.bindingWindows = self.windows(
                    windows, path: "\(path).bindingWindows", default: fallback.bindingWindows)
            }
        }
        return result
    }

    private mutating func chain(_ value: ConfigJSON, path: String, allowEmpty: Bool = false) -> ChainSpec? {
        if case .string = value {
            return self.enumValue(value, as: AgentRole.self, path: path).map(ChainSpec.role)
        }
        guard case let .array(values) = value else {
            self.issue(path, .invalidType, "Expected a role name or a list of chain links.")
            return nil
        }
        var links: [ChainLink] = []
        for (index, value) in values.enumerated() {
            let linkPath = "\(path)[\(index)]"
            guard let object = self.object(value, path: linkPath) else { continue }
            if let raw = object["accountKey"] {
                if case let .string(key) = raw, let key = AccountKey(rawValue: key),
                   object["provider"] == nil, object["accounts"] == nil
                {
                    links.append(.account(key))
                } else {
                    self.issue(linkPath, .invalidAccountKey, "Invalid or ambiguous account link; ignoring it.")
                }
            } else if let raw = object["provider"] {
                guard let provider = self.enumValue(raw, as: AccountProvider.self, path: "\(linkPath).provider") else {
                    continue
                }
                if case .string("all") = object["accounts"] {
                    links.append(.allAccounts(of: provider))
                } else {
                    self.issue("\(linkPath).accounts", .unknownValue, "A provider selector must specify 'all'.")
                }
            } else {
                self.issue(linkPath, .invalidType, "Expected an account key or a provider selector.")
            }
        }
        if links.isEmpty, !allowEmpty || !values.isEmpty {
            self.issue(path, .emptyList, "No valid chain links; using the default.")
            return nil
        }
        return .links(links)
    }

    mutating func role(
        _ object: [String: ConfigJSON], default fallback: RolePolicy, path: String) -> RolePolicy
    {
        var result = fallback
        if let value = object["chain"] {
            guard let chain = self.chain(value, path: "\(path).chain") else { return fallback }
            if case .role = chain {
                result = RolePolicy(chain: chain)
            } else {
                result.chain = chain
            }
        }
        if let value = object["onExhausted"] {
            result.onExhausted = self.enumValue(value, as: OnExhausted.self, path: "\(path).onExhausted")
                ?? fallback.onExhausted
        }
        if let value = object["fallbackChain"] {
            if case .null = value {
                result.fallbackChain = .some(nil)
            } else if let chain = self.chain(value, path: "\(path).fallbackChain", allowEmpty: true) {
                result.fallbackChain = .some(chain)
            } else { result.fallbackChain = fallback.fallbackChain }
        }
        switch Field(object["maxWaitMinutes"], as: Int.self) {
        case .absent: break
        case .null: result.maxWaitMinutes = .some(nil)
        case let .value(value): result.maxWaitMinutes = .some(value)
        case .invalid: self.issue("\(path).maxWaitMinutes", .invalidType, "Expected an integer or null.")
        }
        return result
    }

    private mutating func switching(_ object: [String: ConfigJSON]) -> SwitchingPolicy {
        var result = AccountPolicy.default.switching
        let path = "accountPolicy.switching"
        result.dryRunByDefault = self.value(object, "dryRunByDefault", path: path, default: true)
        result.lockTimeoutMilliseconds = self.value(object, "lockTimeoutMilliseconds", path: path, default: 500)
        result.postCheckSeconds = self.value(object, "postCheckSeconds", path: path, default: 600)
        if let scopes = self.object(object["defaultScope"], path: "\(path).defaultScope") {
            for key in scopes.keys.sorted() {
                let scopePath = "\(path).defaultScope.\(key)"
                guard let provider = AccountProvider(rawValue: key) else {
                    self.issue(scopePath, .unknownValue, "Unknown provider; ignoring it.")
                    continue
                }
                if let value = scopes[key], let scope = self.enumValue(value, as: SwitchScope.self, path: scopePath) {
                    result.defaultScope[provider] = scope
                }
            }
        }
        return result
    }
}

extension AgentBarConfig {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        guard case let .object(object) = tree else {
            throw DecodingError.typeMismatch(
                Self.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected an object."))
        }
        var parser = ConfigParser()
        self = AgentBarConfigLoader.validate(parser.config(object)).config
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: ConfigKey.self)
        try container.encode(self.machine, forKey: .init("machine"))
        try container.encode(self.accounts, forKey: .init("accounts"))
        try self.accountPolicy.encodeSettings(
            to: container.superEncoder(forKey: .init("accountPolicy")), includeExclusions: false)
        try container.encode(["excludedProviders": self.accountPolicy.excludedProviders], forKey: .init("policy"))
        try container.encode(self.serve, forKey: .init("serve"))
        if self.mcp.allowSwitch != nil || !self.mcp.reservedFields.isEmpty {
            try container.encode(self.mcp, forKey: .init("mcp"))
        }
    }
}

extension ServeSettings {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        var parser = ConfigParser()
        let parsed = parser.object(tree, path: "serve").map { parser.serve($0) } ?? ServeSettings()
        self = AgentBarConfigLoader.validate(AgentBarConfig(serve: parsed)).config.serve
    }

    public func encode(to encoder: any Encoder) throws {
        var object = self.reservedFields
        if let port = self.configuredPort {
            object["port"] = .integer(port)
        }
        try ConfigJSON.object(object).encode(to: encoder)
    }
}

extension MCPSettings {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        var parser = ConfigParser()
        self = parser.object(tree, path: "mcp").map { parser.mcp($0) } ?? MCPSettings()
    }

    public func encode(to encoder: any Encoder) throws {
        var object = self.reservedFields
        if let allowSwitch = self.allowSwitch {
            object["allowSwitch"] = .bool(allowSwitch)
        }
        try ConfigJSON.object(object).encode(to: encoder)
    }
}

extension AccountPolicy {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        var parser = ConfigParser()
        // Provider-specific by design: malformed direct policy keeps the fail-closed Grok exclusion.
        let parsed = parser.object(tree, path: "accountPolicy").map { parser.policy($0) }
            ?? AccountPolicy(excludedProviders: [.grok])
        var config = AgentBarConfig.default
        config.accountPolicy = parsed
        self = AgentBarConfigLoader.validate(config).config.accountPolicy
    }

    public func encode(to encoder: any Encoder) throws {
        try self.encodeSettings(to: encoder, includeExclusions: true)
    }

    fileprivate func encodeSettings(to encoder: any Encoder, includeExclusions: Bool) throws {
        var container = encoder.container(keyedBy: ConfigKey.self)
        if includeExclusions {
            try container.encode(self.excludedProviders, forKey: .init("excludedProviders"))
        }
        try container.encode(self.selection, forKey: .init("selection"))
        try container.encode(self.balance, forKey: .init("balance"))
        try container.encode(self.switchFloorPercent, forKey: .init("switchFloorPercent"))
        try container.encode(self.hysteresisPercent, forKey: .init("hysteresisPercent"))
        try container.encode(self.maxUsageAgeSeconds, forKey: .init("maxUsageAgeSeconds"))
        try container.encode(self.bindingWindows, forKey: .init("bindingWindows"))
        try container.encode(self.providers, forKey: .init("providers"))
        try container.encode(self.roles, forKey: .init("roles"))
        try container.encode(self.defaultRole, forKey: .init("defaultRole"))
        try container.encode(self.switching, forKey: .init("switching"))
        try container.encode(self.agents, forKey: .init("agents"))
        try container.encode(self.leases, forKey: .init("leases"))
        try container.encode(self.audit, forKey: .init("audit"))
    }
}

extension ProviderPolicy {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        var parser = ConfigParser()
        self = parser.object(tree, path: "provider").map {
            parser.provider($0, default: ProviderPolicy(), path: "provider")
        } ?? ProviderPolicy()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: ConfigKey.self)
        switch self.floor {
        case .inherit: break
        case .none: try container.encodeNil(forKey: .init("floorPercent"))
        case let .percent(value): try container.encode(value, forKey: .init("floorPercent"))
        }
        try container.encode(self.unrestricted, forKey: .init("unrestricted"))
        try container.encode(self.requiresApproval, forKey: .init("requiresApproval"))
        try container.encodeNullable(self.warnPercent, forKey: .init("warnPercent"))
        try container.encodeNullable(self.bindingWindows, forKey: .init("bindingWindows"))
    }
}

extension RolePolicy {
    public init(from decoder: any Decoder) throws {
        let tree = try ConfigJSON(from: decoder)
        var parser = ConfigParser()
        self = parser.object(tree, path: "role").map {
            parser.role($0, default: RolePolicy(chain: .links([])), path: "role")
        } ?? RolePolicy(chain: .links([]))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: ConfigKey.self)
        try container.encode(self.chain, forKey: .init("chain"))
        try container.encodeIfPresent(self.onExhausted, forKey: .init("onExhausted"))
        if let fallback = self.fallbackChain { try container.encodeNullable(fallback, forKey: .init("fallbackChain")) }
        if let maxWait = self.maxWaitMinutes { try container.encodeNullable(maxWait, forKey: .init("maxWaitMinutes")) }
    }
}

private struct ConfigKey: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    init(_ value: String) { self.stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { nil }
}

import Foundation

/// The fork-owned portion of the shared configuration. Credential references are metadata only.
public struct AgentBarConfig: Codable, Sendable {
    public var machine: MachineConfig
    public var accounts: [AccountMapping]
    public var accountPolicy: AccountPolicy
    public var serve: ServeSettings
    public var mcp: MCPSettings

    public static let `default` = AgentBarConfig()

    public init(
        machine: MachineConfig = MachineConfig(),
        accounts: [AccountMapping] = [],
        accountPolicy: AccountPolicy = .default,
        serve: ServeSettings = ServeSettings(),
        mcp: MCPSettings = MCPSettings())
    {
        self.machine = machine
        self.accounts = accounts
        self.accountPolicy = accountPolicy
        self.serve = serve
        self.mcp = mcp
    }
}

public struct ServeSettings: Codable, Sendable {
    public static let defaultPort = 8765

    // Preserve whether the port was configured so startup can report its source accurately.
    package var configuredPort: Int?
    var reservedFields: [String: ConfigJSON] = [:]

    public var port: Int {
        get { self.configuredPort ?? Self.defaultPort }
        set { self.configuredPort = newValue }
    }

    public init(port: Int? = nil) {
        self.configuredPort = port
    }
}

public struct MCPSettings: Codable, Sendable {
    // Preserve absence so config rewrites do not turn the default grant into a configured grant.
    package var allowSwitch: Bool?
    var reservedFields: [String: ConfigJSON] = [:]

    public init(allowSwitch: Bool? = nil) {
        self.allowSwitch = allowSwitch
    }
}

public struct MachineConfig: Codable, Sendable {
    public var id: MachineID
    public var displayName: String?

    public init(id: MachineID = MachineID(rawValue: "local")!, displayName: String? = nil) {
        self.id = id
        self.displayName = displayName
    }
}

public struct AccountSourceRef: Codable, Hashable, Sendable {
    public var kind: AccountSourceKind
    public var id: String

    public init(kind: AccountSourceKind, id: String) {
        self.kind = kind
        self.id = id
    }
}

public struct CredentialRef: Codable, Hashable, Sendable {
    public var keychainService: String
    public var keychainAccount: String

    public init(keychainService: String, keychainAccount: String) {
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
    }
}

public struct AccountMapping: Codable, Sendable {
    public var accountKey: AccountKey
    public var provider: AccountProvider
    public var label: String
    public var source: AccountSourceRef
    public var email: String?
    public var tokenFile: String?
    public var tokenProbeModel: String?
    public var credentialRef: CredentialRef?
    /// Absent means no manual restriction. This is not the live `isActive` selection.
    public var status: AccountStatus?
    public var expiresAt: AccountExpiry?
    public var note: String?

    public var ref: AccountRef {
        AccountRef(provider: self.provider, source: self.source.kind, opaqueID: self.source.id)
    }

    public init(
        accountKey: AccountKey,
        provider: AccountProvider,
        label: String,
        source: AccountSourceRef,
        credentialRef: CredentialRef? = nil,
        email: String? = nil,
        tokenFile: String? = nil,
        tokenProbeModel: String? = nil,
        status: AccountStatus? = nil,
        expiresAt: AccountExpiry? = nil,
        note: String? = nil)
    {
        self.accountKey = accountKey
        self.provider = provider
        self.label = label
        self.source = source
        self.email = email
        self.tokenFile = tokenFile
        self.tokenProbeModel = tokenProbeModel
        self.credentialRef = credentialRef
        self.status = status
        self.expiresAt = expiresAt
        self.note = note
    }
}

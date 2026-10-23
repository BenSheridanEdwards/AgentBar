import Foundation

/// The fork-owned portion of the shared configuration. Credential references are metadata only.
public struct AgentBarConfig: Codable, Sendable {
    public var machine: MachineConfig
    public var accounts: [AccountMapping]
    public var accountPolicy: AccountPolicy

    public static let `default` = AgentBarConfig()

    public init(
        machine: MachineConfig = MachineConfig(),
        accounts: [AccountMapping] = [],
        accountPolicy: AccountPolicy = .default)
    {
        self.machine = machine
        self.accounts = accounts
        self.accountPolicy = accountPolicy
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
    public var credentialRef: CredentialRef?

    public var ref: AccountRef {
        AccountRef(provider: self.provider, source: self.source.kind, opaqueID: self.source.id)
    }

    public init(
        accountKey: AccountKey,
        provider: AccountProvider,
        label: String,
        source: AccountSourceRef,
        credentialRef: CredentialRef? = nil)
    {
        self.accountKey = accountKey
        self.provider = provider
        self.label = label
        self.source = source
        self.credentialRef = credentialRef
    }
}

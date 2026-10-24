import Foundation

extension ProviderConfig {
    /// References stay in the extension payload so older readers preserve or ignore them.
    package var secretRefs: [String: String] {
        get { self.extensionValue(forKey: "secretRefs") ?? [:] }
        set { self.setExtensionValue(newValue.isEmpty ? nil : newValue, forKey: "secretRefs") }
    }
}

/// The only config fields the secret store may read or write. A reference cannot cross provider boundaries.
enum ConfigSecretField: Hashable {
    case apiKey, secretKey, cookieHeader, region
    case pluginSecret(String)
    case tokenAccount(UUID)

    var key: String {
        switch self {
        case .apiKey: "apiKey"
        case .secretKey: "secretKey"
        case .cookieHeader: "cookieHeader"
        case .region: "region"
        case let .pluginSecret(name): "pluginSecrets.\(name)"
        case let .tokenAccount(id): "tokenAccounts.\(id.uuidString)"
        }
    }

    func account(in provider: ProviderConfig) -> String {
        let suffix: String = switch self {
        case let .pluginSecret(name): "pluginSecret/\(name)"
        case let .tokenAccount(id): "tokenAccount/\(id.uuidString)"
        default: self.key
        }
        return "\(provider.id.rawValue)/\(suffix)"
    }

    func path(in provider: ProviderConfig) -> String {
        "providers.\(provider.id.rawValue).\(self.key)"
    }

    static func fields(in provider: ProviderConfig) -> [Self] {
        var fields: [Self] = [.apiKey, .secretKey, .cookieHeader]
        // Provider-specific by design: StepFun alone stores its access/refresh token pair in region (H5/J1).
        if provider.id == UsageProvider.stepfun.instanceID { fields.append(.region) }
        var pluginNames = Set(provider.pluginSecrets?.keys.map(\.self) ?? [])
        for key in provider.secretRefs.keys where key.hasPrefix("pluginSecrets.") {
            pluginNames.insert(String(key.dropFirst("pluginSecrets.".count)))
        }
        fields += pluginNames.sorted().map(Self.pluginSecret)
        fields += (provider.tokenAccounts?.accounts ?? []).map { .tokenAccount($0.id) }
        return fields
    }

    func value(in provider: ProviderConfig) -> String? {
        switch self {
        case .apiKey: provider.apiKey
        case .secretKey: provider.secretKey
        case .cookieHeader: provider.cookieHeader
        case .region: provider.region
        case let .pluginSecret(name): provider.pluginSecrets?[name]
        case let .tokenAccount(id): provider.tokenAccounts?.accounts.first { $0.id == id }?.token
        }
    }

    func set(_ value: String?, in provider: inout ProviderConfig) {
        switch self {
        case .apiKey: provider.apiKey = value
        case .secretKey: provider.secretKey = value
        case .cookieHeader: provider.cookieHeader = value
        case .region: provider.region = value
        case let .pluginSecret(name):
            var secrets = provider.pluginSecrets ?? [:]
            secrets[name] = value
            provider.pluginSecrets = secrets.isEmpty ? nil : secrets
        case let .tokenAccount(id):
            guard let data = provider.tokenAccounts else { return }
            provider.tokenAccounts = ProviderTokenAccountData(
                version: data.version,
                accounts: data.accounts.map { $0.id == id ? $0.replacingSecret(value ?? "") : $0 },
                activeIndex: data.activeIndex)
        }
    }
}

extension ProviderTokenAccount {
    fileprivate func replacingSecret(_ token: String) -> Self {
        Self(
            id: self.id,
            label: self.label,
            token: token,
            addedAt: self.addedAt,
            lastUsed: self.lastUsed,
            externalIdentifier: self.externalIdentifier,
            usageScope: self.usageScope,
            organizationID: self.organizationID,
            workspaceID: self.workspaceID,
            claudeConfigDirectory: self.claudeConfigDirectory,
            seatCreditEntitlement: self.seatCreditEntitlement,
            modelRateLimits: self.modelRateLimits)
    }
}

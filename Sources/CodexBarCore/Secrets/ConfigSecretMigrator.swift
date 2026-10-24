import Foundation

/// A migration preview contains metadata only, never credential values.
package struct SecretMove: Codable, Equatable, Sendable {
    package let path: String
    package let account: String
}

package struct SecretMigrationReport: Codable, Equatable, Sendable {
    package let moved: [String]
    package let kept: [String]
    package let failed: [String]
}

package enum ConfigSecretMigrator {
    package static func plan(_ config: CodexBarConfig) -> [SecretMove] {
        let known: [SecretMove] = config.providers.flatMap { provider in
            ConfigSecretField.fields(in: provider).compactMap { field in
                guard let value = field.value(in: provider), !value.isEmpty else { return nil }
                return SecretMove(path: field.path(in: provider), account: field.account(in: provider))
            }
        }
        return known + ConfigOpaqueSecrets.plan(config)
    }

    /// Each field is removed only after a verified write. The file transaction decides whether to publish this result.
    package static func apply(
        _ config: CodexBarConfig,
        store: (any ConfigSecretStoring)?) -> (config: CodexBarConfig, report: SecretMigrationReport)
    {
        var result = self.dehydrate(config, store: store)
        if result.report.failed.isEmpty { result.config.secretStorage = .keychain }
        return result
    }

    static func dehydrate(
        _ config: CodexBarConfig,
        store: (any ConfigSecretStoring)?) -> (config: CodexBarConfig, report: SecretMigrationReport)
    {
        let duplicatePaths = self.duplicateProviderPaths(config)
        guard duplicatePaths.isEmpty else {
            let paths = Array(Set(self.plan(config).map(\.path))).sorted()
            return (config, SecretMigrationReport(moved: [], kept: paths, failed: duplicatePaths))
        }
        var result = self.prepareForEncoding(config)
        var moved: [String] = []
        var failed: [String] = []
        for index in result.providers.indices {
            var provider = result.providers[index]
            for field in ConfigSecretField.fields(in: provider) {
                guard let value = field.value(in: provider), !value.isEmpty else { continue }
                let path = field.path(in: provider)
                let account = field.account(in: provider)
                do {
                    guard let store else { throw ConfigSecretStoreError.unavailable }
                    try store.write(value, account: account)
                    guard try store.read(account: account) == value else {
                        throw ConfigSecretStoreError.unavailable
                    }
                    provider.secretRefs[field.key] = account
                    field.set(nil, in: &provider)
                    moved.append(path)
                } catch {
                    // A stale reference must not shadow an edited plaintext value after a failed save.
                    provider.secretRefs[field.key] = nil
                    failed.append(path)
                }
            }
            result.providers[index] = provider
        }
        let opaque = ConfigOpaqueSecrets.dehydrate(result, store: store)
        result = opaque.config
        result.hydratedSecretPaths = []
        return (result, SecretMigrationReport(
            moved: moved + opaque.report.moved,
            kept: failed + opaque.report.kept,
            failed: failed + opaque.report.failed))
    }

    /// Encoding is pure. Only a value successfully hydrated in this snapshot can be explicitly cleared.
    static func prepareForEncoding(_ config: CodexBarConfig) -> CodexBarConfig {
        var result = config
        for index in result.providers.indices {
            var provider = result.providers[index]
            let fields = ConfigSecretField.fields(in: provider)
            for key in provider.secretRefs.keys {
                let path = "providers.\(provider.id.rawValue).\(key)"
                guard result.hydratedSecretPaths.contains(path) else { continue }
                let value = fields.first { $0.key == key }?.value(in: provider)
                if value == nil || value?.isEmpty == true { provider.secretRefs[key] = nil }
            }
            result.providers[index] = provider
        }
        return result
    }

    private static func duplicateProviderPaths(_ config: CodexBarConfig) -> [String] {
        var ids = config.providers.map(\.id.rawValue)
        for entry in config.opaqueSecretProviders {
            if let values = try? OpaqueConfigJSON.objectValues(in: entry.data),
               let data = values["id"], let id = try? JSONDecoder().decode(ProviderInstanceID.self, from: data)
            {
                ids.append(id.rawValue)
            }
        }
        let duplicates = Set(Dictionary(grouping: ids, by: { $0 }).filter { $0.value.count > 1 }.keys)
        let duplicatePaths = duplicates.sorted().flatMap { id in
            let paths = self.plan(config).map(\.path).filter { $0.hasPrefix("providers.\(id).") }
            return paths.isEmpty ? ["providers.\(id)"] : Array(Set(paths)).sorted()
        }
        let moves = Dictionary(grouping: self.plan(config).filter { !$0.account.isEmpty }, by: \.account)
        let repeatedAccounts = moves.values.filter { $0.count > 1 }.flatMap { $0.map(\.path) }
        let repeatedTokenIDs = config.providers.flatMap { provider in
            let accounts = Dictionary(grouping: provider.tokenAccounts?.accounts ?? [], by: \.id)
            return accounts.filter { $0.value.count > 1 }.keys.map {
                ConfigSecretField.tokenAccount($0).path(in: provider)
            }
        }
        return Array(Set(duplicatePaths + repeatedAccounts + repeatedTokenIDs)).sorted()
    }

    static func hydrate(_ config: CodexBarConfig, store: (any ConfigSecretStoring)?) -> CodexBarConfig {
        var result = config
        for index in result.providers.indices {
            var provider = result.providers[index]
            for field in ConfigSecretField.fields(in: provider) {
                guard let reference = provider.secretRefs[field.key] else { continue }
                // References are authoritative even when the item is missing, denied, or malformed.
                field.set(nil, in: &provider)
                let value: String? = if reference == field.account(in: provider), let store {
                    try? store.read(account: reference)
                } else {
                    nil
                }
                if let value, !value.isEmpty {
                    field.set(value, in: &provider)
                    result.hydratedSecretPaths.insert(field.path(in: provider))
                } else {
                    result.recordLoadIssue("missing-secret:\(field.path(in: provider))")
                }
            }
            result.providers[index] = provider
        }
        return ConfigOpaqueSecrets.hydrate(result, store: store)
    }
}

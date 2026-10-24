import Foundation

/// Unavailable plugins retain opaque JSON. Move only the common secret fields without decoding other values.
enum ConfigOpaqueSecrets {
    static func plan(_ config: CodexBarConfig) -> [SecretMove] {
        config.opaqueSecretProviders.flatMap { entry -> [SecretMove] in
            do {
                guard try self.hasSecretFields(entry.data) else { return [] }
                let record = try Record(data: entry.data)
                return try record.fields.compactMap { field in
                    guard let value = try record.value(field), !value.isEmpty else { return nil }
                    return SecretMove(path: record.path(field), account: record.account(field))
                }
            } catch {
                return [SecretMove(path: self.blockedPath(entry.index), account: "")]
            }
        }
    }

    static func dehydrate(
        _ config: CodexBarConfig,
        store: (any ConfigSecretStoring)?) -> (config: CodexBarConfig, report: SecretMigrationReport)
    {
        var result = config
        var moved: [String] = []
        var failed: [String] = []
        for entry in config.opaqueSecretProviders {
            do {
                guard try self.hasSecretFields(entry.data) else { continue }
                var record = try Record(data: entry.data)
                // Validate the whole shape before any secret store writes.
                let values = try record.fields.map { try record.value($0) }
                var changed = false
                for (field, value) in zip(record.fields, values) {
                    guard let value, !value.isEmpty else { continue }
                    let path = record.path(field)
                    let account = record.account(field)
                    do {
                        guard let store else { throw ConfigSecretStoreError.unavailable }
                        try store.write(value, account: account)
                        guard try store.read(account: account) == value else {
                            throw ConfigSecretStoreError.unavailable
                        }
                        record.refs[field.key] = account
                        try record.set(nil, field: field)
                        moved.append(path)
                    } catch {
                        record.refs[field.key] = nil
                        failed.append(path)
                    }
                    changed = true
                }
                if changed { try result.replaceOpaqueSecretProvider(at: entry.index, data: record.encoded()) }
            } catch {
                failed.append(self.blockedPath(entry.index))
            }
        }
        return (result, SecretMigrationReport(moved: moved, kept: failed, failed: failed))
    }

    static func hydrate(_ config: CodexBarConfig, store: (any ConfigSecretStoring)?) -> CodexBarConfig {
        var result = config
        for entry in config.opaqueSecretProviders {
            do {
                guard try OpaqueConfigJSON.objectValues(in: entry.data)["secretRefs"] != nil else { continue }
                var record = try Record(data: entry.data)
                for field in record.fields {
                    guard let reference = record.refs[field.key] else { continue }
                    let value: String? = if reference == record.account(field), let store {
                        try? store.read(account: reference)
                    } else {
                        nil
                    }
                    try record.set(value?.isEmpty == false ? value : nil, field: field)
                    if value?.isEmpty != false {
                        result.recordLoadIssue("missing-secret:\(record.path(field))")
                    } else {
                        result.hydratedSecretPaths.insert(record.path(field))
                    }
                }
                if !record.refs.isEmpty {
                    try result.replaceOpaqueSecretProvider(at: entry.index, data: record.encoded())
                }
            } catch {
                result.recordLoadIssue("missing-secret:\(self.blockedPath(entry.index))")
            }
        }
        return result
    }

    private static func blockedPath(_ index: Int) -> String {
        "providers[opaque-\(index)].secret"
    }

    private static func hasSecretFields(_ data: Data) throws -> Bool {
        let values = try OpaqueConfigJSON.objectValues(in: data)
        return ["apiKey", "secretKey", "cookieHeader", "pluginSecrets", "tokenAccounts", "secretRefs"]
            .contains { values[$0] != nil }
    }

    private enum Field {
        case scalar(String)
        case plugin(String)
        case token(Int, UUID)

        var key: String {
            switch self {
            case let .scalar(name): name
            case let .plugin(name): "pluginSecrets.\(name)"
            case let .token(_, id): "tokenAccounts.\(id.uuidString)"
            }
        }

        var accountSuffix: String {
            switch self {
            case let .scalar(name): name
            case let .plugin(name): "pluginSecret/\(name)"
            case let .token(_, id): "tokenAccount/\(id.uuidString)"
            }
        }
    }

    private struct Record {
        let id: ProviderInstanceID
        var values: [String: Data]
        var refs: [String: String]
        var plugins: [String: Data]?
        var tokens: [String: Data]?
        var tokenAccounts: [[String: Data]] = []
        var fields: [Field] = [.scalar("apiKey"), .scalar("secretKey"), .scalar("cookieHeader")]

        init(data: Data) throws {
            self.values = try OpaqueConfigJSON.objectValues(in: data)
            guard let rawID = self.values["id"],
                  let id = try? JSONDecoder().decode(ProviderInstanceID.self, from: rawID)
            else { throw ConfigSecretStoreError.unavailable }
            self.id = id
            self.refs = try self.values["secretRefs"].map {
                try JSONDecoder().decode([String: String]?.self, from: $0) ?? [:]
            } ?? [:]
            if let data = self.values["pluginSecrets"], data != Data("null".utf8) {
                self.plugins = try OpaqueConfigJSON.objectValues(in: data)
            }
            var names = Set(self.plugins?.keys.map(\.self) ?? [])
            for key in self.refs.keys where key.hasPrefix("pluginSecrets.") {
                names.insert(String(key.dropFirst("pluginSecrets.".count)))
            }
            guard names.allSatisfy(Self.validPluginKey) else { throw ConfigSecretStoreError.unavailable }
            self.fields += names.sorted().map(Field.plugin)
            if let data = self.values["tokenAccounts"], data != Data("null".utf8) {
                self.tokens = try OpaqueConfigJSON.objectValues(in: data)
                guard let accounts = self.tokens?["accounts"] else { throw ConfigSecretStoreError.unavailable }
                self.tokenAccounts = try Self.array(accounts).map { try OpaqueConfigJSON.objectValues(in: $0) }
                var seen: Set<UUID> = []
                for (index, account) in self.tokenAccounts.enumerated() {
                    guard let data = account["id"],
                          let id = try? JSONDecoder().decode(UUID.self, from: data), seen.insert(id).inserted,
                          let token = account["token"], (try? JSONDecoder().decode(String.self, from: token)) != nil
                    else { throw ConfigSecretStoreError.unavailable }
                    self.fields.append(.token(index, id))
                }
            }
            let keys = Set(self.fields.map(\.key))
            guard self.refs.keys.allSatisfy(keys.contains) else { throw ConfigSecretStoreError.unavailable }
            _ = try self.fields.map { try self.value($0) }
        }

        func path(_ field: Field) -> String { "providers.\(self.id.rawValue).\(field.key)" }
        func account(_ field: Field) -> String { "\(self.id.rawValue)/\(field.accountSuffix)" }

        func value(_ field: Field) throws -> String? {
            let data: Data? = switch field {
            case let .scalar(name): self.values[name]
            case let .plugin(name): self.plugins?[name]
            case let .token(index, _): self.tokenAccounts[index]["token"]
            }
            return try data.flatMap { try JSONDecoder().decode(String?.self, from: $0) }
        }

        mutating func set(_ value: String?, field: Field) throws {
            let data = try value.map { try JSONEncoder().encode($0) }
            switch field {
            case let .scalar(name): self.values[name] = data
            case let .plugin(name):
                var plugins = self.plugins ?? [:]
                plugins[name] = data
                self.plugins = plugins.isEmpty ? nil : plugins
            case let .token(index, _): self.tokenAccounts[index]["token"] = data ?? Data(#""""#.utf8)
            }
        }

        func encoded() throws -> Data {
            var values = self.values
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            values["secretRefs"] = self.refs.isEmpty ? nil : try encoder.encode(self.refs)
            if self.values["pluginSecrets"] != nil || self.plugins != nil {
                values["pluginSecrets"] = try self.plugins.map(OpaqueConfigJSON.objectData)
            }
            if var tokens = self.tokens {
                tokens["accounts"] = try Self.arrayData(self.tokenAccounts.map(OpaqueConfigJSON.objectData))
                values["tokenAccounts"] = try OpaqueConfigJSON.objectData(tokens)
            }
            return try OpaqueConfigJSON.objectData(values)
        }

        private static func validPluginKey(_ name: String) -> Bool {
            (1...64).contains(name.utf8.count) && name.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                    || [45, 46, 95].contains($0)
            }
        }

        private static func array(_ data: Data) throws -> [Data] {
            var wrapped = Data(#"{"providers":"#.utf8)
            wrapped.append(data)
            wrapped.append(Data("}".utf8))
            return try OpaqueConfigJSON.providers(in: wrapped).entries.map { wrapped.subdata(in: $0) }
        }

        private static func arrayData(_ values: [Data]) -> Data {
            var data = Data("[".utf8)
            for (index, value) in values.enumerated() {
                if index > 0 { data.append(Data(",".utf8)) }
                data.append(value)
            }
            data.append(Data("]".utf8))
            return data
        }
    }
}

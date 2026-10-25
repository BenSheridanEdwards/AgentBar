import Foundation

extension ConfigParser {
    /// Explicit empty lists opt in to all providers. Invalid lists retain the safe default.
    mutating func excludedProviders(_ value: ConfigJSON, path: String) -> [AccountProvider] {
        guard case let .array(values) = value else {
            self.issue(path, .invalidType, "Expected a list of provider ids; using the default exclusion.")
            return [.grok]
        }
        if values.isEmpty { return [] }
        var seen: Set<AccountProvider> = []
        let providers = values.enumerated().compactMap { index, value -> AccountProvider? in
            guard let provider = self.enumValue(value, as: AccountProvider.self, path: "\(path)[\(index)]") else {
                return nil
            }
            guard seen.insert(provider).inserted else {
                self.issue("\(path)[\(index)]", .duplicateEntry, "Duplicate excluded provider; ignoring it.")
                return nil
            }
            return provider
        }
        return providers.isEmpty ? [.grok] : providers
    }
}

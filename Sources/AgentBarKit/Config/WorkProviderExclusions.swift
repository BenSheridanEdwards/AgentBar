import Foundation

extension ConfigParser {
    /// Missing and empty lists allow all providers. Invalid lists retain the fail-closed Grok exclusion.
    mutating func excludedProviders(_ value: ConfigJSON, path: String) -> [AccountProvider] {
        guard case let .array(values) = value else {
            self.issue(path, .invalidType, "Expected a list of provider ids; using the fail-closed Grok exclusion.")
            // Provider-specific by design: malformed exclusions still exclude Grok, independently of the allowed
            // default.
            return [.grok]
        }
        if values.isEmpty { return [] }
        var seen: Set<AccountProvider> = []
        var hasInvalidEntry = false
        var providers = values.enumerated().compactMap { index, value -> AccountProvider? in
            guard let provider = self.enumValue(value, as: AccountProvider.self, path: "\(path)[\(index)]") else {
                hasInvalidEntry = true
                return nil
            }
            guard seen.insert(provider).inserted else {
                self.issue("\(path)[\(index)]", .duplicateEntry, "Duplicate excluded provider; ignoring it.")
                return nil
            }
            return provider
        }
        // Provider-specific by design: invalid entries still exclude Grok alongside any valid exclusions.
        if hasInvalidEntry, seen.insert(.grok).inserted {
            providers.append(.grok)
        }
        return providers
    }
}

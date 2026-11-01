import Foundation

extension ConfigParser {
    /// Loaded configs always exclude Grok, including empty and invalid exclusion lists.
    mutating func excludedProviders(_ value: ConfigJSON, path: String) -> [AccountProvider] {
        guard case let .array(values) = value else {
            self.issue(path, .invalidType, "Expected a list of provider ids; using the fail-closed Grok exclusion.")
            // Provider-specific by design: malformed exclusions still exclude Grok, whatever the default.
            return [.grok]
        }
        var seen: Set<AccountProvider> = []
        var providers = values.enumerated().compactMap { index, value -> AccountProvider? in
            guard let provider = self.enumValue(value, as: AccountProvider.self, path: "\(path)[\(index)]") else {
                return nil
            }
            guard seen.insert(provider).inserted else {
                self.issue("\(path)[\(index)]", .duplicateEntry, "Duplicate excluded provider; ignoring it.")
                return nil
            }
            return provider
        }
        // Provider-specific by design: loaded configs reserve Grok for Grok Bot.
        if seen.insert(.grok).inserted {
            providers.append(.grok)
        }
        return providers
    }
}

import Foundation

/// Validates query syntax before any service or config access; error details never echo input values.
struct APIQuery: Sendable {
    let role: AgentRole?
    let provider: AccountProvider?
    let agent: AgentID?
    let current: AccountKey?
    let include: Set<UsageInclude>
    let includeStale: Bool
    let hasCursor: Bool

    init(_ pairs: [(String, String?)], allowed: Set<String>) throws(AgentBarServiceError) {
        guard pairs.count <= 16 else { throw .invalidRequest(field: "query", code: "too-many") }
        var values: [String: String] = [:]
        for (key, value) in pairs {
            guard key.utf8.count <= 32, let value, !value.isEmpty, value.utf8.count <= 1024,
                  allowed.contains(key), values[key] == nil
            else { throw .invalidRequest(field: "query", code: "invalid-parameter") }
            values[key] = value
        }
        self.role = try Self.typed(values["role"], field: "role", parse: AgentRole.init(rawValue:))
        self.provider = try Self.typed(values["provider"], field: "provider", parse: AccountProvider.init(rawValue:))
        self.agent = try Self.typed(values["agent"], field: "agent", parse: AgentID.init(rawValue:))
        self.current = try Self.typed(values["current"], field: "current", parse: AccountKey.init(rawValue:))
        var include: Set<UsageInclude> = []
        if let raw = values["include"] {
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                guard let value = UsageInclude(rawValue: String(part)) else {
                    throw .invalidRequest(field: "include", code: "invalid-value")
                }
                include.insert(value)
            }
        }
        self.include = include
        if let raw = values["includeStale"] {
            guard raw == "true" || raw == "false" else {
                throw .invalidRequest(field: "includeStale", code: "invalid-value")
            }
            self.includeStale = raw == "true"
        } else {
            self.includeStale = false
        }
        self.hasCursor = values["since"] != nil
    }

    private static func typed<T>(
        _ raw: String?, field: String, parse: (String) -> T?) throws(AgentBarServiceError) -> T?
    {
        guard let raw else { return nil }
        guard let result = parse(raw) else { throw .invalidRequest(field: field, code: "invalid-value") }
        return result
    }
}

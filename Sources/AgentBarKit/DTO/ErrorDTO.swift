import Foundation

public struct ErrorDTO: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let error: String
    public let detail: String?
    public let requiredScope: String?
    public let retryAfter: Date?

    public init(error: String, detail: String? = nil, requiredScope: String? = nil, retryAfter: Date? = nil) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.error = error
        self.detail = detail
        self.requiredScope = requiredScope
        self.retryAfter = retryAfter
    }
}

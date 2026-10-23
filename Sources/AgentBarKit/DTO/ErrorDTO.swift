import Foundation

public struct ErrorDTO: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let error: String
    public let detail: String?

    public init(error: String, detail: String? = nil) {
        self.schemaVersion = AgentBarKit.schemaVersion
        self.error = error
        self.detail = detail
    }
}

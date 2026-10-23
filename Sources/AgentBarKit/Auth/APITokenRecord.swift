import Foundation

public struct APITokenRecord: Codable, Hashable, Sendable {
    public let name: String
    public let digest: APITokenDigest
    public let scopes: Set<APIScope>
    public let createdAt: Date
    public let expiresAt: Date?

    public init(
        name: String,
        digest: APITokenDigest,
        scopes: Set<APIScope>,
        createdAt: Date,
        expiresAt: Date? = nil)
    {
        self.name = name
        self.digest = digest
        self.scopes = scopes
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

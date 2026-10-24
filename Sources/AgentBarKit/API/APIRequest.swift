import Foundation

/// Transport-neutral request. Query pairs preserve duplicates for strict validation.
public struct APIRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [(String, String?)]
    public var authorization: String?
    public var contentType: String?
    public var origin: String?
    public var host: String?
    public var ifNoneMatch: String?
    public var body: Data
    public var remoteKey: String

    public init(
        method: String = "GET",
        path: String,
        query: [(String, String?)] = [],
        authorization: String? = nil,
        contentType: String? = nil,
        origin: String? = nil,
        host: String? = nil,
        ifNoneMatch: String? = nil,
        body: Data = Data(),
        remoteKey: String = "unknown")
    {
        self.method = method
        self.path = path
        self.query = query
        self.authorization = authorization
        self.contentType = contentType
        self.origin = origin
        self.host = host
        self.ifNoneMatch = ifNoneMatch
        self.body = body
        self.remoteKey = remoteKey
    }
}

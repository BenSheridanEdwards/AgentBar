import Foundation

public struct APIResponse: Sendable {
    public var status: Int
    public var body: Data
    public var contentType: String
    public var headers: [(String, String)]

    public init(
        status: Int,
        body: Data = Data(),
        contentType: String = "application/json; charset=utf-8",
        headers: [(String, String)] = [])
    {
        self.status = status
        self.body = body
        self.contentType = contentType
        self.headers = headers
    }

    public static func json(
        _ value: some Encodable,
        status: Int = 200,
        headers: [(String, String)] = [],
        policy: AgentBarRedaction.Policy = .standard) -> Self
    {
        do {
            return try Self(status: status, body: AgentBarJSON.encodeRedacted(value, policy: policy), headers: headers)
        } catch {
            return Self(status: 500, body: Data(#"{"schemaVersion":1,"error":"internal-error"}"#.utf8))
        }
    }

    public static func error(
        status: Int,
        code: String,
        detail: String? = nil,
        requiredScope: String? = nil,
        headers: [(String, String)] = []) -> Self
    {
        self.json(ErrorDTO(error: code, detail: detail, requiredScope: requiredScope), status: status, headers: headers)
    }
}

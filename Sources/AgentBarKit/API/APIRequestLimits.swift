/// Shared structural limits; each transport supplies its own total body cap.
public enum APIRequestLimits {
    public static let maxBodyBytes = 64 * 1024
    public static let maxDepth = 6
    public static let maxStringBytes = 48 * 1024
}

public struct StrictShape: Sendable {
    let objects: [String: Set<String>]

    /// The empty path describes the root object; nested paths use dot-separated field names.
    public init(objects: [String: Set<String>]) {
        self.objects = objects
    }
}

public protocol StrictRequest: Decodable, Sendable {
    static var shape: StrictShape { get }
    func validateRequest() throws(AgentBarServiceError)
}

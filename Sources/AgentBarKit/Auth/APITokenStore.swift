import Foundation

public protocol APITokenStore: Sendable {
    func loadRecords() throws -> [APITokenRecord]
}

public struct InMemoryAPITokenStore: APITokenStore {
    private let records: [APITokenRecord]

    public init(records: [APITokenRecord]) {
        self.records = records
    }

    public func loadRecords() -> [APITokenRecord] {
        self.records
    }
}

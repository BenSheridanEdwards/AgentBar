import Foundation

public protocol FloorLatchStoring: Sendable {
    func load() async -> [AccountKey: FloorLatch]
    func save(_ latches: [AccountKey: FloorLatch]) async
    /// Read, update and persist as one operation, under the process-shared lock for file stores.
    func mutate(
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) async -> [AccountKey: FloorLatch]
}

public actor InMemoryFloorLatchStore: FloorLatchStoring {
    private var latches: [AccountKey: FloorLatch]

    public init(latches: [AccountKey: FloorLatch] = [:]) {
        self.latches = latches
    }

    public func load() -> [AccountKey: FloorLatch] { self.latches }

    public func save(_ latches: [AccountKey: FloorLatch]) {
        self.latches = latches
    }

    public func mutate(
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]
    {
        self.latches = body(self.latches)
        return self.latches
    }
}

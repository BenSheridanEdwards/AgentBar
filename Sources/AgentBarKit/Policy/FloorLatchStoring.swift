import Foundation

public protocol FloorLatchStoring: Sendable {
    func load() async -> [AccountKey: FloorLatch]
    func save(_ latches: [AccountKey: FloorLatch]) async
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
}

import Foundation

public struct FloorLatchMutation: Sendable {
    /// The proposed state; persisted is false when the store could not commit it.
    public let latches: [AccountKey: FloorLatch]
    public let persisted: Bool

    public init(latches: [AccountKey: FloorLatch], persisted: Bool) {
        self.latches = latches
        self.persisted = persisted
    }
}

public protocol FloorLatchStoring: Sendable {
    func load() async -> [AccountKey: FloorLatch]
    func save(_ latches: [AccountKey: FloorLatch]) async
    /// Read, update and persist as one operation, under the process-shared lock for file stores.
    func mutate(
        timeout: Duration,
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) async -> FloorLatchMutation
}

extension FloorLatchStoring {
    public func mutate(
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) async -> FloorLatchMutation
    {
        await self.mutate(timeout: .milliseconds(500), body)
    }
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
        timeout: Duration,
        _ body: @Sendable ([AccountKey: FloorLatch]) -> [AccountKey: FloorLatch]) -> FloorLatchMutation
    {
        self.latches = body(self.latches)
        return FloorLatchMutation(latches: self.latches, persisted: true)
    }
}

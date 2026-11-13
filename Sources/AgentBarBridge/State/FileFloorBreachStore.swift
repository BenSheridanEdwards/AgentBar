import AgentBarKit
import Foundation

public struct FileFloorBreachStore: Sendable {
    private let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    private func read() throws -> FloorBreachState {
        guard let data = try PrivateFile.read(at: self.fileURL) else { return FloorBreachState() }
        let state = try AgentBarJSON.decoder().decode(FloorBreachState.self, from: data)
        guard state.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }

    public func claimUnnotified(now: Date) async throws -> [FloorBreach] {
        try await self.mutate { (state: inout FloorBreachState) in
            let indices = state.breaches.indices.filter { state.breaches[$0].notifiedAt == nil }
            for index in indices {
                state.breaches[index].notifiedAt = now
            }
            return indices.map { state.breaches[$0] }
        }
    }

    public func load() async throws -> FloorBreachState { try await self.mutate(persist: false) { $0 } }
    public func mutate(
        _ update: @escaping @Sendable (FloorBreachState) -> FloorBreachState) async throws -> FloorBreachState
    {
        try await self.mutate { (state: inout FloorBreachState) in
            state = update(state)
            return state
        }
    }

    private func mutate<T: Sendable>(
        persist: Bool = true,
        _ update: @escaping @Sendable (inout FloorBreachState) -> T) async throws -> T
    {
        let result: Result<T, any Error> = try await FileSwitchLock(
            fileURL: self.fileURL.appendingPathExtension("lock")).withLock(timeout: .milliseconds(500)) {
                Result {
                    var state = try self.read()
                    let result = update(&state)
                    if persist { try PrivateFile.write(AgentBarJSON.encoder().encode(state), to: self.fileURL) }
                    return result
                }
            }
        return try result.get()
    }
}

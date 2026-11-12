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

    public func load() async throws -> FloorBreachState { try await self.mutate() }
    public func mutate(
        _ update: (@Sendable (FloorBreachState) -> FloorBreachState)? = nil) async throws -> FloorBreachState
    {
        let result: Result<FloorBreachState, any Error> = try await FileSwitchLock(
            fileURL: self.fileURL.appendingPathExtension("lock")).withLock(timeout: .milliseconds(500)) {
                Result {
                    let state = try self.read()
                    guard let update else { return state }
                    let next = update(state)
                    try PrivateFile.write(AgentBarJSON.encoder().encode(next), to: self.fileURL)
                    return next
                }
            }
        return try result.get()
    }
}

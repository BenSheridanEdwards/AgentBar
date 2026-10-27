import AgentBarKit
import Foundation

/// A live child record, separate from completed history. Its nonce must also match the child's environment.
public struct ActiveStepRun: Codable, Sendable {
    public let id: String
    public let pid: Int32
    public let accountKey: AccountKey
    public let provider: AccountProvider

    public init(id: String, pid: Int32, accountKey: AccountKey, provider: AccountProvider) {
        self.id = id
        self.pid = pid
        self.accountKey = accountKey
        self.provider = provider
    }
}

extension FileStepRunStore {
    public func saveActive(_ run: ActiveStepRun) async throws {
        guard UUID(uuidString: run.id) != nil, run.pid > 1 else { throw PrivateFile.Failure.unavailable }
        try PrivateFile.write(AgentBarJSON.encoder().encode(run), to: self.activeURL(id: run.id))
    }

    public func removeActive(id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw PrivateFile.Failure.unavailable }
        try PrivateFile.remove(at: self.activeURL(id: id))
    }

    public func active() throws -> [ActiveStepRun] {
        guard let directories = try? FileManager.default.contentsOfDirectory(
            at: self.paths.runs,
            includingPropertiesForKeys: nil) else { return [] }
        return directories.compactMap { directory in
            guard UUID(uuidString: directory.lastPathComponent) != nil,
                  let data = try? PrivateFile.read(
                      at: directory.appendingPathComponent("active.json"),
                      maxBytes: 16384,
                      strictPermissions: true),
                  let run = try? AgentBarJSON.decoder().decode(ActiveStepRun.self, from: data),
                  run.id == directory.lastPathComponent, run.pid > 1 else { return nil }
            return run
        }
    }

    private func activeURL(id: String) -> URL {
        self.paths.runs.appendingPathComponent(id).appendingPathComponent("active.json")
    }
}

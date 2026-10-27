import AgentBarKit
import CodexBarCore
import Foundation

public struct FilePostCheckStore: PostCheckStoring {
    private struct Document: Codable {
        let schemaVersion: Int
        let checks: [PendingPostCheck]
    }

    private let fileURL: URL
    private let lock: FileSwitchLock
    private let lockTimeout: Duration
    private let diagnostic: @Sendable (String) -> Void

    public init(
        fileURL: URL,
        lockTimeout: Duration = .milliseconds(500),
        diagnostic: @escaping @Sendable (String) -> Void = { _ in
            CodexBarLog.logger("switching").warning("Agent Bar post-check state is unavailable")
        })
    {
        self.fileURL = fileURL
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.lockTimeout = lockTimeout
        self.diagnostic = diagnostic
    }

    public func load() async -> [PendingPostCheck] {
        do {
            return try self.read()
        } catch {
            self.diagnostic("post-check-store-unavailable")
            return []
        }
    }

    public func save(_ checks: [PendingPostCheck]) async {
        await self.mutate { _ in (checks, ()) }
    }

    /// The nonthrowing protocol makes persistence best-effort. On lock/read failure the body is
    /// evaluated once with empty state and its update is discarded; write failures preserve its result.
    public func mutate<T: Sendable>(
        _ body: @Sendable ([PendingPostCheck]) -> ([PendingPostCheck], T)) async -> T
    {
        do {
            return try await self.lock.withSwitchLock(timeout: self.lockTimeout) { () throws(SwitchRefusal) in
                let checks: [PendingPostCheck]
                do {
                    checks = try self.read()
                } catch {
                    self.diagnostic("post-check-store-unavailable")
                    return body([]).1
                }
                let (updated, result) = body(checks)
                do {
                    let document = Document(schemaVersion: 1, checks: updated)
                    try PrivateFile.write(AgentBarJSON.encoder().encode(document), to: self.fileURL)
                } catch {
                    self.diagnostic("post-check-store-unavailable")
                }
                return result
            }
        } catch {
            self.diagnostic("post-check-store-unavailable")
            return body([]).1
        }
    }

    private func read() throws -> [PendingPostCheck] {
        guard let data = try PrivateFile.read(at: self.fileURL) else { return [] }
        let document = try AgentBarJSON.decoder().decode(Document.self, from: data)
        return document.schemaVersion == 1 ? document.checks : []
    }
}

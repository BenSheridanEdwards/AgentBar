import AgentBarKit
import CodexBarCore
import Foundation

/// A last-writer-wins snapshot. Failed reads are advisory; they never expose partial state.
public struct FileFloorLatchStore: FloorLatchStoring {
    private struct Document: Codable {
        let schemaVersion: Int
        let latches: [FloorLatch]
    }

    private let fileURL: URL
    private let lock: FileSwitchLock
    private let diagnostic: @Sendable (String) -> Void

    public init(
        fileURL: URL,
        diagnostic: @escaping @Sendable (String) -> Void = { _ in
            CodexBarLog.logger("switching").warning("Agent Bar floor latch state is unavailable")
        })
    {
        self.fileURL = fileURL
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.diagnostic = diagnostic
    }

    public func load() async -> [AccountKey: FloorLatch] {
        do {
            guard let data = try PrivateFile.read(at: self.fileURL) else { return [:] }
            let document = try AgentBarJSON.decoder().decode(Document.self, from: data)
            guard document.schemaVersion == 1 else { return [:] }
            // Malformed duplicate entries cannot trap the process; the last entry wins.
            return Dictionary(document.latches.map { ($0.accountKey, $0) }, uniquingKeysWith: { _, latest in latest })
        } catch {
            self.diagnostic("floor-latch-store-unavailable")
            return [:]
        }
    }

    public func save(_ latches: [AccountKey: FloorLatch]) async {
        do {
            try await self.lock.withSwitchLock(timeout: .milliseconds(500)) { () throws(SwitchRefusal) in
                do {
                    let document = Document(
                        schemaVersion: 1,
                        latches: latches.values.sorted { $0.accountKey < $1.accountKey })
                    try PrivateFile.write(AgentBarJSON.encoder().encode(document), to: self.fileURL)
                } catch {
                    self.diagnostic("floor-latch-store-unavailable")
                }
            }
        } catch {
            self.diagnostic("floor-latch-store-unavailable")
        }
    }
}

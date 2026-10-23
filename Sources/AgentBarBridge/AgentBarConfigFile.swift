import AgentBarKit
import CodexBarCore
import Foundation

/// The fork-owned view of the shared config file. The caller supplies the URL resolved by
/// CodexBarConfigStore.defaultURL (including AGENTBAR_CONFIG), or an isolated fixture URL.
public struct AgentBarConfigFile: Sendable {
    public let url: URL
    private let store: CodexBarConfigStore

    public init(url: URL, fileManager: FileManager = .default) {
        self.url = url
        self.store = CodexBarConfigStore(fileURL: url, fileManager: fileManager)
    }

    public static func load(url: URL) throws -> AgentBarConfigLoader.Loaded {
        try Self(url: url).load()
    }

    /// Missing and whitespace-only files have the same defaults as the upstream store, without writing.
    public func load() throws -> AgentBarConfigLoader.Loaded {
        let data: Data
        do {
            data = try Data(contentsOf: self.url)
        } catch CocoaError.fileReadNoSuchFile {
            return AgentBarConfigLoader.validate(.default)
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
            return AgentBarConfigLoader.validate(.default)
        }
        return try AgentBarConfigLoader.decode(data)
    }

    /// Merge edits into the latest file while holding the shared config.json.lock.
    /// Each dictionary value is one encoded JSON value. Untouched entries retain their exact bytes;
    /// removing an entry deletes its key. A thrown error or invalid JSON leaves the file unchanged.
    public func update(_ update: (inout [String: Data]) throws -> Void) throws {
        try self.store.updateRawJSON(update)
    }
}

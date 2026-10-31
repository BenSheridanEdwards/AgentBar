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

    /// Read the annotation change without creating directories, the lock, or the config file.
    public func previewAnnotations(
        key: AccountKey, patch: AccountAnnotationPatch) throws -> AccountAnnotationChange
    {
        try AccountConfigEditor.preflight(patch)
        return try AccountConfigEditor.annotations(
            in: self.accountsJSON(), key: key, patch: patch, applied: false).change
    }

    /// Reread the latest row under the config lock and patch only the requested fields.
    public func applyAnnotations(
        key: AccountKey, patch: AccountAnnotationPatch) throws -> AccountAnnotationChange
    {
        try AccountConfigEditor.preflight(patch)
        var committed: AccountAnnotationChange?
        try self.update { values in
            let result = try AccountConfigEditor.annotations(
                in: values["accounts"], key: key, patch: patch, applied: true)
            if result.change.changed { values["accounts"] = result.accountsJSON }
            committed = result.change
        }
        guard let committed else { throw AccountConfigEditError.malformedAccounts }
        return committed
    }

    public func t3Instances() throws -> (T3InstanceMap, [PolicyIssue]) {
        try T3InstanceMap.parse(self.rawValue("t3Instances"))
    }

    public func previewT3Instance(id: T3InstanceID, target: T3InstanceTarget?) throws -> T3InstanceChange {
        let old = try self.rawValue("t3Instances")
        let edit = try T3InstanceEditor.edit(old, id: id, target: target)
        return T3InstanceChange(id: id, applied: false, changed: old != edit.json, from: edit.before, to: target)
    }

    public func applyT3Instance(id: T3InstanceID, target: T3InstanceTarget?) throws -> T3InstanceChange {
        var change: T3InstanceChange?
        try self.update { values in
            let old = values["t3Instances"]
            let edit = try T3InstanceEditor.edit(old, id: id, target: target)
            change = T3InstanceChange(id: id, applied: true, changed: old != edit.json, from: edit.before, to: target)
            values["t3Instances"] = edit.json
        }
        guard let change else { throw AccountConfigEditError.malformedAccounts }
        return change
    }

    private func accountsJSON() throws -> Data? { try self.rawValue("accounts") }

    private func rawValue(_ key: String) throws -> Data? {
        let data: Data
        do {
            data = try Data(contentsOf: self.url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        if data.allSatisfy(Self.isJSONWhitespace) { return nil }
        return try AccountConfigEditor.value(forKey: key, in: data)
    }

    private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

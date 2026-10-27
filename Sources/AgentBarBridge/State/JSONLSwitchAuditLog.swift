import AgentBarKit
import CodexBarCore
import Foundation

/// Serializes append and rotation across processes without exposing filesystem errors or private paths.
public struct JSONLSwitchAuditLog: SwitchAuditing {
    private let fileURL: URL
    private let lock: FileSwitchLock
    private let maxBytes: Int
    private let keepFiles: Int
    private let lockTimeout: Duration
    private let onFailure: @Sendable () -> Void

    public init(
        fileURL: URL,
        maxBytes: Int = 1_048_576,
        keepFiles: Int = 3,
        lockTimeout: Duration = .milliseconds(500),
        onFailure: @escaping @Sendable () -> Void = {
            CodexBarLog.logger("account-switch-audit").warning("Agent Bar switch audit is unavailable")
        })
    {
        self.fileURL = fileURL
        self.lock = FileSwitchLock(fileURL: fileURL.appendingPathExtension("lock"))
        self.maxBytes = max(1, maxBytes)
        self.keepFiles = max(1, keepFiles)
        self.lockTimeout = lockTimeout
        self.onFailure = onFailure
    }

    public func append(_ record: SwitchAuditRecord) async {
        _ = await self.appendReportingFailure(record)
    }

    /// Returns false when the record could not be written; the completed switch remains successful.
    public func appendReportingFailure(_ record: SwitchAuditRecord) async -> Bool {
        do {
            let data = try AgentBarJSON.encoder().encode(record) + Data([0x0A])
            try await self.lock.withSwitchLock(timeout: self.lockTimeout) { () throws(SwitchRefusal) in
                do {
                    let size = try PrivateFile.size(at: self.fileURL) ?? 0
                    if size > 0, data.count > self.maxBytes || size > self.maxBytes - data.count {
                        try self.rotate()
                    }
                    try PrivateFile.append(data, to: self.fileURL)
                } catch {
                    throw SwitchRefusal(code: .adapterFailed, detail: "Agent Bar switch audit is unavailable")
                }
            }
            return true
        } catch {
            self.onFailure()
            return false
        }
    }

    private func rotate() throws {
        // Check every destination before removing history; a link or foreign file fails closed.
        for index in 1...self.keepFiles {
            _ = try PrivateFile.size(at: self.archive(index))
        }
        try PrivateFile.remove(at: self.archive(self.keepFiles))
        if self.keepFiles > 1 {
            for index in stride(from: self.keepFiles - 1, through: 1, by: -1) {
                let source = self.archive(index)
                if try PrivateFile.size(at: source) != nil {
                    try PrivateFile.move(from: source, to: self.archive(index + 1))
                }
            }
        }
        try PrivateFile.move(from: self.fileURL, to: self.archive(1))
    }

    private func archive(_ index: Int) -> URL {
        self.fileURL.appendingPathExtension(String(index))
    }
}

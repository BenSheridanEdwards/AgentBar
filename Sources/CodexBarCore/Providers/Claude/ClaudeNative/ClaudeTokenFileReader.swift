import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum ClaudeTokenFileIssue: String, LocalizedError, Codable, Sendable {
    case missing, permissions, unreadable, invalid, rejected, usageUnavailable

    public var errorDescription: String? {
        self.message
    }

    public var message: String {
        switch self {
        case .missing: "Saved token unavailable"
        case .permissions: "Saved token ignored: file permissions must be 0600"
        case .unreadable: "Saved token could not be read"
        case .invalid: "Saved token ignored: invalid token file"
        case .rejected: "Saved token was rejected — run claude setup-token again"
        case .usageUnavailable: "Saved token · usage unavailable"
        }
    }
}

public struct ClaudeTokenFileCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    public var description: String {
        "<saved Claude token>"
    }

    public var debugDescription: String {
        self.description
    }
}

public enum ClaudeTokenFileReader {
    public static func locate(
        label: String,
        explicitPath: String? = nil,
        home: URL) -> URL?
    {
        if let explicitPath {
            let path = explicitPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, !path.contains("\0") else { return nil }
            if path == "~" { return home }
            if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
            return path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
        }
        guard label.hasSuffix(")"), let start = label.lastIndex(of: "(") else { return nil }
        let suffix = label[label.index(after: start)..<label.index(before: label.endIndex)]
            .lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard !suffix.isEmpty else { return nil }
        return home.appendingPathComponent(".config/agentbar/claude-tokens/claude-" + suffix + ".token")
    }

    public static func read(at url: URL) throws -> ClaudeTokenFileCredential {
        try self.read(
            at: url,
            ownerUID: geteuid())
    }

    /// Descriptor checks apply to the opened target, including links. Never inspect contents before ownership/mode.
    static func read(
        at url: URL,
        ownerUID: uid_t) throws -> ClaudeTokenFileCredential
    {
        guard !url.path.contains("\0") else { throw ClaudeTokenFileIssue.invalid }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw errno == ENOENT ? ClaudeTokenFileIssue.missing : .unreadable
        }
        let handle = FileHandle(
            fileDescriptor: descriptor,
            closeOnDealloc: true)
        defer { try? handle.close() }
        try self.validate(
            descriptor,
            ownerUID: ownerUID)
        let data: Data
        do { data = try handle.read(upToCount: 4096) ?? Data() } catch { throw ClaudeTokenFileIssue.unreadable }
        try self.validate(
            descriptor,
            ownerUID: ownerUID)
        guard data.count < 4096, let text = String(
            data: data,
            encoding: .utf8)
        else {
            throw ClaudeTokenFileIssue.invalid
        }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("sk-ant-oat"), token.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
            throw ClaudeTokenFileIssue.invalid
        }
        return ClaudeTokenFileCredential(value: token)
    }

    private static func validate(
        _ descriptor: Int32,
        ownerUID: uid_t) throws
    {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), metadata.st_uid == ownerUID
        else {
            throw ClaudeTokenFileIssue.unreadable
        }
        guard metadata.st_mode & 0o7777 == 0o600 else { throw ClaudeTokenFileIssue.permissions }
        guard metadata.st_size >= 0, metadata.st_size < 4096 else { throw ClaudeTokenFileIssue.invalid }
    }
}

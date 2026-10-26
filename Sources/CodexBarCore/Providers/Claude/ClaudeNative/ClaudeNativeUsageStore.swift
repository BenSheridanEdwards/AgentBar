import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct ClaudeNativeAccountBinding: Codable, Sendable {
    public let email: String
    public let source: String
    public let learnedAt: Date?
    public let provenance: String?

    public init(email: String, source: String, learnedAt: Date? = nil, provenance: String? = nil) {
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.source = source
        self.learnedAt = learnedAt
        self.provenance = provenance
    }
}

public struct ClaudeNativeUsageMeasurement: Codable, Sendable {
    public let accountKey: String?
    public let usage: UsageSnapshot
}

public struct ClaudeNativeStoredState: Codable, Sendable {
    public var version = 1
    public var bindings: [String: ClaudeNativeAccountBinding] = [:]
    public var measurements: [String: ClaudeNativeUsageMeasurement] = [:]
}

/// Only identity metadata and measured usage. Login truth and credentials are never serialized.
public struct ClaudeNativeUsageStore: Sendable {
    public let fileURL: URL
    public init(root: URL) { self.fileURL = root.appendingPathComponent("claude-native-usage.json") }

    public func load() throws -> ClaudeNativeStoredState {
        guard FileManager.default.fileExists(atPath: self.fileURL.path) else { return ClaudeNativeStoredState() }
        let state = try JSONDecoder().decode(ClaudeNativeStoredState.self, from: Data(contentsOf: self.fileURL))
        guard state.version == 1 else { throw ClaudeNativeReadError.malformed }
        return state
    }

    public func save(email: String, usage: UsageSnapshot, accountKey: String?) throws {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A measurement with a different asserted owner must never be attached to this email.
        if let owner = usage.identity?.accountEmail, owner.lowercased() != email {
            throw ClaudeNativeReadError.changing
        }
        try self.update { state in
            if let previous = state.measurements[email], previous.usage.updatedAt > usage.updatedAt { return }
            state.measurements[email] = ClaudeNativeUsageMeasurement(accountKey: accountKey, usage: usage)
        }
    }

    public func bind(accountKey: String, binding: ClaudeNativeAccountBinding) throws {
        try self.update { state in
            if let old = state.bindings[accountKey], old.source == binding.source, old.email != binding.email { return }
            state.bindings[accountKey] = binding
        }
    }

    private func update(_ body: (inout ClaudeNativeStoredState) throws -> Void) throws {
        try FileManager.default.createDirectory(
            at: self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let descriptor = open(
            self.fileURL.appendingPathExtension("lock").path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            0o600)
        guard descriptor >= 0 else { throw ClaudeNativeReadError.unreadable }
        defer { _ = close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_uid == geteuid(),
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw ClaudeNativeReadError.unreadable }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline else {
                throw ClaudeNativeReadError.timedOut
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        var state = try self.load()
        try body(&state)
        try CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
    }
}

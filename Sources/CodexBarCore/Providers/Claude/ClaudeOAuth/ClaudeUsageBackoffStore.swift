#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// A shared, process-safe usage throttle. Account identifiers and credentials are persisted only as hashes.
/// Every read reloads the file so the app, CLI, and local server observe one another's deadlines.
public struct ClaudeUsageBackoffStore: Sendable {
    public let fileURL: URL
    private static let maximumDelay: TimeInterval = 3600

    private struct Entry: Codable {
        var identities: Set<String>
        var retryAt: Date
        var failures: Int
        var hasAccountIdentity: Bool
    }

    private struct State: Codable {
        var entries: [Entry] = []
    }

    #if DEBUG
    @TaskLocal public static var overrideForTesting: ClaudeUsageBackoffStore?
    #endif

    public static var current: ClaudeUsageBackoffStore? {
        #if DEBUG
        if let overrideForTesting { return overrideForTesting }
        #endif
        guard !CodexCredentialFileAccess.isTestContext,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return Self(root: support.appendingPathComponent(ProductIdentity.supportDirectoryName, isDirectory: true))
    }

    public init(root: URL) {
        self.fileURL = root.appendingPathComponent("claude-usage-backoff.json")
    }

    /// Only register an alias after the credential's owner has been established, never by display position.
    public func register(accountID: String, accessToken: String, now: Date = Date()) throws {
        if let fallback = ClaudeUsageBackoffFallback.retryAt(fileURL: self.fileURL, now: now) {
            throw try ClaudeOAuthFetchError.rateLimited(retryAfter: self.latestRetryAt(now: now) ?? fallback)
        }
        let identities = Self.identities(accountID: accountID, accessToken: accessToken)
        try self.update { state in
            var entry = Self.merged(identities: identities, state: &state)
            entry.hasAccountIdentity = entry.hasAccountIdentity || Self.isAccountIdentity(accountID)
            state.entries.append(entry)
        }
    }

    public func retryAt(
        accountID: String? = nil,
        accessToken: String? = nil,
        now: Date = Date()) throws -> Date?
    {
        let identities = Self.identities(accountID: accountID, accessToken: accessToken)
            .union(Self.identities(accountID: "unidentified:claude", accessToken: nil))
        return try self.deadline(now: now) { state in
            state.entries.filter { !$0.identities.isDisjoint(with: identities) && $0.retryAt > now }
                .map(\.retryAt).max()
        }
    }

    /// Used only when an external collector cannot identify its accounts before invoking its collection command.
    public func latestRetryAt(now: Date = Date()) throws -> Date? {
        try self.deadline(now: now) { $0.entries.map(\.retryAt).filter { $0 > now }.max() }
    }

    /// An unidentified credential must not evade a deadline imported for an account it might belong to.
    func requestRetryAt(accessToken: String, now: Date) throws -> Date? {
        let identities = Self.identities(accountID: nil, accessToken: accessToken)
        return try self.deadline(now: now) { state in
            let entries = state.entries
            let matching = entries.filter { !$0.identities.isDisjoint(with: identities) }
            let unidentified = Self.identities(accountID: "unidentified:claude", accessToken: nil)
            let global = entries.filter { !$0.hasAccountIdentity || !$0.identities.isDisjoint(with: unidentified) }
            let candidates = matching.contains(where: \.hasAccountIdentity) ? matching + global : entries
            return candidates.map(\.retryAt).filter { $0 > now }.max()
        }
    }

    @discardableResult
    public func record(
        accountID: String? = nil,
        accessToken: String? = nil,
        retryAt: Date?,
        now: Date = Date(),
        jitter: Double = Double.random(in: 0...1)) throws -> Date
    {
        let identities = Self.identities(accountID: accountID, accessToken: accessToken)
        guard !identities.isEmpty else { throw POSIXError(.EINVAL) }
        let fallback = ClaudeUsageBackoffFallback.retryAt(fileURL: self.fileURL, now: now)
        let supplied = retryAt.flatMap { $0.timeIntervalSince1970.isFinite && $0 > now ? $0 : nil }
        var attempted = max(supplied ?? now.addingTimeInterval(Self.maximumDelay), fallback ?? .distantPast)
        do {
            return try self.update { state in
                var entry = Self.merged(identities: identities, state: &state)
                entry.hasAccountIdentity = entry.hasAccountIdentity || Self.isAccountIdentity(accountID)
                let delay = min(
                    Self.maximumDelay,
                    60 * pow(2, Double(min(entry.failures, 10)))
                        * (1 + min(1, max(0, jitter.isFinite ? jitter : 0.5)) * 0.5))
                let candidate = max(supplied ?? now.addingTimeInterval(delay), fallback ?? .distantPast)
                if candidate > entry.retryAt { entry.failures = min(30, entry.failures + 1) }
                entry.retryAt = max(entry.retryAt, candidate)
                state.entries.append(entry)
                attempted = entry.retryAt
                return entry.retryAt
            }
        } catch {
            // Keep the upstream failure typed even if its deadline cannot be atomically published.
            return ClaudeUsageBackoffFallback.retain(attempted, fileURL: self.fileURL)
        }
    }

    public func recordSuccess(
        accountID: String? = nil,
        accessToken: String? = nil,
        now: Date = Date()) throws
    {
        let identities = Self.identities(accountID: accountID, accessToken: accessToken)
        try self.update { state in
            var entry = Self.merged(identities: identities, state: &state)
            // A request already in flight cannot clear a newer throttle published by another process.
            if entry.retryAt <= now { entry.failures = 0 }
            state.entries.append(entry)
        }
    }

    private static func isAccountIdentity(_ accountID: String?) -> Bool {
        accountID?.hasPrefix("email:") == true || accountID?.hasPrefix("uuid:") == true
    }

    private static func identities(accountID: String?, accessToken: String?) -> Set<String> {
        var values: [String] = []
        if let accountID = accountID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !accountID.isEmpty
        {
            values.append("account:\(accountID)")
        }
        if let accessToken, !accessToken.isEmpty { values.append("token:\(accessToken)") }
        return Set(values.map { ClaudeOAuthCredentialsStore.sha256Hex(Data($0.utf8)) })
    }

    private static func merged(identities: Set<String>, state: inout State) -> Entry {
        var merged = Entry(identities: identities, retryAt: .distantPast, failures: 0, hasAccountIdentity: false)
        var remaining: [Entry] = []
        for entry in state.entries {
            if entry.identities.isDisjoint(with: identities) {
                remaining.append(entry)
            } else {
                merged.identities.formUnion(entry.identities)
                merged.retryAt = max(merged.retryAt, entry.retryAt)
                merged.failures = max(merged.failures, entry.failures)
                merged.hasAccountIdentity = merged.hasAccountIdentity || entry.hasAccountIdentity
            }
        }
        state.entries = remaining
        return merged
    }

    private func deadline(now: Date, read: (State) -> Date?) throws -> Date? {
        let fallback = ClaudeUsageBackoffFallback.retryAt(fileURL: self.fileURL, now: now)
        do {
            let persisted = try self.withLock { try read(self.read()) }
            return [fallback, persisted].compactMap(\.self).max()
        } catch {
            guard let fallback else { throw error }
            return fallback
        }
    }

    private func read() throws -> State {
        guard FileManager.default.fileExists(atPath: self.fileURL.path) else { return State() }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: self.fileURL))
    }

    private func update<T>(_ operation: (inout State) throws -> T) throws -> T {
        try self.withLock {
            var state = try self.read()
            let result = try operation(&state)
            try CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
            return result
        }
    }

    private func withLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let descriptor = open(
            self.fileURL.appendingPathExtension("lock").path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), metadata.st_uid == geteuid()
        else { throw POSIXError(.EINVAL) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
    }
}

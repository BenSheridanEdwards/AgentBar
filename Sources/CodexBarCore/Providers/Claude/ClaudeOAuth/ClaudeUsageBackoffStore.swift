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
    public static let maximumRetryDelay: TimeInterval = 24 * 3600
    private static let log = CodexBarLog.logger(LogCategories.provider(.claude, scope: "usage-backoff"))
    private static let memoryLock = NSLock()
    private nonisolated(unsafe) static var lastGoodStates: [URL: State] = [:]

    private struct Entry: Codable, Sendable {
        var identities: Set<String>
        var retryAt: Date
        var failures: Int
        var hasAccountIdentity: Bool
        var lastSuccessAt: Date?
    }

    private struct State: Codable, Sendable {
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

    /// External deadlines beyond one day are implausible; callers use their bounded fallback instead.
    public static func validatedDeadline(_ retryAt: Date?, now: Date) -> Date? {
        guard let retryAt, retryAt > now else { return nil }
        guard retryAt.timeIntervalSince1970.isFinite,
              retryAt.timeIntervalSince(now) <= Self.maximumRetryDelay
        else {
            Self.log.warning("Discarded an implausible Claude usage retry deadline")
            return nil
        }
        return retryAt
    }

    /// Only register an alias after the credential's owner has been established, never by display position.
    public func register(accountID: String, accessToken: String, now: Date = Date()) throws {
        if let fallback = ClaudeUsageBackoffFallback.retryAt(fileURL: self.fileURL, now: now) {
            throw try ClaudeOAuthFetchError.rateLimited(retryAfter: self.latestRetryAt(now: now) ?? fallback)
        }
        let identities = Self.identities(accountID: accountID, accessToken: accessToken)
        let associate: (inout State) -> Void = { state in
            var entry = Self.merged(identities: identities, state: &state)
            entry.hasAccountIdentity = entry.hasAccountIdentity || Self.isAccountIdentity(accountID)
            state.entries.append(entry)
        }
        do {
            // Registration only associates identities; request reads validate deadlines before using them.
            try self.update(now: now, validateDeadlines: false, associate)
        } catch {
            Self.memoryLock.withLock {
                let key = self.fileURL.standardizedFileURL
                var state = Self.lastGoodStates[key] ?? State()
                associate(&state)
                Self.lastGoodStates[key] = state
            }
            Self.log.warning("Could not persist Claude usage identity; retaining it in process state")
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
        let supplied = Self.validatedDeadline(retryAt, now: now)
        var attempted = max(supplied ?? now.addingTimeInterval(Self.maximumDelay), fallback ?? .distantPast)
        do {
            return try self.update(now: now) { state in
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
        do {
            try self.update(now: now) { state in
                var entry = Self.merged(identities: identities, state: &state)
                // A request already in flight cannot clear a newer throttle published by another process.
                if entry.retryAt <= now {
                    entry.failures = 0
                    entry.lastSuccessAt = now
                }
                state.entries.append(entry)
            }
        } catch {
            Self.log.warning("Could not persist Claude usage success; retaining the valid response")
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
                merged.lastSuccessAt = [merged.lastSuccessAt, entry.lastSuccessAt].compactMap(\.self).max()
            }
        }
        state.entries = remaining
        return merged
    }

    private func deadline(now: Date, read: (State) -> Date?) throws -> Date? {
        let fallback = ClaudeUsageBackoffFallback.retryAt(fileURL: self.fileURL, now: now)
        let state: State
        do {
            state = try self.withLock {
                var state = try self.read()
                if Self.prune(&state, now: now) {
                    try? CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
                }
                self.remember(state)
                return state
            }
        } catch {
            Self.log.warning("Claude usage backoff storage is unavailable; using retained process state")
            var retained = self.rememberedState()
            Self.prune(&retained, now: now)
            state = retained
        }
        return [fallback, read(state)].compactMap(\.self).max()
    }

    private func read() throws -> State {
        guard FileManager.default.fileExists(atPath: self.fileURL.path) else { return State() }
        do {
            let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: self.fileURL))
            self.remember(state)
            return state
        } catch is DecodingError {
            let quarantine = self.fileURL.appendingPathExtension("corrupt-\(UUID().uuidString)")
            try? FileManager.default.moveItem(at: self.fileURL, to: quarantine)
            Self.log.warning("Quarantined invalid Claude usage backoff state; using retained process state")
            let state = self.rememberedState()
            try? CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
            return state
        }
    }

    private func update<T>(
        now: Date,
        validateDeadlines: Bool = true,
        _ operation: (inout State) throws -> T) throws -> T
    {
        try self.withLock {
            var state = try self.read()
            Self.prune(&state, now: now, validateDeadlines: validateDeadlines)
            let result = try operation(&state)
            try CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
            self.remember(state)
            return result
        }
    }

    @discardableResult
    private static func prune(_ state: inout State, now: Date, validateDeadlines: Bool = true) -> Bool {
        let previousCount = state.entries.count
        let oldest = now.addingTimeInterval(-Self.maximumRetryDelay)
        state.entries.removeAll { entry in
            if validateDeadlines, entry.retryAt > now, Self.validatedDeadline(entry.retryAt, now: now) == nil {
                return true
            }
            // Keep identity-only registrations: unlike completed fetches they have no obsolete usage state.
            // Older stores did not timestamp successes; their unlinked, failure-free tokens can be removed too.
            let lastSuccess = entry.lastSuccessAt
                ?? (entry.identities.count == 1 && !entry.hasAccountIdentity ? entry.retryAt : now)
            return entry.failures == 0 && entry.retryAt < oldest && lastSuccess < oldest
        }
        return previousCount != state.entries.count
    }

    private func rememberedState() -> State {
        Self.memoryLock.withLock { Self.lastGoodStates[self.fileURL.standardizedFileURL] ?? State() }
    }

    private func remember(_ state: State) {
        Self.memoryLock.withLock { Self.lastGoodStates[self.fileURL.standardizedFileURL] = state }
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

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

struct ClaudeNativeKeychainCooldown: Codable, Sendable {
    let startedAt: Date
    var until: Date
    var timedOut = false
    var loginEmail: String?
}

public struct ClaudeNativeAttemptCompletion: Codable, Sendable {
    public let startedAt: Date
    public let finishedAt: Date
    public let retryable: Bool
}

public struct ClaudeNativeStoredState: Codable, Sendable {
    public var version = 1
    public var bindings: [String: ClaudeNativeAccountBinding] = [:]
    public var measurements: [String: ClaudeNativeUsageMeasurement] = [:]
    /// Optional for compatibility with the round-1 store. Never contains credentials or HTTP bodies.
    public var tokenFiles: [String: ClaudeTokenFileStoredProbe]?
    /// Email-scoped reservations cover profile and usage together across app/CLI processes.
    public var nativeAttempts: [String: Date]?
    /// Retained for older readers; retry policy and completion ownership use the optional records below.
    public var nativeAttemptFinished: [String: Date]?
    /// Missing records (including legacy timestamp-only markers) mean the attempt is unfinished.
    public var nativeAttemptCompletions: [String: ClaudeNativeAttemptCompletion]?
    var keychainCooldown: ClaudeNativeKeychainCooldown?

    public func nativeAttemptCompletion(email: String, startedAt: Date) -> ClaudeNativeAttemptCompletion? {
        guard let completion = self.nativeAttemptCompletions?[email],
              abs(completion.startedAt.timeIntervalSince(startedAt)) < 0.001 else { return nil }
        return completion
    }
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

    public func reserveNativeUsage(
        email: String,
        manual: Bool,
        refreshInterval: TimeInterval?,
        now: Date,
        manualFollowup: Bool = false) throws -> Bool
    {
        guard manual || refreshInterval != nil else { return false }
        let interval = manual ? 60 : max(60, refreshInterval ?? 600)
        guard interval.isFinite else { return false }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try self.update { state in
            let attempt = state.nativeAttempts?[email]
            let measurement = state.measurements[email]?.usage
            var last = [attempt, measurement?.updatedAt].compactMap(\.self).max()
            var requiredInterval = interval
            if !manual, let attempt, attempt > (measurement?.updatedAt ?? .distantPast) {
                let completion = state.nativeAttemptCompletion(email: email, startedAt: attempt)
                last = attempt
                // Completed non-transient attempts keep the caller's interval. Transient failures
                // retry after 120 seconds; unfinished reservations release as abandoned at that same age.
                requiredInterval = completion?.retryable == false ? interval : 120
            } else if !manual, let measurement,
                      ClaudeNativeUsageFreshness.hasElapsedReset(measurement, now: now)
            {
                // The successful attempt's windows reset; retain the per-email 60-second floor.
                last = attempt ?? measurement.updatedAt
                requiredInterval = 60
            }
            // A coalesced manual follow-up takes over the completed background reservation once.
            // Retry-After is checked by the collector before reaching this cadence gate.
            if !(manual && manualFollowup), let last, now.timeIntervalSince(last) < requiredInterval { return false }
            var attempts = state.nativeAttempts ?? [:]
            attempts[email] = now
            state.nativeAttempts = attempts
            return true
        }
    }

    public func finishNativeUsage(email: String, startedAt: Date, retryable: Bool = false, now: Date) throws {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try self.update { state in
            // A late completion must never finish another process's newer reservation.
            guard let attempt = state.nativeAttempts?[email],
                  abs(attempt.timeIntervalSince(startedAt)) < 0.001 else { return }
            var completions = state.nativeAttemptCompletions ?? [:]
            completions[email] = .init(startedAt: attempt, finishedAt: now, retryable: retryable)
            state.nativeAttemptCompletions = completions
            var finished = state.nativeAttemptFinished ?? [:]
            finished[email] = now
            state.nativeAttemptFinished = finished
        }
    }

    func beginKeychainRead(manual: Bool, now: Date, loginEmail: String? = nil) throws {
        let email = loginEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try self.update { state in
            let previous = state.keychainCooldown
            let sameLogin = email == nil || previous?.loginEmail == email
            if !manual, sameLogin, let cooldown = previous, cooldown.until > now {
                throw cooldown.timedOut ? ClaudeNativeReadError.timedOut : .denied
            }
            let previousDelay: TimeInterval = if sameLogin, let previous, previous.timedOut {
                previous.until.timeIntervalSince(previous.startedAt)
            } else {
                0
            }
            let delay = min(30 * 60, max(120, previousDelay * 2))
            // Reserve a short timeout before security starts, including when this process is killed.
            state.keychainCooldown = .init(
                startedAt: now,
                until: now.addingTimeInterval(delay),
                timedOut: true,
                loginEmail: email ?? previous?.loginEmail)
        }
    }

    func finishKeychainRead(failure: ClaudeNativeReadError?, startedAt: Date) throws {
        try self.update { state in
            guard state.keychainCooldown?.startedAt == startedAt else { return }
            if failure == .denied {
                state.keychainCooldown?.timedOut = false
                state.keychainCooldown?.until = startedAt.addingTimeInterval(6 * 3600)
            } else if failure != .timedOut, failure != .unreadable {
                state.keychainCooldown = nil
            }
        }
    }

    public func reserveTokenProbe(accountKey: String, fileID: String, manual: Bool, now: Date) throws -> Bool {
        try self.update { state in
            let old = state.tokenFiles?[accountKey]
            if let last = old?.lastProbeAt {
                let elapsed = now.timeIntervalSince(last)
                guard manual ? elapsed > 60 : elapsed >= 600 else { return false }
            }
            var entry = old.flatMap { $0.fileID == fileID ? $0 : nil } ?? ClaudeTokenFileStoredProbe(fileID: fileID)
            entry.lastProbeAt = now
            var entries = state.tokenFiles ?? [:]
            entries[accountKey] = entry
            state.tokenFiles = entries
            return true
        }
    }

    public func finishTokenProbe(
        accountKey: String,
        fileID: String,
        startedAt: Date,
        result: ClaudeTokenFileResult) throws
    {
        try self.update { state in
            guard var entry = state.tokenFiles?[accountKey], entry.fileID == fileID,
                  entry.lastProbeAt == startedAt else { return }
            if let usage = result.usage { entry.usage = usage }
            entry.issue = result.issue
            entry.status = result.status
            entry.sessionStatus = result.sessionStatus
            entry.weeklyStatus = result.weeklyStatus
            state.tokenFiles?[accountKey] = entry
        }
    }

    private func update<Result>(_ body: (inout ClaudeNativeStoredState) throws -> Result) throws -> Result {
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
        let result = try body(&state)
        try CredentialFileWriter.writePrivate(JSONEncoder().encode(state), to: self.fileURL)
        return result
    }
}

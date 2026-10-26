import Foundation

public enum ClaudeSwapAccountReaderError: LocalizedError, Sendable {
    case executablePathNotConfigured
    case outputTooLarge(byteCount: Int)

    public var errorDescription: String? {
        switch self {
        case .executablePathNotConfigured:
            "No claude-swap executable path is configured."
        case let .outputTooLarge(byteCount):
            "claude-swap produced \(byteCount) bytes of output; refusing to parse more than " +
                "\(ClaudeSwapAccountReader.maxOutputBytes)."
        }
    }
}

/// Bounded adapter over the external `claude-swap` executable.
///
/// Executes only the fixed list and explicit switch argument arrays (never a
/// shell or config-defined passthrough arguments), per the contracts in
/// `docs/claude-multi-account-and-status-items.md`. CodexBar never reads
/// claude-swap or Claude Code credential storage; the subprocess is solely
/// responsible for its own credential access.
public enum ClaudeSwapAccountReader {
    public static let maxOutputBytes = 262_144
    public static let defaultTimeout: TimeInterval = 30

    public static func readAccountList(
        executablePath: String,
        source: ClaudeSwapAccountSource = .claudeSwap,
        timeout: TimeInterval = ClaudeSwapAccountReader.defaultTimeout) async throws -> ClaudeSwapAccountList
    {
        try await self.readAccountList(
            executablePath: executablePath,
            source: source,
            timeout: timeout,
            environment: ProcessInfo.processInfo.environment)
    }

    /// Account-command callers supply their own HOME and executable search environment.
    package static func readAccountList(
        executablePath: String,
        source: ClaudeSwapAccountSource = .claudeSwap,
        timeout: TimeInterval = ClaudeSwapAccountReader.defaultTimeout,
        environment: [String: String],
        backoffStore: ClaudeUsageBackoffStore? = .current,
        now: Date = Date()) async throws -> ClaudeSwapAccountList
    {
        try Task.checkCancellation()
        // The external list command may collect every account. Until it returns, there is no safe way to
        // restrict it to accounts outside backoff, so defer the whole invocation during any known deadline.
        if let retryAt = try backoffStore?.latestRetryAt(now: now) {
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt)
        }
        // Handled claude-swap failures print a schema-v1 error envelope to stdout
        // and exit non-zero, so non-zero exits still parse; the parser surfaces
        // the envelope as `ClaudeSwapListParserError.reportedError`.
        let result = try await self.run(
            executablePath: executablePath,
            arguments: source.listArguments,
            timeout: timeout,
            acceptsNonZeroExit: true,
            label: "\(source.label) list",
            environment: environment)
        return try self.parseAndRecordAccountList(
            Data(result.utf8), backoffStore: backoffStore, now: now)
    }

    package static func parseAndRecordAccountList(
        _ data: Data,
        backoffStore: ClaudeUsageBackoffStore?,
        now: Date,
        jitter: Double = Double.random(in: 0...1)) throws -> ClaudeSwapAccountList
    {
        let list = try ClaudeSwapListParser.parse(data)
        let accounts = try list.accounts.map { original in
            var row = original
            row.usageRetryAt = ClaudeUsageBackoffStore.validatedDeadline(row.usageRetryAt, now: now)
            guard row.usageRetryAt != nil || row.usageRateLimited else { return row }
            let email = row.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let accountID = email.isEmpty ? "unidentified:claude" : "email:\(email)"
            // A 429 with a past, relative, or rejected deadline still needs the bounded fallback delay.
            row.usageRetryAt = try backoffStore?.record(
                accountID: accountID, retryAt: row.usageRetryAt, now: now, jitter: jitter) ?? row.usageRetryAt
            return row
        }
        return ClaudeSwapAccountList(
            activeAccountNumber: list.activeAccountNumber,
            accounts: accounts,
            supportsAccountSwitching: list.supportsAccountSwitching)
    }

    /// Activates one source-issued numeric slot through claude-swap.
    ///
    /// The external tool owns the credential transaction. CodexBar supplies no
    /// credentials and accepts no config-defined arguments.
    public static func switchAccount(
        executablePath: String,
        accountNumber: Int) async throws
        -> ClaudeSwapAccountSwitchResult
    {
        try await self.switchAccount(
            executablePath: executablePath,
            accountNumber: accountNumber,
            environment: ProcessInfo.processInfo.environment)
    }

    /// Agent Bar switch callers supply the complete subprocess environment, including its HOME.
    package static func switchAccount(
        executablePath: String,
        accountNumber: Int,
        environment: [String: String]) async throws -> ClaudeSwapAccountSwitchResult
    {
        guard accountNumber > 0 else {
            throw ClaudeSwapSwitchParserError.malformedShape("requested account slot must be positive")
        }
        let result = try await self.runCredentialTransaction(
            executablePath: executablePath,
            arguments: ["--switch-to", String(accountNumber), "--json"],
            acceptsNonZeroExit: true,
            label: "claude-swap switch",
            environment: environment)
        let parsed = try ClaudeSwapSwitchParser.parse(Data(result.utf8))
        guard parsed.toAccountNumber == accountNumber else {
            throw ClaudeSwapSwitchParserError.mismatchedTarget(
                expected: accountNumber,
                actual: parsed.toAccountNumber)
        }
        return parsed
    }

    /// Best-effort version probe (`cswap --version` prints `cswap <version>`,
    /// `tcr --version` prints `tcr <version>`).
    public static func readVersion(
        executablePath: String,
        source: ClaudeSwapAccountSource = .claudeSwap,
        timeout: TimeInterval = 10) async -> String?
    {
        guard let output = try? await self.run(
            executablePath: executablePath,
            arguments: ["--version"],
            timeout: timeout,
            label: "\(source.label) version")
        else {
            return nil
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let version = trimmed.split(whereSeparator: \.isWhitespace).last, !version.isEmpty else {
            return nil
        }
        return String(version)
    }

    public static func resolvedExecutablePath(_ configuredPath: String) throws -> String {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClaudeSwapAccountReaderError.executablePathNotConfigured
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    /// Injected invocations expand only the supplied HOME, never another user's home directory.
    package static func resolvedExecutablePath(
        _ configuredPath: String,
        environment: [String: String]) throws -> String
    {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClaudeSwapAccountReaderError.executablePathNotConfigured
        }
        guard !trimmed.hasPrefix("/") else { return trimmed }
        guard trimmed == "~" || trimmed.hasPrefix("~/"),
              let home = environment["HOME"], home.hasPrefix("/")
        else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(String(trimmed.dropFirst(2))).path
    }

    private static func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        acceptsNonZeroExit: Bool = false,
        label: String,
        environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> String
    {
        try Task.checkCancellation()
        let binary = try self.resolvedExecutablePath(executablePath, environment: environment)
        let result = try await SubprocessRunner.run(
            binary: binary,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            acceptsNonZeroExit: acceptsNonZeroExit,
            label: label)
        guard result.stdout.utf8.count <= self.maxOutputBytes else {
            throw ClaudeSwapAccountReaderError.outputTooLarge(byteCount: result.stdout.utf8.count)
        }
        return result.stdout
    }

    /// Once launched, a credential mutation must reach the external tool's
    /// natural exit; caller cancellation and read-probe timeouts must not kill it.
    private static func runCredentialTransaction(
        executablePath: String,
        arguments: [String],
        acceptsNonZeroExit: Bool,
        label: String,
        environment: [String: String]) async throws -> String
    {
        let binary = try self.resolvedExecutablePath(executablePath, environment: environment)
        let result = try await SubprocessRunner.runToCompletion(
            binary: binary,
            arguments: arguments,
            environment: environment,
            acceptsNonZeroExit: acceptsNonZeroExit,
            label: label)
        guard result.stdout.utf8.count <= self.maxOutputBytes else {
            throw ClaudeSwapAccountReaderError.outputTooLarge(byteCount: result.stdout.utf8.count)
        }
        return result.stdout
    }
}

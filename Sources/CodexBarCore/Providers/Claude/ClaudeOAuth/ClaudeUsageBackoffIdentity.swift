import Foundation

/// Only a profile returned for the actual token can prove an account alias; cached CLI ownership cannot.
enum ClaudeUsageBackoffIdentity {
    #if DEBUG
    @TaskLocal static var clockOverrideForTesting: (@Sendable () -> Date)?
    #endif
    static func register(
        record: ClaudeOAuthCredentialRecord,
        environment _: [String: String],
        store: ClaudeUsageBackoffStore) throws
    {
        if let owner = record.historyOwnerIdentifier {
            try store.register(accountID: "credential:\(owner)", accessToken: record.credentials.accessToken)
        }
    }

    static func register(
        profile: OAuthProfileResponse,
        accessToken: String,
        store: ClaudeUsageBackoffStore,
        now: Date = Date()) throws
    {
        if let uuid = self.normalized(profile.accountUuid) {
            try store.register(accountID: "uuid:\(uuid)", accessToken: accessToken, now: now)
        }
        if let email = self.normalized(profile.emailAddress) {
            try store.register(accountID: "email:\(email)", accessToken: accessToken, now: now)
        }
    }

    static func checkCLI(environment _: [String: String]) throws {
        guard let store = ClaudeUsageBackoffStore.current else { return }
        // The CLI chooses its own credential at launch. Plaintext config can describe a different login
        // than a cached credential, so it cannot narrow the accounts whose deadlines this invocation honors.
        if let retryAt = try store.latestRetryAt(now: self.now()) {
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt)
        }
    }

    static func recordingCLIRateLimit(_ error: any Error) -> any Error {
        guard ClaudeCLIRateLimitGate.isRateLimitError(error),
              let store = ClaudeUsageBackoffStore.current,
              let retryAt = try? store.record(
                  accountID: "unidentified:claude", retryAt: nil, now: self.now())
        else { return error }
        // A CLI failure does not prove which credential the subprocess selected. Share its cooldown
        // conservatively, including with manual refresh and other processes, before allowing a fallback.
        return ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt)
    }

    private static func now() -> Date {
        #if DEBUG
        self.clockOverrideForTesting?() ?? Date()
        #else
        Date()
        #endif
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty
        else { return nil }
        return value
    }
}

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

    static func register(profile: OAuthProfileResponse, accessToken: String, store: ClaudeUsageBackoffStore) throws {
        if let uuid = self.normalized(profile.accountUuid) {
            try store.register(accountID: "uuid:\(uuid)", accessToken: accessToken)
        }
        if let email = self.normalized(profile.emailAddress) {
            try store.register(accountID: "email:\(email)", accessToken: accessToken)
        }
    }

    static func checkCLI(environment _: [String: String]) throws {
        let now: Date
        #if DEBUG
        now = self.clockOverrideForTesting?() ?? Date()
        #else
        now = Date()
        #endif
        guard let store = ClaudeUsageBackoffStore.current else { return }
        // The CLI chooses its own credential at launch. Plaintext config can describe a different login
        // than a cached credential, so it cannot narrow the accounts whose deadlines this invocation honors.
        if let retryAt = try store.latestRetryAt(now: now) {
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: retryAt)
        }
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty
        else { return nil }
        return value
    }
}

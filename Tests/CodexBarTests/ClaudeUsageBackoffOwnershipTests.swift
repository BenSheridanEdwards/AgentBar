import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeUsageBackoffOwnershipTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func `cached CLI credential cannot acquire the identity of a newly selected plaintext login`() throws {
        try self.withStaleConfig { store, root in
            let deadline = self.now.addingTimeInterval(2975)
            try store.record(accountID: "email:original@example.test", retryAt: deadline, now: self.now)
            let credentials = ClaudeOAuthCredentials(
                accessToken: "fixture-original-token",
                refreshToken: "fixture-original-refresh",
                expiresAt: self.now.addingTimeInterval(3600),
                scopes: ["user:profile"],
                rateLimitTier: nil)
            try ClaudeUsageBackoffIdentity.register(
                record: .init(credentials: credentials, owner: .claudeCLI, source: .memoryCache),
                environment: ["HOME": root.path],
                store: store)
            #expect(try store.requestRetryAt(accessToken: credentials.accessToken, now: self.now) == deadline)
            try store.record(accessToken: credentials.accessToken, retryAt: deadline, now: self.now)
            #expect(try store.retryAt(accountID: "email:newly-selected@example.test", now: self.now) == nil)
        }
    }

    @Test
    func `opaque CLI invocation cannot evade a deadline using a changed plaintext login`() throws {
        try self.withStaleConfig { store, root in
            let now = self.now
            let deadline = now.addingTimeInterval(2975)
            try store.record(accountID: "email:original@example.test", retryAt: deadline, now: now)
            let clock: @Sendable () -> Date = { now }
            let error = #expect(throws: ClaudeOAuthFetchError.self) {
                try ClaudeUsageBackoffStore.$overrideForTesting.withValue(store) {
                    try ClaudeUsageBackoffIdentity.$clockOverrideForTesting.withValue(clock) {
                        try ClaudeUsageBackoffIdentity.checkCLI(environment: ["HOME": root.path])
                    }
                }
            }
            guard case let .rateLimited(retryAt) = error else {
                Issue.record("Changed plaintext login bypassed a known usage deadline")
                return
            }
            #expect(retryAt == deadline)
        }
    }

    private func withStaleConfig(_ operation: (ClaudeUsageBackoffStore, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"accountUuid":"new-uuid","emailAddress":"newly-selected@example.test"}}"#.utf8)
            .write(to: root.appendingPathComponent(".claude.json"))
        try operation(ClaudeUsageBackoffStore(root: root), root)
    }
}

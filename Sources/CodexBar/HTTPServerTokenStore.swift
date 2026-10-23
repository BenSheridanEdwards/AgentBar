import CodexBarCore
import Foundation

protocol HTTPServerTokenStoring: Sendable {
    func load() throws -> String?
    func save(_ token: String?) throws
}

struct KeychainHTTPServerTokenStore: HTTPServerTokenStoring {
    private let store = KeychainStringStore(
        account: "http-server-token",
        logCategory: "http-server-token",
        allowsInteraction: false)

    func load() throws -> String? {
        try self.store.load()
    }

    func save(_ token: String?) throws {
        // A suppressed write must not count as migration success and discard the only saved token.
        guard try self.store.store(token) else { throw TokenStoreError.accessDisabled }
    }

    private enum TokenStoreError: LocalizedError {
        case accessDisabled

        var errorDescription: String? {
            "Agent Bar cannot save the HTTP server token while Keychain access is disabled."
        }
    }
}

final class InMemoryHTTPServerTokenStore: HTTPServerTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(token: String? = nil) {
        self.token = token
    }

    func load() throws -> String? {
        self.lock.withLock { self.token }
    }

    func save(_ token: String?) throws {
        self.lock.withLock { self.token = token }
    }
}

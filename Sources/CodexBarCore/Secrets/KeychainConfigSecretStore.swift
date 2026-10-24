#if os(macOS)
import Foundation

package struct KeychainConfigSecretStore: ConfigSecretStoring {
    package static let service = "com.bensheridanedwards.agentbar.secrets"

    private let operations: KeychainStringStore.Operations
    private let usesLiveOperations: Bool

    package init() {
        self.operations = .live
        self.usesLiveOperations = true
    }

    /// Stub operations exercise query construction without crossing the real Keychain boundary.
    init(operations: KeychainStringStore.Operations) {
        self.operations = operations
        self.usesLiveOperations = false
    }

    package func read(account: String) throws -> String? {
        try self.store(account: account).load()
    }

    package func write(_ value: String, account: String) throws {
        guard try self.store(account: account).store(value) else { throw ConfigSecretStoreError.unavailable }
    }

    package func delete(account: String) throws {
        guard try self.store(account: account).store(nil) else { throw ConfigSecretStoreError.unavailable }
    }

    private func store(account: String) throws -> KeychainStringStore {
        guard !self.usesLiveOperations || !CodexCredentialFileAccess.isTestContext else {
            throw ConfigSecretStoreError.unavailable
        }
        return KeychainStringStore(
            account: account,
            service: Self.service,
            logCategory: "config-secrets",
            allowsInteraction: false,
            operations: self.operations)
    }
}
#endif

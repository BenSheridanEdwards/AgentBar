import Foundation

/// A no-UI store for secrets owned by Agent Bar. Account names contain metadata, never secret values.
package protocol ConfigSecretStoring: Sendable {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
}

package enum ConfigSecretStoreError: LocalizedError, Equatable {
    case unavailable
    case injectedFailure

    package var errorDescription: String? {
        switch self {
        case .unavailable: "Agent Bar secret storage is unavailable."
        case .injectedFailure: "Agent Bar secret storage operation failed."
        }
    }
}

package enum ConfigSecretStores {
    package static func processDefault() -> (any ConfigSecretStoring)? {
        guard !CodexCredentialFileAccess.isTestContext else { return nil }
        #if os(macOS)
        guard !KeychainAccessGate.isDisabled else { return nil }
        return KeychainConfigSecretStore()
        #else
        return nil
        #endif
    }
}

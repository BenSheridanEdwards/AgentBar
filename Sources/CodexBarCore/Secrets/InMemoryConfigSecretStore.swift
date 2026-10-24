import Foundation

/// Injected fixture store. Every value and failure control is protected by the same lock.
package final class InMemoryConfigSecretStore: ConfigSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    private var storedReadFailures: Set<String>
    private var storedWriteFailures: Set<String>
    private var storedDeleteFailures: Set<String>
    private var storedReadOverrides: [String: String]

    package init(
        values: [String: String] = [:],
        readFailures: Set<String> = [],
        writeFailures: Set<String> = [],
        deleteFailures: Set<String> = [],
        readOverrides: [String: String] = [:])
    {
        self.values = values
        self.storedReadFailures = readFailures
        self.storedWriteFailures = writeFailures
        self.storedDeleteFailures = deleteFailures
        self.storedReadOverrides = readOverrides
    }

    package var readFailures: Set<String> {
        get { self.lock.withLock { self.storedReadFailures } }
        set { self.lock.withLock { self.storedReadFailures = newValue } }
    }

    package var writeFailures: Set<String> {
        get { self.lock.withLock { self.storedWriteFailures } }
        set { self.lock.withLock { self.storedWriteFailures = newValue } }
    }

    package var deleteFailures: Set<String> {
        get { self.lock.withLock { self.storedDeleteFailures } }
        set { self.lock.withLock { self.storedDeleteFailures = newValue } }
    }

    package var readOverrides: [String: String] {
        get { self.lock.withLock { self.storedReadOverrides } }
        set { self.lock.withLock { self.storedReadOverrides = newValue } }
    }

    package func snapshot() -> [String: String] {
        self.lock.withLock { self.values }
    }

    package func read(account: String) throws -> String? {
        try self.lock.withLock {
            guard !self.storedReadFailures.contains(account) else { throw ConfigSecretStoreError.injectedFailure }
            return self.storedReadOverrides[account] ?? self.values[account]
        }
    }

    package func write(_ value: String, account: String) throws {
        try self.lock.withLock {
            guard !self.storedWriteFailures.contains(account) else { throw ConfigSecretStoreError.injectedFailure }
            self.values[account] = value
        }
    }

    package func delete(account: String) throws {
        try self.lock.withLock {
            guard !self.storedDeleteFailures.contains(account) else { throw ConfigSecretStoreError.injectedFailure }
            self.values[account] = nil
        }
    }
}

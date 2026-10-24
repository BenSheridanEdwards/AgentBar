import Testing
@testable import CodexBarCore

struct ConfigSecretStoreDefaultTests {
    @Test
    func `process default never reaches the Keychain under tests`() {
        #expect(ConfigSecretStores.processDefault() == nil)
        KeychainAccessGate.withTaskOverrideForTesting(false) {
            #expect(ConfigSecretStores.processDefault() == nil)
        }
    }

    @Test
    func `explicit live store also refuses test context`() {
        #if os(macOS)
        let store = KeychainConfigSecretStore()
        #expect(throws: ConfigSecretStoreError.unavailable) { try store.read(account: "fixture/apiKey") }
        #expect(throws: ConfigSecretStoreError.unavailable) {
            try store.write("synthetic-key", account: "fixture/apiKey")
        }
        #expect(throws: ConfigSecretStoreError.unavailable) { try store.delete(account: "fixture/apiKey") }
        #endif
    }

    @Test
    func `in memory store preserves values and scopes failures to an account`() throws {
        let store = InMemoryConfigSecretStore(values: ["fixture/apiKey": "synthetic-key"])
        #expect(try store.read(account: "fixture/apiKey") == "synthetic-key")
        store.writeFailures = ["fixture/apiKey"]
        #expect(throws: ConfigSecretStoreError.injectedFailure) {
            try store.write("replacement", account: "fixture/apiKey")
        }
        try store.write("other-key", account: "other/apiKey")
        #expect(store.snapshot()["fixture/apiKey"] == "synthetic-key")
        #expect(try store.read(account: "other/apiKey") == "other-key")
        store.readOverrides = ["fixture/apiKey": "mismatched-key"]
        #expect(try store.read(account: "fixture/apiKey") == "mismatched-key")
        store.readFailures = ["fixture/apiKey"]
        #expect(throws: ConfigSecretStoreError.injectedFailure) { try store.read(account: "fixture/apiKey") }
        store.deleteFailures = ["other/apiKey"]
        #expect(throws: ConfigSecretStoreError.injectedFailure) { try store.delete(account: "other/apiKey") }
        store.deleteFailures = []
        try store.delete(account: "other/apiKey")
        #expect(try store.read(account: "other/apiKey") == nil)
    }
}

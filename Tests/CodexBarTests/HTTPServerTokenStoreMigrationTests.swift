import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct HTTPServerTokenStoreMigrationTests {
    private let token = String(repeating: "synthetic-token-", count: 3)

    @Test
    func `legacy token moves to the store before private settings are rewritten`() async throws {
        let directory = self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("http-server.json")
        var config = HTTPServerConfiguration()
        config.allowPlainHTTP = true
        let legacy = try self.writeLegacy(config, to: url)
        let tokenStore = InMemoryHTTPServerTokenStore()
        let controller = HTTPServerController(
            configURL: url, tokenStore: tokenStore, helperURL: directory.appendingPathComponent("missing"))

        await controller.startSaved()

        #expect(try tokenStore.load() == self.token)
        #expect(controller.configuration.token == self.token)
        #expect(controller.configuration.allowPlainHTTP)
        #expect(controller.status == "Stopped")
        #expect(controller.runningURL == nil)
        let rewritten = try Data(contentsOf: url)
        #expect(rewritten != legacy)
        let object = try #require(JSONSerialization.jsonObject(with: rewritten) as? [String: Any])
        #expect(object["token"] == nil)
        #expect(try #require(String(bytes: rewritten, encoding: .utf8)).contains(self.token) == false)
        #expect(try HTTPServerConfiguration.load(from: url) == config)
        #expect(try self.permissions(at: url) == 0o600)

        let reloaded = HTTPServerController(
            configURL: url, tokenStore: tokenStore, helperURL: directory.appendingPathComponent("missing"))
        await reloaded.startSaved()
        #expect(reloaded.configuration == controller.configuration)
        #expect(try Data(contentsOf: url) == rewritten)
    }

    @Test
    func `failed token migration preserves legacy bytes and stops startup`() async throws {
        let directory = self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("http-server.json")
        var config = HTTPServerConfiguration()
        config.enabled = true
        let legacy = try self.writeLegacy(config, to: url)
        let controller = HTTPServerController(
            configURL: url, tokenStore: FailingTokenStore(), helperURL: directory.appendingPathComponent("missing"))

        await controller.startSaved()

        #expect(controller.status == "Could not move the HTTP server token to the Keychain.")
        #expect(controller.configuration.token == self.token)
        #expect(controller.runningURL == nil)
        #expect(try Data(contentsOf: url) == legacy)
        #expect(try self.permissions(at: url) == 0o600)

        config.enabled = false
        await controller.apply(config)
        #expect(controller.status == "Could not save the HTTP server token to the Keychain. The server is stopped.")
        #expect(try Data(contentsOf: url) == legacy)
    }

    @Test
    func `failed migration rewrite retains the file and saved token for retry`() async throws {
        let directory = self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("http-server.json")
        let legacy = try self.writeLegacy(HTTPServerConfiguration(), to: url)
        let tokenStore = InMemoryHTTPServerTokenStore()
        let controller = HTTPServerController(
            configURL: url, tokenStore: tokenStore, helperURL: directory.appendingPathComponent("missing"))

        let failPublish: @Sendable (URL) throws -> Void = { _ in throw Failure.unavailable }
        await CredentialFileWriter.$beforePublishForTesting.withValue(failPublish) {
            await controller.startSaved()
        }

        #expect(controller.status ==
            "Could not remove the HTTP server token from the settings file. The server is stopped.")
        #expect(controller.configuration.token == self.token)
        #expect(controller.runningURL == nil)
        #expect(try Data(contentsOf: url) == legacy)
        #expect(try tokenStore.load() == self.token)
        await controller.startSaved()
        #expect(controller.configuration.token == self.token)
        #expect(try HTTPServerConfiguration.load(from: url).token.isEmpty)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["token"] == nil)
    }

    @Test
    func `token load failures leave settings unchanged and stop startup`() async throws {
        let directory = self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("http-server.json")
        var config = HTTPServerConfiguration()
        config.enabled = true
        try config.save(to: url)
        let saved = try Data(contentsOf: url)
        let controller = HTTPServerController(
            configURL: url, tokenStore: FailingTokenStore(), helperURL: directory.appendingPathComponent("missing"))

        await controller.startSaved()

        #expect(controller.status == "Could not read the HTTP server token from the Keychain. The server is stopped.")
        #expect(controller.runningURL == nil)
        #expect(try Data(contentsOf: url) == saved)
    }

    @Test
    func `token save failures leave settings unchanged and do not launch a helper`() async throws {
        let directory = self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("http-server.json")
        let original = HTTPServerConfiguration()
        try original.save(to: url)
        let saved = try Data(contentsOf: url)
        let controller = HTTPServerController(
            configURL: url, tokenStore: FailingTokenStore(), helperURL: directory.appendingPathComponent("missing"))
        var config = original
        config.enabled = true
        config.token = self.token

        await controller.apply(config)

        #expect(controller.status == "Could not save the HTTP server token to the Keychain.")
        #expect(controller.configuration == original)
        #expect(controller.runningURL == nil)
        #expect(try Data(contentsOf: url) == saved)
    }

    @Test
    func `in memory tokens can be replaced and removed`() throws {
        let tokenStore = InMemoryHTTPServerTokenStore(token: self.token)
        #expect(try tokenStore.load() == self.token)
        try tokenStore.save("replacement-synthetic-token")
        #expect(try tokenStore.load() == "replacement-synthetic-token")
        try tokenStore.save(nil)
        #expect(try tokenStore.load() == nil)
    }

    private func writeLegacy(_ config: HTTPServerConfiguration, to url: URL) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        object["token"] = self.token
        let data = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        try CredentialFileWriter.writePrivate(data, to: url)
        return data
    }

    private func permissions(at url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private enum Failure: Error { case unavailable }

    private struct FailingTokenStore: HTTPServerTokenStoring {
        func load() throws -> String? { throw Failure.unavailable }
        func save(_: String?) throws { throw Failure.unavailable }
    }
}

import AgentBarKit
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeTokenSourceTests {
    @Test
    func `environment tokens are trimmed hashed and read only`() throws {
        let token = String(repeating: "e", count: 32)
        let clock = ServeTokenTestClock()
        let records = try CodexBarCLI.resolveServeTokens(
            from: ParsedValues(positional: [], options: [:], flags: []),
            environment: ["AGENTBAR_SERVE_TOKEN": " \n\(token) \t"],
            clock: clock)
        #expect(records == [APITokenRecord(
            name: "env", digest: SwiftCryptoTokenHasher().digest(of: token), scopes: [.read], createdAt: clock.now())])
        let authorizer = APIAuthorizer(records: records, hasher: SwiftCryptoTokenHasher(), clock: clock)
        let principal = APIPrincipal(name: "env", scopes: [.read])
        for scope in APIScope.allCases {
            let expected: APIAuthDecision = scope == .read
                ? .allowed(principal) : .forbidden(principal: principal, requiredScope: scope)
            #expect(authorizer.authorize(authorizationHeader: "Bearer \(token)", requiring: scope) == expected)
        }
    }

    @Test(arguments: ["", " \n\t ", String(repeating: "s", count: 31)])
    func `short or blank environment tokens are rejected`(token: String) {
        #expect(throws: CLIServeTokenError.tokenTooShort(source: "AGENTBAR_SERVE_TOKEN")) {
            try CodexBarCLI.resolveServeTokens(
                from: ParsedValues(positional: [], options: [:], flags: []),
                environment: ["AGENTBAR_SERVE_TOKEN": token])
        }
        let message = CLIServeTokenError.tokenTooShort(source: "AGENTBAR_SERVE_TOKEN").localizedDescription
        #expect(message.contains("32"))
        #expect(message.contains("AGENTBAR_SERVE_TOKEN"))
    }

    @Test(arguments: ["", "argv-token", String(repeating: "a", count: 32)])
    func `argv tokens are rejected even when the environment has a valid token`(token: String) throws {
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let values = try parser.parse(arguments: ["--dashboard-token", token])
        #expect(throws: CLIServeTokenError.argvTokenRejected) {
            try CodexBarCLI.resolveServeTokens(from: values, environment: [:])
        }
        #expect(throws: CLIServeTokenError.argvTokenRejected) {
            try CodexBarCLI.resolveServeTokens(
                from: values, environment: ["AGENTBAR_SERVE_TOKEN": String(repeating: "e", count: 32)])
        }
        let message = CLIServeTokenError.argvTokenRejected.localizedDescription
        #expect(message.contains("AGENTBAR_SERVE_TOKEN"))
        #expect(message.contains("--token-file"))
        #expect(message.contains("argv"))
        #expect(!message.contains("argv-token"))
    }

    @Test
    func `no configured tokens fail closed with a migration hint for the legacy key`() {
        let values = ParsedValues(positional: [], options: [:], flags: [])
        let legacyValue = "synthetic-legacy-value-never-display"
        #expect(throws: CLIServeTokenError.noTokenConfigured(legacyEnvPresent: false)) {
            try CodexBarCLI.resolveServeTokens(from: values, environment: [:])
        }
        #expect {
            try CodexBarCLI.resolveServeTokens(
                from: values, environment: ["CODEXBAR_DASHBOARD_TOKEN": legacyValue])
        } throws: { error in
            guard error as? CLIServeTokenError == .noTokenConfigured(legacyEnvPresent: true) else { return false }
            let message = error.localizedDescription
            return message.contains("CODEXBAR_DASHBOARD_TOKEN") && message.contains("AGENTBAR_SERVE_TOKEN")
                && !message.contains(legacyValue)
        }
        #expect(!CLIServeTokenError.noTokenConfigured(legacyEnvPresent: false).localizedDescription
            .contains("CODEXBAR_DASHBOARD_TOKEN"))
    }

    @Test
    func `legacy token values do not override the Agent Bar environment token`() throws {
        let token = String(repeating: "e", count: 32)
        let records = try CodexBarCLI.resolveServeTokens(
            from: ParsedValues(positional: [], options: [:], flags: []),
            environment: ["AGENTBAR_SERVE_TOKEN": token, "CODEXBAR_DASHBOARD_TOKEN": "upstream"])
        #expect(records.count == 1)
        #expect(records.first?.digest == SwiftCryptoTokenHasher().digest(of: token))
    }

    @Test
    func `token file parses through the real commander signature`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 32))
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let values = try parser.parse(arguments: ["--token-file", fixture.file.path])
        #expect(values.options["tokenFile"] == [fixture.file.path])
        let records = try CodexBarCLI.resolveServeTokens(from: values, environment: [:])
        #expect(records.count == 1)
        #expect(records.first?.name == "token-file")
        #expect(records.first?.scopes == [.read])
    }

    @Test
    func `environment and raw file records merge without increasing environment scopes`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let envToken = String(repeating: "e", count: 32)
        let fileToken = String(repeating: "f", count: 32)
        try fixture.write(fileToken)
        let records = try CodexBarCLI.resolveServeTokens(
            from: fixture.values, environment: ["AGENTBAR_SERVE_TOKEN": envToken])
        #expect(Set(records.map(\.name)) == ["env", "token-file"])
        #expect(Set(records.map(\.digest)) == [
            SwiftCryptoTokenHasher().digest(of: envToken), SwiftCryptoTokenHasher().digest(of: fileToken),
        ])
        #expect(records.allSatisfy { $0.scopes == [.read] })
    }

    @Test
    func `environment and scoped JSON records merge and retain their scopes`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let envToken = String(repeating: "e", count: 32)
        let scopedToken = String(repeating: "s", count: 32)
        let record = APITokenRecord(
            name: "operator",
            digest: SwiftCryptoTokenHasher().digest(of: scopedToken),
            scopes: [.read, .accountsSwitch],
            createdAt: ServeTokenTestClock().now())
        try fixture.writeRecords([record])
        let records = try CodexBarCLI.resolveServeTokens(
            from: fixture.values, environment: ["AGENTBAR_SERVE_TOKEN": envToken])
        #expect(records.count == 2)
        #expect(records.first { $0.name == "env" }?.scopes == [.read])
        #expect(records.contains(record))
        let authorizer = APIAuthorizer(records: records, hasher: SwiftCryptoTokenHasher())
        #expect(authorizer.authorize(authorizationHeader: "Bearer \(scopedToken)", requiring: .accountsSwitch)
            == .allowed(APIPrincipal(name: "operator", scopes: [.read, .accountsSwitch])))
    }

    @Test(arguments: [true, false])
    func `duplicate names or digests across sources fail closed`(sameName: Bool) throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        let envToken = String(repeating: "e", count: 32)
        let name = sameName ? "env" : "operator"
        let token = sameName ? String(repeating: "s", count: 32) : envToken
        try fixture.writeRecords([APITokenRecord(
            name: name,
            digest: SwiftCryptoTokenHasher().digest(of: token),
            scopes: [.peer],
            createdAt: ServeTokenTestClock().now())])
        #expect(throws: CLIServeTokenError.duplicateToken(name: name)) {
            try CodexBarCLI.resolveServeTokens(
                from: fixture.values, environment: ["AGENTBAR_SERVE_TOKEN": envToken])
        }
    }

    @Test
    func `a valid environment token does not hide an invalid file`() throws {
        let fixture = try ServeTokenFileFixture()
        defer { fixture.remove() }
        try fixture.write(String(repeating: "f", count: 32), mode: 0o644)
        #expect(throws: CLIServeTokenError.tokenFilePermissions(path: fixture.file.path, mode: 0o644)) {
            try CodexBarCLI.resolveServeTokens(
                from: fixture.values, environment: ["AGENTBAR_SERVE_TOKEN": String(repeating: "e", count: 32)])
        }
    }

    @Test
    func `environment tokens above 64 KiB are refused without echoing their value`() {
        let token = String(repeating: "e", count: 65537)
        #expect {
            try CodexBarCLI.resolveServeTokens(
                from: ParsedValues(positional: [], options: [:], flags: []),
                environment: ["AGENTBAR_SERVE_TOKEN": token])
        } throws: { error in
            !error.localizedDescription.contains(token)
        }
    }
}

struct ServeTokenTestClock: AgentBarClock {
    func now() -> Date { Date(timeIntervalSince1970: 1_700_000_000) }
}

import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRetryObservationTests {
    @Test(arguments: ["missing", "empty", "malformed"])
    func `credential failures run security only once per service pass`(scenario: String) async {
        let calls = ClaudeNativeFixtureBox(0)
        let keychain = ClaudeNativeKeychainReader(cooldownStore: nil, securityRunner: { _ in
            calls.update { $0 += 1 }
            switch scenario {
            case "missing": return .exited(44, Data())
            case "empty": return .exited(0, Data())
            default: return .exited(0, Data("[".utf8))
            }
        })
        let service = ClaudeNativeUsageService()
        for pass in 1...2 {
            let result = await service.refresh(
                environment: ["HOME": "/fixture"],
                reader: ClaudeNativeUsageServiceTests.reader,
                credentialReader: { try keychain.read(username: "fixture", disabled: false) },
                transport: ProviderHTTPTransportHandler { _ in
                    Issue.record("Missing or malformed credentials must never send HTTP")
                    throw ClaudeNativeReadError.disabled
                },
                backoffStore: nil,
                now: { ClaudeNativeUsageServiceTests.now })
            #expect(result.issue == (scenario == "missing" ? .missing : .malformed))
            #expect(result.state == .unavailable)
            #expect(calls.read() == pass)
        }
    }

    @Test(arguments: ["changing", "mismatch", "partial-login", "missing-login"])
    func `retry observes the replacement login and credential before sending another profile GET`(
        failure: String) async
    {
        let email = ClaudeNativeFixtureBox("old@example.com")
        let reads = ClaudeNativeFixtureBox(0)
        let profiles = ClaudeNativeFixtureBox<[String]>([])
        let reader = ClaudeNativeLoginReader { _ in
            if ["partial-login", "missing-login"].contains(failure), reads.read() == 0 {
                reads.update { $0 = 1 }
                email.update { $0 = "new@example.com" }
                if failure == "missing-login" { throw ClaudeNativeReadError.missing }
                return Data("{".utf8)
            }
            return Data("{\"oauthAccount\":{\"emailAddress\":\"\(email.read())\"}}".utf8)
        }
        let result = await ClaudeNativeUsageService().refresh(
            environment: ["HOME": "/fixture"],
            reader: reader,
            credentialReader: {
                let index = reads.update { value in value += 1; return value }
                if failure == "changing", index == 1 { email.update { $0 = "new@example.com" } }
                return ClaudeNativeUsageServiceTests.credential(token: index == 1 ? "old-fixture" : "new-fixture")
            },
            transport: ProviderHTTPTransportHandler { request in
                let profile = request.url!.path == "/api/oauth/profile"
                if profile {
                    // Record only fixture labels, never credential values.
                    let replacement = request.value(forHTTPHeaderField: "Authorization") == "Bearer new-fixture"
                    profiles.update { $0.append(replacement ? "new" : "old") }
                    if failure == "mismatch" { email.update { $0 = "new@example.com" } }
                    return (
                        Data("{\"email\":\"new@example.com\"}".utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (
                    Data(#"{"five_hour":{"utilization":25}}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            backoffStore: nil,
            now: { ClaudeNativeUsageServiceTests.now })
        #expect(result.identity?.email == "new@example.com")
        #expect(result.usage?.primary?.usedPercent == 25)
        #expect(profiles.read() == (failure == "mismatch" ? ["old", "new"] : ["new"]))
        #expect(reads.read() == 2)
    }
}

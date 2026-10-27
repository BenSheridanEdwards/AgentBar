import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeNativeRetryObservationTests {
    @Test(arguments: ["changing", "mismatch", "partial-login"])
    func `retry observes the replacement login and credential before sending another profile GET`(
        failure: String) async
    {
        let email = ClaudeNativeFixtureBox("old@example.com")
        let reads = ClaudeNativeFixtureBox(0)
        let profiles = ClaudeNativeFixtureBox<[String]>([])
        let reader = ClaudeNativeLoginReader { _ in
            if failure == "partial-login", reads.read() == 0 {
                reads.update { $0 = 1 }
                email.update { $0 = "new@example.com" }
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

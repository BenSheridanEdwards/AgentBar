import Foundation
import Testing
@testable import CodexBarCLI

extension CLIServeRouterTests {
    @Test
    func `health response reports ok status and build version`() async throws {
        try await ServeSecurityFixture.withRuntime(healthVersion: "1.2.3") { fixture in
            let response = await fixture.request()
            #expect(response.status == .ok)
            let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
            #expect(object?["status"] as? String == "ok")
            #expect(object?["schemaVersion"] as? Int == 1)
            #expect(object?["ok"] as? Bool == true)
            #expect(object?["version"] as? String == "1.2.3")
        }
    }

    @Test
    func `health response has null version detail when unavailable`() async throws {
        try await ServeSecurityFixture.withRuntime(healthVersion: nil) { fixture in
            let response = await fixture.request()
            #expect(response.status == .ok)
            let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
            #expect(object?["status"] as? String == "ok")
            #expect(object?["schemaVersion"] as? Int == 1)
            #expect(object?["ok"] as? Bool == true)
            #expect(object?["version"] is NSNull)
        }
    }
}

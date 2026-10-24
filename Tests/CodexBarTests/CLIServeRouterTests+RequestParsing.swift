import Foundation
import Testing
@testable import CodexBarCLI

extension CLIServeRouterTests {
    @Test
    func `local http parser preserves duplicate queries and API headers`() throws {
        let raw = "POST /api/v1/agents/register?role=planner&role=executor&empty&blank= HTTP/1.1\r\n" +
            "Host: localhost\r\nContent-Length: 0\r\nContent-Type: application/json; charset=utf-8\r\n" +
            "Origin: http://localhost\r\nIf-None-Match: \"fixture\"\r\nExpect: 100-continue\r\n\r\n"
        let request = try CLILocalHTTPRequest.parse(Data(raw.utf8)).get()
        #expect(request.queryPairs.map(\.0) == ["role", "role", "empty", "blank"])
        #expect(request.queryPairs.map(\.1) == ["planner", "executor", nil, ""])
        #expect(request.queryItems == ["role": "executor", "blank": ""])
        #expect(request.contentType == "application/json; charset=utf-8")
        #expect(request.contentLength == 0)
        #expect(request.origin == "http://localhost")
        #expect(request.ifNoneMatch == "\"fixture\"")
        #expect(request.expectContinue)
        #expect(request.body.isEmpty)
    }
}

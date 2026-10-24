import AgentBarKit
import Foundation
import Testing
@testable import CodexBarCLI

struct CLILocalHTTPBodyParsingTests {
    @Test
    func `POST body is reassembled across head and body chunks`() throws {
        var parser = CLILocalHTTPParser()
        let first = try parser.append(Self.head(length: "12") + Data("hello".utf8)).get()
        #expect(first == nil)
        let request = try #require(try parser.append(Data(" world!!extra".utf8)).get())
        #expect(request.body == Data("hello world!".utf8))
        #expect(request.contentLength == 12)
    }

    @Test
    func `POST requires a length and framing errors return versioned errors`() throws {
        let cases: [(String, Int, String)] = [
            ("", 411, "length-required"),
            ("Transfer-Encoding: chunked\r\n", 400, "unsupported-transfer-encoding"),
            ("Transfer-Encoding: identity\r\nContent-Length: 0\r\n", 400, "unsupported-transfer-encoding"),
            ("Content-Length: 1\r\ncontent-length: 1\r\n", 400, "invalid-request"),
            ("Content-Length: -1\r\n", 400, "invalid-request"),
            ("Content-Length: 1e3\r\n", 400, "invalid-request"),
            ("Content-Length: +1\r\n", 400, "invalid-request"),
            ("Content-Length: 1, 1\r\n", 400, "invalid-request"),
            ("Content-Length: \r\n", 400, "invalid-request"),
        ]
        for (headers, status, code) in cases {
            let result = CLILocalHTTPRequest.parse(Self.head(headers: headers))
            try Self.expectError(result, status: status, code: code)
        }
    }

    @Test
    func `oversize lengths are refused from the head before any body arrives`() throws {
        for length in ["65537", String(repeating: "9", count: 100)] {
            var parser = CLILocalHTTPParser()
            let result = parser.append(Self.head(length: length))
            try Self.expectError(result, status: 413, code: "payload-too-large")
        }
    }

    @Test
    func `body cap accepts exactly 65536 bytes and binary bodies`() throws {
        let body = Data(repeating: 0xFF, count: 65536)
        let request = try CLILocalHTTPRequest.parse(Self.head(length: "65536") + body).get()
        #expect(request.body == body)
        #expect(request.contentLength == 65536)
    }

    @Test
    func `GET refuses bodies and short POST bodies fail closed`() throws {
        try Self.expectError(
            CLILocalHTTPRequest.parse(Self.head(method: "GET", length: "1") + Data("x".utf8)),
            status: 400,
            code: "invalid-request")
        try Self.expectError(
            CLILocalHTTPRequest.parse(Self.head(length: "12") + Data("short".utf8)),
            status: 400,
            code: "invalid-request")
    }

    @Test
    func `continue is sent once only after accepting the request head`() throws {
        var parser = CLILocalHTTPParser()
        _ = try parser.append(Self.head(length: "12", headers: "Expect: 100-continue\r\n")).get()
        #expect(parser.takeContinueResponse() == Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        #expect(parser.takeContinueResponse() == nil)
        let request = try #require(try parser.append(Data("hello world!".utf8)).get())
        #expect(request.expectContinue)
        #expect(parser.takeContinueResponse() == nil)
        var rejected = CLILocalHTTPParser()
        _ = rejected.append(Self.head(length: "65537", headers: "Expect: 100-continue\r\n"))
        #expect(rejected.takeContinueResponse() == nil)
    }

    @Test
    func `transport errors use the shared redacted error envelope`() throws {
        for (raw, status, code) in [
            ("GET / HTTP/1.1\r\nHost: evil.test\r\n\r\n", 403, "forbidden-host"),
            ("GET / HTTP/1.1\r\n\r\n", 400, "invalid-request"),
            ("invalid", 400, "invalid-request"),
        ] {
            try Self.expectError(CLILocalHTTPRequest.parse(Data(raw.utf8)), status: status, code: code)
        }
    }

    @Test
    func `request head remains bounded independently of the body`() throws {
        let oversized = Self.head(length: "0", headers: "X-Padding: " + String(repeating: "a", count: 16384) + "\r\n")
        try Self.expectError(
            CLILocalHTTPRequest.parse(oversized),
            status: 400,
            code: "invalid-request")
    }

    @Test
    func `not modified responses omit bodies and content length`() throws {
        let response = CLILocalHTTPResponse(status: .notModified, body: Data("must-not-leak".utf8))
        let serialized = try #require(String(bytes: response.serialized, encoding: .utf8))
        #expect(serialized.hasPrefix("HTTP/1.1 304 Not Modified\r\n"))
        #expect(!serialized.contains("Content-Length:"))
        #expect(!serialized.contains("must-not-leak"))
        #expect(serialized.hasSuffix("\r\n\r\n"))
    }

    private static func head(
        method: String = "POST", length: String? = nil, headers: String = "") -> Data
    {
        let lengthHeader = length.map { "Content-Length: \($0)\r\n" } ?? ""
        return Data("\(method) /api/v1/agents/register HTTP/1.1\r\nHost: localhost\r\n\(lengthHeader)\(headers)\r\n"
            .utf8)
    }

    private static func expectError(
        _ result: Result<some Any, CLILocalHTTPRequestParseError>, status: Int, code: String) throws
    {
        switch result {
        case .success:
            Issue.record("Expected HTTP \(status) \(code)")
        case let .failure(error):
            let response = error.response
            #expect(response.status.code == status)
            let dto = try AgentBarJSON.decoder().decode(ErrorDTO.self, from: response.body)
            #expect(dto.schemaVersion == 1)
            #expect(dto.error == code)
            let object = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            #expect(Set(object.keys) == ["schemaVersion", "error"])
        }
    }
}

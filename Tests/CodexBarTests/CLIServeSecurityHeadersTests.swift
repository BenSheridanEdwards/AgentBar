import Crypto
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeSecurityHeadersTests {
    private static let dataPaths = [
        "/health", "/accounts", "/accounts/missing", "/usage", "/cost", "/dashboard/v1/snapshot",
    ]

    @Test(arguments: Self.dataPaths)
    func `every data route has strict headers on success and auth failures`(path: String) async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for token in [nil, "wrong", "no-read", "first"] as [String?] {
                let response = await fixture.request(path: path, token: token, query: ["detail": "shell"])
                let status: Int = switch token {
                case "first": path == "/cost" ? 403 : (path == "/accounts/missing" ? 404 : 200)
                case "no-read": 403
                default: 401
                }
                #expect(response.status.code == status)
                Self.expectHeaders(response)
            }
        }
    }

    @Test
    func `static routes and routing errors all carry security headers`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            let cases: [(String, String, [String: String], Int)] = [
                ("/", "GET", [:], 200),
                ("/icons/ProviderIcon-claude.svg", "GET", [:], 200),
                ("/icons/missing.svg", "GET", [:], 404),
                ("/missing", "GET", [:], 404),
                ("/", "POST", [:], 405),
                ("/usage", "GET", ["provider": "invalid-provider"], 400),
                ("/cost", "GET", ["provider": "claude"], 403),
            ]
            for (path, method, query, status) in cases {
                let response = await fixture.request(path: path, method: method, query: query)
                #expect(response.status.code == status)
                Self.expectHeaders(response, html: path == "/" && status == 200)
            }
        }
    }

    @Test
    func `rate limited responses retain strict security headers`() async throws {
        try await ServeSecurityFixture.withRuntime { fixture in
            for _ in 0..<20 {
                _ = await fixture.request()
            }
            let response = await fixture.request()
            #expect(response.status == .tooManyRequests)
            Self.expectHeaders(response)
        }
    }

    @Test
    func `html CSP hashes match the exact delivered script and style bodies`() throws {
        let response = CLIServeWebUI.response()
        let html = try #require(String(data: response.body, encoding: .utf8))
        let hashes = try ["script", "style"].map { tag in
            let pattern = "(?s)<\(tag)>(.*?)</\(tag)>"
            let matches = try NSRegularExpression(pattern: pattern).matches(
                in: html, range: NSRange(html.startIndex..., in: html))
            #expect(matches.count == 1)
            let match = try #require(matches.first)
            let range = try #require(Range(match.range(at: 1), in: html))
            return Data(SHA256.hash(data: Data(html[range].utf8))).base64EncodedString()
        }
        let expected = "default-src 'none'; script-src 'sha256-\(hashes[0])'; style-src 'sha256-\(hashes[1])'; " +
            "img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        #expect(CLIServeWebUI.contentSecurityPolicy == expected)
        #expect(ServeSecurityFixture.header("Content-Security-Policy", in: response) == expected)
        #expect(!html.contains("unsafe-inline"))
        // Inspect actual opening tags so JavaScript string literals are not mistaken for HTML attributes.
        let unsafeAttributes = #"(?i)<[^>]+\s(?:style|on[a-z]+)\s*="#
        #expect(html.range(of: unsafeAttributes, options: .regularExpression) == nil)
        #expect(html.range(of: #"(?i)<script\s+[^>]*src\s*="#, options: .regularExpression) == nil)
    }

    @Test
    func `security headers replace weak duplicates without changing body or cache metadata`() {
        let original = CLILocalHTTPResponse(
            status: .internalServerError,
            body: Data("fixture".utf8),
            contentType: "text/plain",
            extraHeaders: [
                ("cache-control", "public"), ("CACHE-CONTROL", "max-age=3600"),
                ("content-security-policy", "default-src *"), ("x-frame-options", "SAMEORIGIN"),
                ("Retry-After", "6"),
            ], usageCacheKeys: ["fixture", nil])
        let response = CodexBarCLI.addingSecurityHeaders(CodexBarCLI.addingSecurityHeaders(original))
        Self.expectHeaders(response)
        #expect(response.status == original.status)
        #expect(response.body == original.body)
        #expect(response.contentType == original.contentType)
        #expect(response.usageCacheKeys == original.usageCacheKeys)
        #expect(ServeSecurityFixture.header("Retry-After", in: response) == "6")
    }

    private static func expectHeaders(_ response: CLILocalHTTPResponse, html: Bool = false) {
        let expected = [
            "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY",
            "Referrer-Policy": "no-referrer", "Cache-Control": "no-store",
            "Content-Security-Policy": html ? CLIServeWebUI.contentSecurityPolicy :
                "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
        ]
        for (name, value) in expected {
            let headers = response.extraHeaders.filter { $0.0.lowercased() == name.lowercased() }
            #expect(headers.count == 1)
            #expect(headers.first?.1 == value)
            #expect(String(bytes: response.serialized, encoding: .utf8)?.contains("\(name): \(value)\r\n") == true)
        }
    }
}

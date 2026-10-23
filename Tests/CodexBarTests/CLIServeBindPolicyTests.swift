import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeBindPolicyTests {
    private static var tunnelName: String {
        #if canImport(Darwin)
        "utun3"
        #else
        "tailscale0"
        #endif
    }

    @Test
    func `tailscale resolves one eligible interface address`() throws {
        let binding = try CLIServeBindPolicy.resolve(host: "tailscale", interfaceAddresses: {
            [
                (name: "en0", ipv4: "100.64.0.1"),
                (name: Self.tunnelName, ipv4: "10.0.0.5"),
                (name: Self.tunnelName, ipv4: "100.101.102.103"),
            ]
        })

        #expect(binding.host == "100.101.102.103")
        #expect(binding.allowedHosts == .loopbackAnd(["100.101.102.103"]))
    }

    @Test
    func `tailscale does not count duplicate addresses as ambiguous`() throws {
        let binding = try CLIServeBindPolicy.resolve(host: "tailscale", interfaceAddresses: {
            [
                (name: Self.tunnelName, ipv4: "100.101.102.103"),
                (name: Self.tunnelName, ipv4: "100.101.102.103"),
            ]
        })

        #expect(binding.host == "100.101.102.103")
    }

    @Test
    func `tailscale refuses to guess without an eligible address`() {
        #expect(throws: CLIServeBindPolicy.Error.tailscaleNotFound) {
            try CLIServeBindPolicy.resolve(host: "tailscale", interfaceAddresses: { [] })
        }
        #expect(throws: CLIServeBindPolicy.Error.tailscaleNotFound) {
            try CLIServeBindPolicy.resolve(host: "tailscale", interfaceAddresses: {
                [
                    (name: "en0", ipv4: "100.64.0.1"),
                    (name: Self.tunnelName, ipv4: "100.128.0.0"),
                ]
            })
        }
        let message = CLIServeBindPolicy.Error.tailscaleNotFound.localizedDescription
        #expect(message.contains("Tailscale IPv4 not found"))
        #expect(message.contains("--host 127.0.0.1"))
    }

    @Test
    func `tailscale requires an explicit address when detection is ambiguous`() throws {
        let addresses = [
            (name: Self.tunnelName, ipv4: "100.101.102.103"),
            (name: Self.tunnelName, ipv4: "100.64.0.1"),
        ]
        #expect(throws: CLIServeBindPolicy.Error.multipleTailscaleAddresses) {
            try CLIServeBindPolicy.resolve(host: "tailscale", interfaceAddresses: { addresses })
        }
        #expect(CLIServeBindPolicy.Error.multipleTailscaleAddresses.localizedDescription.contains("--host <ip>"))
        let explicit = try CLIServeBindPolicy.resolve(
            host: "100.64.0.1",
            interfaceAddresses: { addresses })
        #expect(explicit.host == "100.64.0.1")
    }

    @Test(arguments: ["100.64.0.1", "100.127.255.255"])
    func `explicit tailscale addresses require a matching tunnel interface`(host: String) throws {
        let binding = try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: {
            [(name: Self.tunnelName, ipv4: host)]
        })
        #expect(binding.host == host)
        #expect(binding.allowedHosts == .loopbackAnd([host]))

        #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
            try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: { [] })
        }
        #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
            try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: {
                [(name: "en0", ipv4: host)]
            })
        }
        #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
            try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: {
                [(name: Self.tunnelName, ipv4: "100.101.102.103")]
            })
        }
    }

    @Test(arguments: ["127.0.0.1", "127.10.1.2", "localhost"])
    func `explicit loopback needs no interface lookup`(host: String) throws {
        let binding = try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: {
            Issue.record("Explicit loopback should not enumerate interfaces")
            return []
        })
        #expect(binding.host == (host == "localhost" ? "127.0.0.1" : host))
        #expect(binding.allowedHosts == .loopbackOnly)
    }

    @Test(arguments: [
        "100.63.255.255", "100.128.0.0", "0.0.0.0", "::", "10.0.0.5", "172.16.0.1",
        "192.168.1.10", "169.254.1.1", "8.8.8.8", "1.2.3", "999.1.1.1", "+1.2.3.4",
        "127.0.0.1.evil", "127.01.0.1", "::1", "[::1]", "", "dashboard.local",
    ])
    func `unsafe or malformed bind addresses are refused even on a tunnel`(host: String) {
        #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
            try CLIServeBindPolicy.resolve(host: host, interfaceAddresses: {
                [(name: Self.tunnelName, ipv4: host)]
            })
        }
        let message = CLIServeBindPolicy.Error.refusedHost(host).localizedDescription
        #expect(message.contains("Refusing to bind '\(host)'"))
        #expect(message.contains("agentbar serve"))
        #expect(message.contains("100.64.0.0/10"))
        #expect(message.contains("explicit loopback"))
    }

    @Test
    func `magicdns names extend only the selected tailscale host allowlist`() throws {
        let binding = try CLIServeBindPolicy.resolve(
            host: "100.64.0.1",
            allowedHosts: ["Mini.tail1234.ts.net", "MINI.tail1234.ts.net", "mini"],
            interfaceAddresses: { [(name: Self.tunnelName, ipv4: "100.64.0.1")] })
        #expect(binding.allowedHosts == .loopbackAnd(["100.64.0.1", "mini.tail1234.ts.net", "mini"]))

        let permitted = Data("GET /health HTTP/1.1\r\nHost: MINI.tail1234.ts.net:8765\r\n\r\n".utf8)
        #expect(throws: Never.self) {
            try CLILocalHTTPRequest.parse(permitted, allowedHosts: binding.allowedHosts).get()
        }
        let rejected = Data("GET /health HTTP/1.1\r\nHost: unlisted.tail1234.ts.net:8765\r\n\r\n".utf8)
        #expect(throws: CLILocalHTTPRequestParseError.disallowedHost) {
            try CLILocalHTTPRequest.parse(rejected, allowedHosts: binding.allowedHosts).get()
        }
    }

    @Test(arguments: [
        "", "*", "*.tail1234.ts.net", "-mini.tail1234.ts.net", "mini-.tail1234.ts.net",
        "mini..tail1234.ts.net", ".mini", "mini.", "mini_name", "mini:8765", "http://mini",
        "mini/path", "mini@tail1234.ts.net", "mini tail1234.ts.net", "mínî.tail1234.ts.net",
        "K.tail1234.ts.net", " mini", "mini ",
        String(repeating: "a", count: 64) + ".ts.net",
        Array(repeating: String(repeating: "a", count: 63), count: 4).joined(separator: "."),
    ])
    func `allowed hosts reject non LDH names and oversized labels`(host: String) {
        #expect(throws: CLIServeBindPolicy.Error.invalidAllowedHost(host)) {
            try CLIServeBindPolicy.resolve(
                host: "100.64.0.1",
                allowedHosts: [host],
                interfaceAddresses: { [(name: Self.tunnelName, ipv4: "100.64.0.1")] })
        }
    }

    @Test(arguments: ["127.0.0.1", "127.10.1.2", "localhost"])
    func `allowed hosts cannot extend a loopback bind`(host: String) {
        #expect(throws: CLIServeBindPolicy.Error.allowedHostsRequireTailscale) {
            try CLIServeBindPolicy.resolve(
                host: host,
                allowedHosts: ["mini.tail1234.ts.net"],
                interfaceAddresses: { [] })
        }
    }

    @Test
    func `commander forwards repeated allowed hosts into the bind policy`() throws {
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let values = try parser.parse(arguments: [
            "--host", "100.64.0.1",
            "--allowed-host", "Mini.tail1234.ts.net",
            "--allowed-host", "mini",
        ])
        let binding = try CodexBarCLI.resolveServeBind(
            from: values,
            interfaceAddresses: { [(name: Self.tunnelName, ipv4: "100.64.0.1")] })
        #expect(binding.host == "100.64.0.1")
        #expect(binding.allowedHosts == .loopbackAnd(["100.64.0.1", "mini.tail1234.ts.net", "mini"]))
    }

    @Test
    func `serve defaults to tailscale and port 8765`() throws {
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let defaults = try parser.parse(arguments: [])
        let binding = try CodexBarCLI.resolveServeBind(
            from: defaults,
            interfaceAddresses: { [(name: Self.tunnelName, ipv4: "100.101.102.103")] })
        #expect(binding.host == "100.101.102.103")
        #expect(CodexBarCLI.decodeServePort(from: defaults) == 8765)
        #expect(throws: CLIServeBindPolicy.Error.tailscaleNotFound) {
            try CodexBarCLI.resolveServeBind(from: defaults, interfaceAddresses: { [] })
        }
    }

    @Test
    func `plain HTTP compatibility flag emits a notice without changing bind policy`() throws {
        let parser = CommandParser(signature: CommandSignature.describe(ServeOptions()))
        let defaults = try parser.parse(arguments: [])
        let compatibility = try parser.parse(arguments: ["--allow-plain-http"])
        let addresses = [(name: Self.tunnelName, ipv4: "100.101.102.103")]
        let normal = try CodexBarCLI.resolveServeBind(from: defaults, interfaceAddresses: { addresses })
        let deprecated = try CodexBarCLI.resolveServeBind(from: compatibility, interfaceAddresses: { addresses })
        #expect(normal == deprecated)
        #expect(CodexBarCLI.servePlainHTTPDeprecationNotice(from: defaults) == nil)
        let notice = try #require(CodexBarCLI.servePlainHTTPDeprecationNotice(from: compatibility))
        #expect(notice.contains("--allow-plain-http"))
        #expect(notice.lowercased().contains("deprecated"))
        #expect(notice.lowercased().contains("no effect"))

        for host in ["0.0.0.0", "192.168.1.10"] {
            let unsafe = try parser.parse(arguments: ["--host", host, "--allow-plain-http"])
            #expect(throws: CLIServeBindPolicy.Error.refusedHost(host)) {
                try CodexBarCLI.resolveServeBind(from: unsafe, interfaceAddresses: { addresses })
            }
        }
    }
}
